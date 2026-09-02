#!/usr/bin/env bash
#
# One-time setup for the Phase 6.1 dress rehearsal on the Ubuntu dev box.
#
#   ./deploy/rehearsal/setup.sh [--force]
#
# Writes certificates, a CA bundle, a Data Protection PKCS#12, the four deploy/*.env files, the
# SPA's runtime-config.js, and a SQL script for the IdentityServer redirect URIs. Everything it
# writes is gitignored — this repository is public.
#
# Idempotent, and refuses to overwrite anything that already exists unless --force is given. The
# passwords it generates are random per run, so --force on a stack that is already up will leave
# the containers holding credentials the database no longer accepts.
set -euo pipefail

readonly DOMAIN="teslatuitionvideos.test"
readonly WWW="www.${DOMAIN}"
readonly AUTH="auth.${DOMAIN}"
readonly API="api.${DOMAIN}"

readonly REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly HERE="${REPO}/deploy/rehearsal"

FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m !!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mERR\033[0m %s\n' "$*" >&2; exit 1; }

# Returns 0 when the file should be written: absent, or --force.
should_write() {
    [[ ! -e "$1" || $FORCE -eq 1 ]] && return 0
    printf '    kept  %s\n' "${1#"${REPO}"/}"
    return 1
}

# Alphanumeric only, deliberately. Compose interpolates env_file values, so a `$` would be eaten
# silently (`P@ss$word1` arrives as `P@ss`), and an apostrophe cannot be represented at all —
# it breaks the parse of the whole file, not just its own line. 28 characters of mixed-case
# alphanumerics satisfies SQL Server's complexity rule without touching either hazard.
#
# No pipeline: `tr ... | head -c 28` closes the pipe early, and under `set -o pipefail` that
# SIGPIPE is a failure that takes the whole script down.
gen_password() {
    local raw
    raw="$(openssl rand -base64 48)"
    raw="${raw//[^A-Za-z0-9]/}"
    printf '%s' "${raw:0:28}"
}

# ---------------------------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------------------------
for tool in mkcert openssl docker; do
    command -v "$tool" >/dev/null || die "$tool is not installed"
done
docker compose version >/dev/null 2>&1 || die "docker compose v2 is not available"

mkdir -p "${HERE}/certs" "${HERE}/data"/{media,documents,backups} "${HERE}/data/logs"/{api,auth}

# The application containers run as 1654:1654 (docker-compose.prod.yml) and the SQL Server image
# drops to 10001. Both are baked into the images, so they are constants here, not choices.
readonly APP_UID=1654
readonly MSSQL_UID=10001
readonly HOST_UID="$(id -u)"

# ---------------------------------------------------------------------------------------------
# TLS
# ---------------------------------------------------------------------------------------------
say "TLS certificate for ${DOMAIN}"
if should_write "${HERE}/certs/cert.pem"; then
    mkcert -cert-file "${HERE}/certs/cert.pem" \
           -key-file  "${HERE}/certs/key.pem" \
           "${DOMAIN}" "*.${DOMAIN}" >/dev/null
    printf '    wrote certs/cert.pem, certs/key.pem\n'
fi

# The chiseled images have no shell, so `update-ca-certificates` cannot be run inside them. The
# bundle is assembled here and mounted over the image's copy instead.
say "CA bundle (system trust + mkcert root)"
if should_write "${HERE}/ca-bundle.crt"; then
    caroot="$(mkcert -CAROOT)"
    [[ -f "${caroot}/rootCA.pem" ]] || die "mkcert root CA not found at ${caroot}/rootCA.pem — run: mkcert -install"
    cat /etc/ssl/certs/ca-certificates.crt "${caroot}/rootCA.pem" > "${HERE}/ca-bundle.crt"
    printf '    wrote ca-bundle.crt (%s certificates)\n' "$(grep -c 'BEGIN CERTIFICATE' "${HERE}/ca-bundle.crt")"
fi

# ---------------------------------------------------------------------------------------------
# Secrets
# ---------------------------------------------------------------------------------------------
# Read back rather than regenerated when the env file already exists, so re-running without
# --force cannot desynchronise the .pfx from the password the containers are started with.
say "Data Protection certificate"
if [[ -f "${HERE}/dataprotection.pfx" && -f "${REPO}/deploy/api.env" && $FORCE -eq 0 ]]; then
    DP_PASSWORD="$(grep -oP "^DataProtection__CertificatePassword='\K[^']*" "${REPO}/deploy/api.env")"
    printf '    kept  dataprotection.pfx\n'
