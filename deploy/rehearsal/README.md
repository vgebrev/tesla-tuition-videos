# Phase 6.1 dress rehearsal

Runs the production stack on the Ubuntu dev box, behind real TLS, on hostnames shaped like
production. The point is to exercise `docker-compose.prod.yml` itself — this is an overlay on that
file, never a replacement, so a pass here says something about the file that ships.

Nothing in this directory goes to the Windows host. IIS keeps the edge job there.

## What stands in for what

| Production | Rehearsal |
|---|---|
| IIS + ARR, TLS on public certificates | `edge-proxy` (Caddy) on 443, TLS on mkcert certificates |
| `www` / `auth` / `api`.example.co.za | `www` / `auth` / `api`.teslatuitionvideos.test |
| SMTP relay | `mailpit`, UI on <http://127.0.0.1:8026> |
| Public CA in the image's trust store | `ca-bundle.crt` mounted over it |
| Windows bind mounts through the 9p bridge | native ext4 directories under `data/` |

`.test` rather than `.local`: `.local` is reserved for mDNS (RFC 6762), and with `avahi-daemon`
running and `mdns4_minimal` in `nsswitch.conf`, `/etc/hosts` resolution for it is unreliable.
`.test` is RFC 6761's reserved testing TLD and no resolver claims it.

The last row is the rehearsal's main blind spot, and it is deliberate: the 9p bridge's throughput
and the uid/gid it presents can only be measured on Windows. See "What this cannot tell you".

## Setup

Once:

```bash
./deploy/rehearsal/setup.sh
echo '127.0.0.1  www.teslatuitionvideos.test auth.teslatuitionvideos.test api.teslatuitionvideos.test teslatuitionvideos.test' \
  | sudo tee -a /etc/hosts
```

The script needs `mkcert -install` to have been run at some point — it has, if the Svelte dev
server's HTTPS works in your browser.

Then, to save repeating the file list on every command:

```bash
export COMPOSE_FILE=docker-compose.prod.yml:docker-compose.rehearsal.yml
export COMPOSE_ENV_FILES=.env.rehearsal
```

Every `docker compose` below assumes those are exported.

## Media

`setup.sh` creates `data/media` and `data/documents` empty and warns about it, because the
streaming test needs files whose names match lessons in the catalogue. Point them at a real
library with symlinks rather than copying 200 GB:

```bash
cd deploy/rehearsal/data
rmdir media documents                       # refuses if you have already put something there
ln -s ~/ttv-content/Videos    media
ln -s ~/ttv-content/Documents documents
```

The daemon resolves the symlink when it creates the bind mount, so this works even though
`docker inspect` reports the link path as the source. `mkdir -p` treats an existing
symlink-to-directory as a no-op, so re-running `setup.sh` leaves them alone.

Both mounts are `:ro`, so the container cannot modify the library — worth keeping that way when
the target is real content rather than a scratch copy. The files need to be readable by UID 1654,
which for a normal `rw-r--r--` library they already are; do **not** chown a real library to suit
the container.

Recreate the API after linking, since the mount source is resolved at container creation:

```bash
docker compose up -d --force-recreate api
```

The catalogue derives each video's filename from the lesson title (`SampleData.cs`), so a lesson
titled `Forces in Equilibrium` wants `Forces in Equilibrium.mp4` at the top level of the media
directory. Thumbnails and limited-access clips live in subdirectories and are not part of that
match.

## Database

Bring up SQL Server on its own first — the other services wait on its health check anyway, and
doing it in one step makes a connection failure unambiguous.

```bash
docker compose up -d sqlserver
docker compose logs -f sqlserver     # wait for "SQL Server is now ready"
```

**Either** seed a fresh database:

```bash
docker compose run --rm auth /seed          # Identity + Duende schema, client, roles, users
docker compose run --rm dbdeploy            # app schema + lesson catalogue
```

This only works because the overlay mounts `deploy/rehearsal/appsettings.Production.json` into the
auth container. `.dockerignore` keeps `appsettings.{Development,Production,Uat}.json` out of the
image, so a stock container has no `IdentityServerSettings` at all — and `/seed` then migrates the
schema and seeds *nothing*, reporting "Done seeding database" either way, because every loop in
`SeedData.cs` iterates an empty array. The tell is `select count(*) from auth_cfg.Clients`
returning 0. `setup.sh` derives that file from `appsettings.Development.json` with the rehearsal
URIs substituted, so the seeded client is already correct and the redirect-URI script below is
**not needed on this path**.

