# Production deployment

Containers on the Windows host, behind IIS/ARR. There is no separate test environment: a build is
exercised by the local dress rehearsal (`deploy/rehearsal/README.md`), then during the cutover
window on the production hostnames, before the site is declared live.

Commands below run in PowerShell from the deployment directory. `<domain>` is the bare production
domain. **The site's origin is `https://<domain>`, without `www`**; `www` only redirects to it.

## Before the window

- [ ] Windows is on a serviced release, and an unattended reboot brings Docker Desktop back.
- [ ] TLS certificates renew by **DNS validation** through whichever provider hosts the zone *now*.
      File-based (HTTP) validation stops working once IIS only proxies. A forced renewal succeeds.
- [ ] Defender exclusions for the media directory and Docker's WSL disk image.
- [ ] `deploy/deploy.sh` has run from a clean, committed tree. It loads images and syncs these files.
- [ ] Host setup, below, is complete.
- [ ] The practice run, below, has passed with a recent backup.

If `ConnectionStrings__*` uses a login other than `sa`, create it in the container and remap its
database user after every restore: logins live in `master` and are not part of the backup.

## Host setup

Once, in PowerShell 7 (`winget install Microsoft.PowerShell`) on the host's desktop. The converter
needs version 7, and `docker pull` fails over SSH because Docker's credential store does.

1. Pull the SQL Server image named in `docker-compose.prod.yml` with `docker pull`.
2. Create the settings files. `<old site>` holds the folders IIS serves today:

   ```powershell
   .\deploy\Convert-AppSettingsToEnv.ps1 -Path <old site>\api\appsettings.Production.json  -OutFile .\deploy\api.env
   .\deploy\Convert-AppSettingsToEnv.ps1 -Path <old site>\auth\appsettings.Production.json -OutFile .\deploy\auth.env
   Copy-Item .env.example .env
   Copy-Item deploy\sql.env.example deploy\sql.env
   Copy-Item deploy\www-config\runtime-config.js.example deploy\www-config\runtime-config.js
   ```

3. Create the Data Protection certificate. It must be **long-lived and self-signed**, never a
   win-acme one: replacing it makes the key ring unreadable and signs everyone out. Keep a copy of
   the file and its password off this host.

   ```powershell
   $pw = Read-Host -AsSecureString 'Certificate password'
   $cert = New-SelfSignedCertificate -Subject 'CN=TTV Data Protection' -CertStoreLocation Cert:\CurrentUser\My -KeyAlgorithm RSA -KeyLength 2048 -NotAfter (Get-Date).AddYears(10)
   Export-PfxCertificate -Cert $cert -FilePath .\dataprotection.pfx -Password $pw
   ```

4. Edit the files, comparing each with its `.example`:
   - `deploy\sql.env`: a new, strong password.
   - `deploy\api.env` and `deploy\auth.env`: every connection string uses `Server=sqlserver,1433`
     with `sa` and that password; add `ForwardedHeaders__KnownNetworks__0=172.28.0.0/24` and
     `DataProtection__CertificatePassword`. `auth.env` also needs
     `Duende__IdentityServer__LicenseKey`.
   - `.env`: `TTV_VERSION` as `deploy.sh` printed it, and every `TTV_*_PATH`. Create `api` and
     `auth` folders inside the logs folder.
5. `docker compose -f docker-compose.prod.yml config -q` prints nothing when `.env` is complete.

## Practice run

Do this with the old site still live. The containers listen only on loopback, and use their own
database.

1. Take a full backup of the live database (`WITH COPY_ONLY, CHECKSUM`) and follow **Database**,
   including the media check.
2. `docker compose -f docker-compose.prod.yml up -d`. `http://127.0.0.1:<port>/health` must return
   200 for the API and Auth ports, and the www port must serve the site.
3. Measure media speed through the mount. It prints a rate; tens of MB/s is ample for video:

   ```powershell
   docker run --rm --network none --user 1654 --entrypoint dd -v "<TTV_MEDIA_PATH>:/srv/videos:ro" `
     ttv-www:<TTV_VERSION> if="/srv/videos/<large file>.mp4" of=/dev/null bs=1M
   ```

4. Apply the server-wide setting under **IIS**, then test the proxy on a temporary loopback site:

   ```powershell
   & $appcmd add site /name:ttv-proxy-test /bindings:http/127.0.0.1:8085: "/physicalPath:$PWD\deploy\iis\auth"
   curl.exe -s -H "Host: auth.<domain>" http://127.0.0.1:8085/.well-known/openid-configuration
   & $appcmd delete site ttv-proxy-test
   ```

   It uses `DefaultAppPool`, which must be started. Every URL must start with `https://auth.<domain>`. `http://` means the forwarded headers were
   ignored: set `ForwardedHeaders__KnownNetworks__0` in both env files to match the address
   requests arrive from (shown in the API log). `127.0.0.1` means the host header was not preserved.
5. `docker compose -f docker-compose.prod.yml stop`. The cutover restores a newer backup over this
   database.

## Database

SQL Server is reachable only inside its container, so its steps run there. Copy the scripts into
the backups directory (`TTV_BACKUPS_PATH`) once:

```powershell
Copy-Item -Recurse -Force deploy\cutover <TTV_BACKUPS_PATH>\cutover
docker compose -f docker-compose.prod.yml up -d sqlserver
```

Put the `.bak` in the same backups directory, then:

```powershell
$c = '/var/opt/mssql/backups/cutover/cutover.sh'
docker exec ttv-sqlserver-prod bash $c restore <file>.bak
docker exec ttv-sqlserver-prod bash $c counts        # compare: run row-counts.sql on the old server
docker exec ttv-sqlserver-prod bash $c migrate
docker exec ttv-sqlserver-prod bash $c reset-keys    # signs every user out, once
```

`migrate` is idempotent and changes schema only. **Do not run `auth /seed` or `dbdeploy` here.**
Those are for an empty database, and `dbdeploy` deletes catalogue rows missing from its source
arrays. After adding an EF migration, regenerate the script with
`deploy/cutover/generate-migrate.sh`.

### Media check

Confirm the containers can open every file the database refers to. This runs as the API's user
through the same read-only mounts, so it covers file-name case, missing files and permissions. Use the paths and version from `.env`:

```powershell
docker exec ttv-sqlserver-prod bash $c media-paths
docker run --rm --network none --user 1654 --entrypoint sh `
  -v "<TTV_MEDIA_PATH>:/srv/videos:ro" -v "<TTV_DOCUMENTS_PATH>:/srv/documents:ro" `
  -v "<TTV_BACKUPS_PATH>:/backups:ro" ttv-www:<TTV_VERSION> /backups/cutover/check-media.sh
```

It must end with `0 with problems`.

## IIS

`deploy/iis/{www,api,auth}/web.config` proxy a site to its container. They assume the default ports
in `.env.example`; change both together. At cutover each existing site keeps its bindings and
certificate, and only its physical path changes, which also makes rollback one step per site.
Record the current paths first. These commands need an elevated PowerShell:

```powershell
$appcmd = "$env:windir\system32\inetsrv\appcmd.exe"
& $appcmd list vdir
& $appcmd list app        # which pool each site uses
```

One setting is **server-wide** and affects every proxied site on the host. Apply it ahead of the
window, then check that the other sites still work, sign-in included:

```powershell
& $appcmd set config -section:system.webServer/proxy /preserveHostHeader:true /reverseRewriteHostInResponseHeaders:false /commit:apphost
```

`HTTP_X_FORWARDED_PROTO` must be listed in the server's `rewrite/allowedServerVariables`. ARR adds
`X-Forwarded-For` itself. Leave the `www` site alone: it only redirects.

## Cutover

1. Stop the **api** and **auth** application pools, so nothing writes after the backup. Leave the
   bare domain's pool running: it may be shared with the `www` redirect. Take the final backup.
2. Restore, compare counts, migrate and reset keys, as above.
3. `docker compose -f docker-compose.prod.yml up -d`, then check `/health` on the API and Auth
   loopback ports.
4. Change each site's physical path to its proxy folder, then start the two stopped pools, because a
   proxied site still needs its pool running:

   ```powershell
   & $appcmd set vdir "<domain>/" "/physicalPath:$PWD\deploy\iis\www"
   & $appcmd set vdir "api.<domain>/" "/physicalPath:$PWD\deploy\iis\api"
   & $appcmd set vdir "auth.<domain>/" "/physicalPath:$PWD\deploy\iis\auth"
   ```
5. **Payfast sandbox check.** In `api.env` set the sandbox merchant id, key, passphrase,
   `PayfastUrl` and `PayfastValidationUrl`; in `runtime-config.js` set the sandbox engine URL and
   `PUBLIC_ISTESTENVIRONMENT: 'true'`. Run `up -d`, buy a lesson, and confirm the order completes.
   Then restore the live values, `docker compose -f docker-compose.prod.yml stop api auth`, **repeat
   step 2 from the same backup** to discard the test order, and `up -d` again. Do not open the site until both files are confirmed live.
6. Smoke test, and announce the one-time sign-in.

Smoke test:

- [ ] `https://auth.<domain>/.well-known/openid-configuration` advertises `https://` URLs only. If
      not, `ForwardedHeaders__KnownNetworks__0` does not match the address IIS arrives from.
- [ ] Sign in, open a protected page, and stay signed in after `docker compose restart auth`.
      This also proves the API can reach the public Auth address from inside its container.
- [ ] Play a purchased video and seek around in it; open a document; check several thumbnails.
      If one fails, rerun the media check.
- [ ] Password reset email arrives, without `[Test]` in the subject.
- [ ] Files are growing in `TTV_LOGS_PATH\api` and `\auth`. An unwritable directory is silent.
- [ ] Reboot the host once; the site returns unattended.

### The Payfast `Referer` trap

The payment callback reads `pf_host` from the `Referer` header (`PaymentsController`). If IIS strips
it, the API logs `Could not confirm Payfast payment` and still answers 200: the customer is charged
and the order never completes. Treat that log line as an incident.

## Rollback

Stop the containers, set each site's physical path back to the recorded value and recycle its pool. The
old database is untouched, but **orders placed since the cutover exist only in the container** and
must be re-entered by hand. Keep the old site and SQL Server instance until a full billing cycle has passed.