else
    DP_PASSWORD="$(gen_password)"
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
        -keyout "$tmp/dp.key" -out "$tmp/dp.crt" \
        -subj "/CN=TTV Data Protection (rehearsal)" 2>/dev/null
    openssl pkcs12 -export -inkey "$tmp/dp.key" -in "$tmp/dp.crt" \
        -out "${HERE}/dataprotection.pfx" -passout "pass:${DP_PASSWORD}" 2>/dev/null
    chmod 600 "${HERE}/dataprotection.pfx"   # relaxed to 640 with group 1654 below
    printf '    wrote dataprotection.pfx\n'
fi

if [[ -f "${REPO}/deploy/sql.env" && $FORCE -eq 0 ]]; then
    SA_PASSWORD="$(grep -oP "^MSSQL_SA_PASSWORD='\K[^']*" "${REPO}/deploy/sql.env")"
else
    SA_PASSWORD="$(gen_password)"
fi
PEPPER="$(gen_password)"

# ---------------------------------------------------------------------------------------------
# Compose interpolation
# ---------------------------------------------------------------------------------------------
say "Compose environment"
if should_write "${REPO}/.env.rehearsal"; then
    cat > "${REPO}/.env.rehearsal" <<EOF
# Generated by deploy/rehearsal/setup.sh. Gitignored.
#
#   docker compose --env-file .env.rehearsal \\
#     -f docker-compose.prod.yml -f docker-compose.rehearsal.yml up -d
#
# Read by Compose for \${...} substitution in the compose files. NOT passed into containers —
# application configuration lives in deploy/*.env.

# Unused by the production stack; present because docker-compose.yml shares this project.
MSSQL_SA_PASSWORD='${SA_PASSWORD}'

TTV_VERSION=1.7.0

# Loopback-published alongside the proxy, so each service can be probed directly when something
# fails and it is not yet clear which side of the proxy it failed on.
TTV_WWW_PORT=5173
TTV_API_PORT=5002
TTV_AUTH_PORT=5001

TTV_MEDIA_PATH=./deploy/rehearsal/data/media
TTV_DOCUMENTS_PATH=./deploy/rehearsal/data/documents
TTV_BACKUPS_PATH=./deploy/rehearsal/data/backups
TTV_LOGS_PATH=./deploy/rehearsal/data/logs
TTV_DP_CERT_PATH=./deploy/rehearsal/dataprotection.pfx
TTV_WWW_CONFIG_PATH=./deploy/www-config

# Build args only — ignored by \`up\`, which uses the pre-built images. The rehearsal overrides
# these at run time through runtime-config.js instead, which is the mechanism production uses to
# promote one image between environments, so exercising it here is part of the test.
PUBLIC_OIDC_AUTHORITY=https://${AUTH}
PUBLIC_API_BASEURL=https://${API}
PUBLIC_ISTESTENVIRONMENT=true
PUBLIC_PAYFAST_ENGINE_URL=
PUBLIC_ANNOUNCEMENT_ACTIVE=false
PUBLIC_ANNOUNCEMENT_ID=
PUBLIC_ANNOUNCEMENT_TITLE=
PUBLIC_ANNOUNCEMENT_MESSAGE=
PUBLIC_ANNOUNCEMENT_ENDDATE=
PUBLIC_BANKACCOUNT_BANKNAME=
PUBLIC_BANKACCOUNT_ACCOUNTNUMBER=
PUBLIC_BANKACCOUNT_BRANCHCODE=
EOF
    printf '    wrote .env.rehearsal\n'
fi

# ---------------------------------------------------------------------------------------------
# Application configuration
# ---------------------------------------------------------------------------------------------
# Every value single-quoted: Compose interpolates env_file values, and single quotes are what
# disable it. Do not double the dollars inside them — 'a$$b' arrives as a$$b, literally.
readonly CONN="Server=sqlserver,1433;Database=TTV;User Id=sa;Password=${SA_PASSWORD};Encrypt=True;TrustServerCertificate=True"

say "Application configuration"
if should_write "${REPO}/deploy/sql.env"; then
    printf "MSSQL_SA_PASSWORD='%s'\n" "${SA_PASSWORD}" > "${REPO}/deploy/sql.env"
    chmod 600 "${REPO}/deploy/sql.env"; printf '    wrote deploy/sql.env\n'
fi

if should_write "${REPO}/deploy/dbdeploy.env"; then
    printf "ConnectionStrings__DataContext='%s'\n" "${CONN}" > "${REPO}/deploy/dbdeploy.env"
    chmod 600 "${REPO}/deploy/dbdeploy.env"; printf '    wrote deploy/dbdeploy.env\n'