Seed users are `admin@example.com` and `demo@example.com`, password `SecurePassword123!`, both in
the `admin` role.

**or** restore a production backup, which is the more faithful rehearsal and also rehearses the
restore itself. Drop the `.bak` in `deploy/rehearsal/data/backups/` — it is mounted at
`/var/opt/mssql/backups` — then:

```bash
docker compose exec sqlserver /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa \
  -P "$(grep -oP "^MSSQL_SA_PASSWORD='\K[^']*" deploy/sql.env)" -C \
  -Q "RESTORE DATABASE TTV FROM DISK='/var/opt/mssql/backups/TTV.bak' WITH MOVE 'TTV' TO '/var/opt/mssql/data/TTV.mdf', MOVE 'TTV_log' TO '/var/opt/mssql/data/TTV_log.ldf', REPLACE"
```

Expect Duende to log that it could not unprotect its signing key, rotate in a fresh one, and
invalidate every persisted grant. That is **not** a rehearsal failure — it is §6.3 happening on
schedule. Production's key ring is DPAPI-encrypted against the Windows machine and content-root
path, and those keys cannot cross into a Linux container. Everyone gets logged out once.

**On the restore path only**, point the client at the rehearsal origin. Redirect URIs live in the
database, so no env file or rebuild can move them, and a production backup carries the production
hostnames:

```bash
docker compose exec -T sqlserver /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa \
  -P "$(grep -oP "^MSSQL_SA_PASSWORD='\K[^']*" deploy/sql.env)" -C -d TTV \
  < deploy/rehearsal/redirect-uris.sql
```

Skipping this produces a sign-in that fails with `invalid_request` and an SPA that reports only
"login failed" — the single most likely way to lose an hour here.

## Up

```bash
docker compose up -d
docker compose ps
```

Then <https://www.teslatuitionvideos.test>.

## The §6.1 checklist

- [ ] `/health` on both services, through the proxy and directly:
      `curl -sS https://api.teslatuitionvideos.test/health` and `curl -sS http://127.0.0.1:5002/health`
- [ ] **Forwarded headers.** `docker compose logs api | grep 'HTTP GET'` — the client address must
      be the proxy's `172.28.0.x`, and the scheme `https`. If it reads `http`, `KnownNetworks` did
      not match and IdentityServer is advertising `http://` URLs.
- [ ] Discovery document: `curl -sS https://auth.teslatuitionvideos.test/.well-known/openid-configuration | grep issuer`
      — every URL in it must be `https://auth.teslatuitionvideos.test`, not `http://` and not `auth:8080`.
- [ ] Sign in, sign out, and leave a tab open past the access-token lifetime to prove silent renew.
- [ ] Catalogue browse; video stream **with seeking**, which is what proves range requests survive
      the proxy; document download.
- [ ] Cart → order → manual bank transfer → admin completes the order → confirmation mail in Mailpit.
- [ ] Admin: issue a discount voucher, redeem it on an order.
- [ ] Log files exist and are growing: `ls -l deploy/rehearsal/data/logs/{api,auth}`. Serilog fails
      silently on an unwritable directory, so an empty directory here is a finding, not a nothing.
- [ ] `docker compose restart auth && docker compose logs auth | grep -i "key ring\|signing"` — the
      signing key must **not** rotate. If it does, the `ttv-dataprotection` volume is not doing its
      job and every deploy will log all users out.

## What this cannot tell you

- **Media throughput.** These are ext4 directories, not Windows bind mounts through 9p. The
  benchmark that decides bind-mount vs VHDX has to run on the Windows host (§6.2).
- **Mount ownership.** Same reason — what uid/gid the bridge presents to UID 1654 is a Windows
  question.
- **Whether IIS/ARR presents a source address inside `172.28.0.0/24`.** Caddy does, being on that
  network. Docker Desktop's mirrored networking may not.
- **The Payfast ITN callback.** `NotifyUrl` is server-to-server from Payfast's network, so it
  cannot reach `.test`. Either expose the API through a Cloudflare tunnel and set `NotifyUrl` to
  the tunnel, or test the manual bank transfer path here and leave Payfast for the
  sandbox check during the cutover window (deploy/README.md).
- **Google / Facebook sign-in.** Their redirect URIs are registered against the real hostnames,
  so both are disabled in the generated `auth.env`.

## Teardown

```bash
docker compose down                 # keeps the database and the key ring
docker compose down -v              # destroys both
```

`down -v` removes `ttv-mssql-data` and `ttv-dataprotection` — the same volume names production
uses. Harmless here; worth reading twice before running it anywhere else.
