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
- [ ] `.env`, `deploy/{sql,api,auth}.env` and `deploy/www-config/runtime-config.js` are filled in
      from their `.example` files, `TTV_VERSION` matching the tag `deploy.sh` printed.
      `Convert-AppSettingsToEnv.ps1` converts the existing `appsettings.Production.json`.
- [ ] The Data Protection certificate at `TTV_DP_CERT_PATH` is a **long-lived self-signed** `.pfx`,
      never a win-acme one: replacing it makes the key ring unreadable and signs everyone out.
- [ ] The database steps and media check below have been practised once with a recent backup.

If `ConnectionStrings__*` uses a login other than `sa`, create it in the container and remap its
database user after every restore: logins live in `master` and are not part of the backup.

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

After a practice restore, confirm the containers can open every file the database refers to. This
runs as the API's user through the same read-only mounts, so it covers file-name case, missing
files and folder permissions. Use the paths and version from `.env`:

```powershell
docker exec ttv-sqlserver-prod bash $c media-paths
docker run --rm --network none --user 1654 --entrypoint sh `
  -v "<TTV_MEDIA_PATH>:/srv/videos:ro" -v "<TTV_DOCUMENTS_PATH>:/srv/documents:ro" `
  -v "<TTV_BACKUPS_PATH>:/backups:ro" ttv-www:<TTV_VERSION> /backups/cutover/check-media.sh
```

It must end with `0 with problems`.

## Cutover

1. Stop the old IIS application pools, so nothing writes after the backup. Take the final backup.
2. Restore, compare counts, migrate and reset keys, as above.
3. `docker compose -f docker-compose.prod.yml up -d`, then check `/health` on the API and Auth
   loopback ports.
4. Point IIS at the containers: `<domain>` → www, `api.` → api, `auth.` → auth, `www.` → 301 to
   `https://<domain>`. Send `X-Forwarded-For` and `X-Forwarded-Proto`, preserve the original
   `Host`, and pass `Referer` through untouched (see below).
5. **Payfast sandbox check.** In `api.env` set the sandbox merchant id, key, passphrase,
   `PayfastUrl` and `PayfastValidationUrl`; in `runtime-config.js` set the sandbox engine URL and
   `PUBLIC_ISTESTENVIRONMENT: 'true'`. Run `up -d`, buy a lesson, and confirm the order completes.
   Then restore the live values, `up -d` again, and **repeat step 2 from the same backup** to
   discard the test order. Do not open the site until both files are confirmed live.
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

Stop the containers, point IIS back at the old site, start its application pools. The old database
is untouched, but **orders placed since the cutover exist only in the container** and must be
re-entered by hand. Keep the old site and SQL Server instance until a full billing cycle has passed.