fi

if should_write "${REPO}/deploy/api.env"; then
    cat > "${REPO}/deploy/api.env" <<EOF
# Generated by deploy/rehearsal/setup.sh — REHEARSAL VALUES, not production ones.
ConnectionStrings__DataContext='${CONN}'

# The public origin, not http://auth:8080. JwtBearer refuses a plain-http authority, and the iss
# claim in a real token is the public origin either way. Reachable from inside the container
# because the proxy carries that name as a network alias on \`edge\`.
IdentityServer__Authority='https://${AUTH}'
IdentityServer__Audience='https://${AUTH}/resources'

Cors__AllowedOrigins__0='https://${WWW}'

# The proxy sits on this subnet, so this is the value production needs too — and unlike the
# Windows host, here it can actually be confirmed.
ForwardedHeaders__KnownNetworks__0='172.28.0.0/24'

DataProtection__CertificatePassword='${DP_PASSWORD}'

SystemSettings__DiscountVoucherPepper='${PEPPER}'
SystemSettings__IsTestEnvironment='true'

SystemSettings__EmailSettings__SmtpHost='mailpit'
SystemSettings__EmailSettings__SmtpPort='1025'
SystemSettings__EmailSettings__EnableSsl='false'
SystemSettings__EmailSettings__SmtpUsername=''
SystemSettings__EmailSettings__SmtpPassword=''
SystemSettings__EmailSettings__DefaultFrom='noreply@${DOMAIN}'
SystemSettings__EmailSettings__DefaultTo='admin@${DOMAIN}'

# Sandbox throughout. NotifyUrl is server-to-server from Payfast's network, so it is unreachable
# from here without a tunnel — see deploy/rehearsal/README.md.
SystemSettings__PayfastSettings__MerchantId='10000100'
SystemSettings__PayfastSettings__MerchantKey='46f0cd694581a'
SystemSettings__PayfastSettings__Passphrase=''
SystemSettings__PayfastSettings__PayfastUrl='https://sandbox.payfast.co.za/onsite/process'
SystemSettings__PayfastSettings__PayfastValidationUrl='https://sandbox.payfast.co.za/eng/query/validate'
SystemSettings__PayfastSettings__ReturnUrl='https://${WWW}/order-complete'
SystemSettings__PayfastSettings__CancelUrl='https://${WWW}/payment-cancel'
SystemSettings__PayfastSettings__NotifyUrl='https://${API}/payments/confirm-payfast'
SystemSettings__PayfastSettings__AllowedHosts__0='sandbox.payfast.co.za'
SystemSettings__PayfastSettings__AllowedHosts__1='www.payfast.co.za'
EOF
    chmod 600 "${REPO}/deploy/api.env"; printf '    wrote deploy/api.env\n'
fi

if should_write "${REPO}/deploy/auth.env"; then
    cat > "${REPO}/deploy/auth.env" <<EOF
# Generated by deploy/rehearsal/setup.sh — REHEARSAL VALUES, not production ones.
ConnectionStrings__IdentityServer='${CONN}'
ConnectionStrings__DataContext='${CONN}'

Cors__AllowedOrigins__0='https://${WWW}'
ForwardedHeaders__KnownNetworks__0='172.28.0.0/24'

# Set here as well as in the mounted appsettings.Production.json, deliberately: this is the form
# production uses, so the rehearsal exercises it rather than only the seeding file. Without it,
# GET / and the password-reset page return 500. See deploy/auth.env.example.
IdentityServerSettings__Clients__0__ClientId='ttv_web_frontend'

# Must match deploy/api.env — one key ring, shared.
DataProtection__CertificatePassword='${DP_PASSWORD}'

# Unlicensed logs at Error level on every startup. Expected here; not a rehearsal failure.
Duende__IdentityServer__LicenseKey=''

# Compared as the string "True". Off for the rehearsal: the OAuth providers' redirect URIs are
# registered against the real production hostnames, not .test ones, so enabling them here would
# fail at Google's end rather than in anything worth testing.
Authentication__Google__Enabled='False'
Authentication__Facebook__Enabled='False'

SystemSettings__IsTestEnvironment='true'
SystemSettings__EmailSettings__SmtpHost='mailpit'
SystemSettings__EmailSettings__SmtpPort='1025'
SystemSettings__EmailSettings__EnableSsl='false'
SystemSettings__EmailSettings__SmtpUsername=''
SystemSettings__EmailSettings__SmtpPassword=''
SystemSettings__EmailSettings__DefaultFrom='noreply@${DOMAIN}'
SystemSettings__EmailSettings__DefaultTo='admin@${DOMAIN}'
EOF
    chmod 600 "${REPO}/deploy/auth.env"; printf '    wrote deploy/auth.env\n'
fi

# ---------------------------------------------------------------------------------------------
# SPA runtime configuration
# ---------------------------------------------------------------------------------------------
# Note what this does NOT do: rebuild ttv-www. The image carries production defaults baked in by
# Vite, and this file overrides them in the browser. That is the §4.6 mechanism, so pointing the
# rehearsal at .test hostnames is itself a test of it.
say "SPA runtime configuration"
if should_write "${REPO}/deploy/www-config/runtime-config.js"; then
    cat > "${REPO}/deploy/www-config/runtime-config.js" <<EOF
// Generated by deploy/rehearsal/setup.sh. Gitignored. Served to every visitor — no secrets.
window.__TTV_CONFIG__ = {
  PUBLIC_API_BASEURL: 'https://${API}',
  PUBLIC_OIDC_AUTHORITY: 'https://${AUTH}',
  PUBLIC_ISTESTENVIRONMENT: 'true',
  PUBLIC_PAYFAST_ENGINE_URL: 'https://sandbox.payfast.co.za/onsite/engine.js',
  PUBLIC_ANNOUNCEMENT_ACTIVE: 'false',
  PUBLIC_ANNOUNCEMENT_ID: 'rehearsal-1',
  PUBLIC_ANNOUNCEMENT_TITLE: 'Dress rehearsal',
  PUBLIC_ANNOUNCEMENT_MESSAGE: 'This is the Phase 6.1 rehearsal stack.',
  // A real date even while ACTIVE is false: Announcement.svelte compares it, and a blank string
  // is an Invalid Date, which is the one way to configure the banner correctly and still see it
  // never appear.
  PUBLIC_ANNOUNCEMENT_ENDDATE: '2027-12-31T23:59:59',
  PUBLIC_BANKACCOUNT_BANKNAME: 'Rehearsal Bank',
  PUBLIC_BANKACCOUNT_ACCOUNTNUMBER: '0000000000',
  PUBLIC_BANKACCOUNT_BRANCHCODE: '000000'
};
EOF
    printf '    wrote deploy/www-config/runtime-config.js\n'
fi

# ---------------------------------------------------------------------------------------------
# IdentityServer configuration for seeding
# ---------------------------------------------------------------------------------------------
# .dockerignore deliberately keeps appsettings.{Development,Production,Uat}.json out of the image,
# so a container has no IdentityServerSettings at all — `/seed` then migrates the schema and seeds
# nothing, silently, because every loop in SeedData.cs iterates an empty array. Production restores
# a backup and so never notices; a fresh rehearsal does.
#
# Derived from appsettings.Development.json rather than restated here, so it cannot drift from the
# configuration the application is developed against. Only the URIs change.
#
# No AllowedCorsOrigins: Config.GetClients() does not map it, and it would be inert anyway —
# HostingExtensions.cs registers a DefaultCorsPolicyService built from Cors:AllowedOrigins, which
# replaces IdentityServer's per-client ClientCorsOrigins lookup outright. CORS for the rehearsal
# comes from Cors__AllowedOrigins__0 in deploy/auth.env.
say "IdentityServer configuration"
if should_write "${HERE}/appsettings.Production.json"; then
    REHEARSAL_ORIGIN="https://${WWW}" \
    DEV_SETTINGS="${REPO}/TTV.Web/Auth/appsettings.Development.json" \
    OUT_SETTINGS="${HERE}/appsettings.Production.json" \
    python3 <<'PYEOF'
import json, io, os
src = json.load(io.open(os.environ["DEV_SETTINGS"], encoding="utf-8-sig"))
settings = src["IdentityServerSettings"]
origin = os.environ["REHEARSAL_ORIGIN"]
for client in settings["Clients"]:
    client["RedirectUris"] = [origin + "/authentication/login-callback",
                              origin + "/authentication/silent-renew.html"]
    client["PostLogoutRedirectUris"] = [origin + "/authentication/logout-callback"]
io.open(os.environ["OUT_SETTINGS"], "w", encoding="utf-8").write(
    json.dumps({"IdentityServerSettings": settings}, indent=2) + "\n")
PYEOF
    printf '    wrote deploy/rehearsal/appsettings.Production.json\n'
fi

# ---------------------------------------------------------------------------------------------
# IdentityServer redirect URIs
# ---------------------------------------------------------------------------------------------
# These live in the database, not in configuration, so neither an env file nor a rebuild can move
# them. A restored production backup carries the production hostnames and will reject every
# sign-in from the rehearsal origin with an invalid_request the SPA reports only as a failed login.
say "IdentityServer redirect URIs"
if should_write "${HERE}/redirect-uris.sql"; then
    cat > "${HERE}/redirect-uris.sql" <<EOF
-- Generated by deploy/rehearsal/setup.sh. Points the ttv_web_frontend client at the rehearsal
-- origin. Delete-and-insert rather than the identity_insert merge in
-- TTV.DatabaseDeploy/Scripts/UpdateReverseProxyRedirectUris.sql, because that one hard-codes row
-- ids that only hold for a freshly seeded database, not a restored one.
declare @Uri nvarchar(200) = N'https://${WWW}';
declare @ClientId int = (select [Id] from [auth_cfg].[Clients] where [ClientId] = N'ttv_web_frontend');
if @ClientId is null throw 50000, 'Client ttv_web_frontend not found — has the database been seeded or restored?', 1;

delete from [auth_cfg].[ClientRedirectUris] where [ClientId] = @ClientId;
insert into [auth_cfg].[ClientRedirectUris] ([ClientId], [RedirectUri]) values
    (@ClientId, @Uri + N'/authentication/login-callback'),
    -- Silent renew is a separate redirect URI and is easy to forget: sign-in succeeds without it
    -- and the session then dies at the first token refresh, an hour later.
    (@ClientId, @Uri + N'/authentication/silent-renew.html');

delete from [auth_cfg].[ClientPostLogoutRedirectUris] where [ClientId] = @ClientId;
insert into [auth_cfg].[ClientPostLogoutRedirectUris] ([ClientId], [PostLogoutRedirectUri]) values
    (@ClientId, @Uri + N'/authentication/logout-callback');

delete from [auth_cfg].[ClientCorsOrigins] where [ClientId] = @ClientId;
insert into [auth_cfg].[ClientCorsOrigins] ([ClientId], [Origin]) values (@ClientId, @Uri);

select [RedirectUri] from [auth_cfg].[ClientRedirectUris] where [ClientId] = @ClientId;
EOF
    printf '    wrote deploy/rehearsal/redirect-uris.sql\n'
fi

# ---------------------------------------------------------------------------------------------
# Ownership of the bind-mounted paths
# ---------------------------------------------------------------------------------------------
# On a Linux host the bind mount passes host uid/gid straight through, so a file this script
# creates as you is simply unreadable to the container's UID 1654 — and the failures are uneven:
# the .pfx throws a CryptographicException at startup, but an unwritable log directory produces
# no error at all, just no logs. Docker Desktop on Windows synthesizes ownership over 9p instead,
# so none of this reproduces there; it is a property of rehearsing on Linux, not a deployment bug.
#
# The chown runs inside a throwaway container because that process is root, which keeps this
# script sudo-free. Group ownership is what grants the container access; you stay the owner, so
# everything here remains yours to edit and delete from the host.
say "Ownership for the container UIDs"
docker run --rm -v "${HERE}:/r" alpine sh -c "
    chown ${HOST_UID}:${APP_UID}   /r/dataprotection.pfx && chmod 640 /r/dataprotection.pfx
    chown ${HOST_UID}:${APP_UID}   /r/data/logs/api /r/data/logs/auth
    chmod 775                      /r/data/logs/api /r/data/logs/auth
    chown ${HOST_UID}:${MSSQL_UID} /r/data/backups && chmod 775 /r/data/backups
" >/dev/null
printf '    dataprotection.pfx, data/logs/{api,auth} -> group %s\n' "${APP_UID}"
printf '    data/backups -> group %s\n' "${MSSQL_UID}"

# ---------------------------------------------------------------------------------------------
say "Done"
cat <<EOF

Next, and this is the only step needing sudo:

    echo '127.0.0.1  ${WWW} ${AUTH} ${API} ${DOMAIN}' | sudo tee -a /etc/hosts

Then follow deploy/rehearsal/README.md. Short version:

    docker compose --env-file .env.rehearsal \\
      -f docker-compose.prod.yml -f docker-compose.rehearsal.yml up -d sqlserver
    # ... seed or restore, then bring up the rest

EOF
[[ -z "$(ls -A "${HERE}/data/media")" ]] && \
    warn "deploy/rehearsal/data/media is empty — the video streaming test needs at least one file whose name matches a lesson's video in the catalogue."
exit 0
