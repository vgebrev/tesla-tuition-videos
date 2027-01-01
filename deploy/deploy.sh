#!/usr/bin/env bash
#
# Build the TTV container images locally and import them on the deployment host.
#
#   ./deploy/deploy.sh [options]
#
# This is the first increment of plan §4.5 ("Build and transfer"). It stops short of starting
# anything: it builds the four images, ships them to the host's Docker engine, and syncs the
# committed compose files beside them. Bringing the stack up and the cutover itself stay manual —
# see the "Next" block it prints, and deploy/README.md.
#
# Configuration lives in deploy/deploy.env (gitignored, matched by /deploy/*.env):
#   cp deploy/deploy.env.example deploy/deploy.env && chmod 600 deploy/deploy.env
#
# The SPA's baked PUBLIC_* defaults come from deploy/build.prod.env:
#   cp deploy/build.env.example deploy/build.prod.env
#
# Why plain `docker build` and not `docker compose build`: compose interpolates the whole model
# before running any command, so `docker compose build` demands TTV_MEDIA_PATH, TTV_LOGS_PATH,
# TTV_DP_CERT_PATH and the three port variables — every one of which describes the *deployment*
# host and none of which a build machine has. Measured, not assumed: `compose build` on this repo
# with only TTV_VERSION set exits with twelve "required variable ... is missing a value" errors.
set -euo pipefail

readonly REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m !!\033[0m %s\n' "$*" >&2; }
ok()   { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mERR\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------------------------
VERSION=""
BUILD_ENV=""
SKIP_TESTS=0
BUILD_ONLY=0
NO_CACHE=0
KEEP_TAR=0

usage() {
    cat <<'EOF'
Usage: deploy/deploy.sh [options]

  -v, --version VERSION   override the derived image tag.
      --build-env FILE    override deploy/build.prod.env.
      --skip-tests        skip `dotnet test` and vitest.
      --build-only        build and save the tarball locally; no ssh, no scp.
      --no-cache          pass --no-cache to every docker build.
      --keep-tar          keep the local tarball instead of deleting it on success.
  -h, --help              this message.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -v|--version)  VERSION="${2:?--version needs a value}"; shift 2 ;;
        --build-env)   BUILD_ENV="${2:?--build-env needs a value}"; shift 2 ;;
        --skip-tests)  SKIP_TESTS=1; shift ;;
        --build-only)  BUILD_ONLY=1; shift ;;
        --no-cache)    NO_CACHE=1; shift ;;
        --keep-tar)    KEEP_TAR=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             usage >&2; die "unknown argument: $1" ;;
    esac
done

# ---------------------------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------------------------
readonly CONFIG_FILE="${DEPLOY_ENV_FILE:-${REPO}/deploy/deploy.env}"
if [[ ! -f "$CONFIG_FILE" ]]; then
    die "configuration not found: ${CONFIG_FILE#"${REPO}"/}
    cp deploy/deploy.env.example deploy/deploy.env && chmod 600 deploy/deploy.env"
fi
# shellcheck source=/dev/null
source "$CONFIG_FILE"

# Report every missing key at once rather than one per run.
require_var() {
    local missing=() name
    for name in "$@"; do [[ -n "${!name:-}" ]] || missing+=("$name"); done
    if [[ ${#missing[@]} -gt 0 ]]; then
        printf '\033[1;31mERR\033[0m missing required keys in %s:\n' "${CONFIG_FILE#"${REPO}"/}" >&2
        printf '      - %s\n' "${missing[@]}" >&2
        die "see deploy/deploy.env.example for the full list"
    fi
}
if [[ $BUILD_ONLY -eq 0 ]]; then
    require_var REMOTE_HOST REMOTE_DEPLOY_DIR
fi
KEEP_IMAGE_VERSIONS="${KEEP_IMAGE_VERSIONS:-3}"

BUILD_ENV="${BUILD_ENV:-${REPO}/deploy/build.prod.env}"
[[ -f "$BUILD_ENV" ]] || die "SPA build arguments not found: ${BUILD_ENV#"${REPO}"/}
    cp deploy/build.env.example deploy/build.prod.env"

# ---------------------------------------------------------------------------------------------
# Version
# ---------------------------------------------------------------------------------------------
# Tag = assembly version + commit, per plan §4.5. The assembly version alone is not enough: it read
# 1.7.0 for the whole of Phase 4, so every rebuild reused the same tag while the source moved, and
# the §6.1 rehearsal then ran for a day against an image built before runtime-config.js existed.
#
# `-dirty` counts modified *and* untracked files (`git status --porcelain` skips ignored ones), on
# the grounds that an untracked .cs file is compiled into the image just as surely as a modified
# one. Gitignored files — deploy/*.env, .env — never trip it.
if [[ -z "$VERSION" ]]; then
    base="$(grep -oP 'AssemblyInformationalVersion\("\K[^"]+' "${REPO}/AssemblyVersionInfo.cs")" \
        || die "could not read the version from AssemblyVersionInfo.cs"
    sha="$(git -C "$REPO" rev-parse --short HEAD)"
    dirty=""
    [[ -z "$(git -C "$REPO" status --porcelain)" ]] || dirty="-dirty"
    VERSION="${base}-${sha}${dirty}"
fi
readonly VERSION
readonly TAR_FILE="ttv-${VERSION}.tar.gz"
readonly IMAGES=(ttv-api ttv-auth ttv-www ttv-dbdeploy)

say "Version ${VERSION}"
[[ "$VERSION" == *-dirty ]] && warn "working tree is not clean — this image cannot be traced to a commit"
printf '    branch %s, commit %s\n' \
    "$(git -C "$REPO" rev-parse --abbrev-ref HEAD)" "$(git -C "$REPO" rev-parse --short HEAD)"

# The deployment host is Windows and ssh lands in cmd.exe, so anything cmd parses as a path
# (mkdir, del, if not exist) needs backslashes. The docker CLI itself accepts either.
win_path() { printf '%s' "${1//\//\\}"; }

# ---------------------------------------------------------------------------------------------
# Cleanup on failure
# ---------------------------------------------------------------------------------------------
# Deliberately cleanup, not rollback. Nothing this script does is live: the images it loads are
# tags no container references until someone runs `up`, so a failed run leaves the running stack
# untouched. What it does have to clean up is the tarball, at both ends — 300+ MB left in
# C:/ttv after every failure adds up on a host that also holds a 75 GB media library.
LOCAL_TAR_WRITTEN=0
REMOTE_TAR_WRITTEN=0
cleanup() {
    local rc=$?
    [[ $rc -eq 0 && $KEEP_TAR -eq 1 ]] && return 0
    if [[ $LOCAL_TAR_WRITTEN -eq 1 ]]; then rm -f "${REPO}/${TAR_FILE}"; fi
    if [[ $REMOTE_TAR_WRITTEN -eq 1 ]]; then
        ssh "$REMOTE_HOST" "del /Q \"$(win_path "${REMOTE_DEPLOY_DIR}/${TAR_FILE}")\" 2>nul" \
            >/dev/null 2>&1 || warn "could not remove ${TAR_FILE} from ${REMOTE_HOST}"
    fi
    return $rc
}
trap cleanup EXIT

# ---------------------------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------------------------
say "Preflight"
command -v docker >/dev/null || die "docker is not installed"
docker info >/dev/null 2>&1  || die "the local docker engine is not reachable"
ok "local docker $(docker version --format '{{.Server.Version}}')"

if [[ $SKIP_TESTS -eq 0 ]]; then
    command -v dotnet >/dev/null || die "dotnet is not installed (or pass --skip-tests)"
    command -v npm    >/dev/null || die "npm is not installed (or pass --skip-tests)"
fi

if [[ $BUILD_ONLY -eq 0 ]]; then
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$REMOTE_HOST" "echo ok" >/dev/null 2>&1 \
        || die "cannot ssh to '${REMOTE_HOST}' non-interactively — check ~/.ssh/config and the key"
    remote_docker="$(ssh "$REMOTE_HOST" "docker version --format \"{{.Server.Version}}\"" 2>/dev/null | tr -d '\r')"
    [[ -n "$remote_docker" ]] || die "docker is not reachable on ${REMOTE_HOST} — is Docker Desktop running?"
    ok "${REMOTE_HOST} docker ${remote_docker}"
fi

# The two load-bearing PUBLIC_* values are baked into the SPA bundle as the fallback used whenever
# runtime-config.js is missing a key. Plan §4.5: a build run against .env.example produces a
# working SPA pointed at api.example.co.za, and nothing about it looks wrong.
set -a; # shellcheck source=/dev/null
source "$BUILD_ENV"; set +a
for key in PUBLIC_OIDC_AUTHORITY PUBLIC_API_BASEURL; do
    [[ -n "${!key:-}" ]] || die "${key} is empty in ${BUILD_ENV#"${REPO}"/} — the Dockerfile will reject the build"
    # Any host carrying the label `example` is a template value, whatever the TLD.
    # `.test` and `.localhost` are deliberately NOT rejected — the §6.1 rehearsal legitimately
    # targets teslatuitionvideos.test, which carries no `example` label.
    [[ ! "${!key,,}" =~ (example|your-?domain|\.invalid) ]] \
        || die "${key} looks like a template placeholder (${!key}) in ${BUILD_ENV#"${REPO}"/} — \
a build against placeholders yields a working SPA silently pointed at the wrong hosts"
done
ok "SPA build args from ${BUILD_ENV#"${REPO}"/} (${PUBLIC_API_BASEURL})"

# ---------------------------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------------------------
if [[ $SKIP_TESTS -eq 1 ]]; then
    warn "skipping tests"
else
    say "Tests"
    ( cd "$REPO" && dotnet test TTV.sln --nologo --verbosity quiet ) || die "dotnet test failed"
    # `npm run test` is bare `vitest`, which watches; one-shot needs `vitest run`.
    ( cd "${REPO}/TTV.Web/Svelte" && npx vitest run --silent ) || die "vitest failed"
    ok "backend and frontend tests pass"
fi

# ---------------------------------------------------------------------------------------------
# Build
# ---------------------------------------------------------------------------------------------
# All four build from the repository root as context: the projects reference siblings and
# AssemblyVersionInfo.cs at the root, and Docker only reads .dockerignore from the context root.
say "Build"
# --pull because the Dockerfiles use floating base tags (aspnet:10.0-…): without it Docker reuses
# whatever is cached here, and a rebuild months later still ships the .NET runtime of the first one.
build_flags=(--pull)
[[ $NO_CACHE -eq 1 ]] && build_flags+=(--no-cache)

build_image() {
    local name="$1" dockerfile="$2"; shift 2
    printf '    building %s:%s\n' "$name" "$VERSION"
    docker build "${build_flags[@]}" "$@" \
        -f "${REPO}/${dockerfile}" -t "${name}:${VERSION}" "$REPO" \
        || die "docker build failed for ${name}"
}

# Every PUBLIC_* the www Dockerfile declares, passed explicitly. An unset build arg is an empty
# string rather than an error, so a key silently dropped here bakes a blank into the bundle.
www_args=()
for key in PUBLIC_OIDC_AUTHORITY PUBLIC_API_BASEURL PUBLIC_PAYFAST_ENGINE_URL \
           PUBLIC_ISTESTENVIRONMENT PUBLIC_ANNOUNCEMENT_ACTIVE PUBLIC_ANNOUNCEMENT_ID \
           PUBLIC_ANNOUNCEMENT_TITLE PUBLIC_ANNOUNCEMENT_MESSAGE PUBLIC_ANNOUNCEMENT_ENDDATE \
           PUBLIC_BANKACCOUNT_BANKNAME PUBLIC_BANKACCOUNT_ACCOUNTNUMBER PUBLIC_BANKACCOUNT_BRANCHCODE; do
    www_args+=(--build-arg "${key}=${!key:-}")
done

build_image ttv-api      TTV.Web/Api/Dockerfile
build_image ttv-auth     TTV.Web/Auth/Dockerfile
build_image ttv-dbdeploy TTV.DatabaseDeploy/Dockerfile
build_image ttv-www      TTV.Web/Svelte/Dockerfile "${www_args[@]}"
ok "four images built"

# ---------------------------------------------------------------------------------------------
# Image self-check
# ---------------------------------------------------------------------------------------------
# The §4.5 failure was invisible from outside: every container healthy, every endpoint 200, and the
# SPA quietly calling api.example.co.za out of a stale image. These three checks are what would
# have caught it, and they cost a second. nginx-unprivileged is alpine, so it has a shell to run
# them in — the .NET images, being chiseled, do not.
say "Image self-check"
www_probe="$(docker run --rm --entrypoint sh "ttv-www:${VERSION}" -c '
    grep -q "runtime-config.js" /usr/share/nginx/html/index.html && echo "tag=yes"       || echo "tag=NO"
    grep -q "runtime-config.js" /etc/nginx/conf.d/default.conf   && echo "nginx=yes"     || echo "nginx=NO"
    cat /usr/share/nginx/html/_app/env.js 2>/dev/null | tr -d "\n" | head -c 2000
')" || die "could not inspect ttv-www:${VERSION}"

[[ "$www_probe" == *"tag=yes"*   ]] || die "ttv-www:${VERSION} has no <script src=\"/runtime-config.js\"> in index.html — the image predates the §4.6 mechanism and would silently ignore the mounted config"
[[ "$www_probe" == *"nginx=yes"* ]] || die "ttv-www:${VERSION} nginx config has no /runtime-config.js location — the mount would fall through to the SPA catch-all and return index.html"
if [[ "$www_probe" == *"${PUBLIC_API_BASEURL}"* ]]; then
    ok "runtime-config mechanism present; _app/env.js baked with ${PUBLIC_API_BASEURL}"
else
    warn "_app/env.js does not contain ${PUBLIC_API_BASEURL} — check the baked fallback by hand:"
    warn "  docker run --rm --entrypoint sh ttv-www:${VERSION} -c 'cat /usr/share/nginx/html/_app/env.js'"
fi

# `docker images` timestamps against `git log`, printed rather than asserted: BuildKit reuses the
# created-date of a fully cached image, so an unchanged rebuild legitimately shows an old date.
docker images --filter "reference=ttv-*:${VERSION}" \
    --format '{{.Repository}}:{{.Tag}}  {{.Size}}  built {{.CreatedSince}}' | sed 's/^/    /'

if [[ $BUILD_ONLY -eq 1 ]]; then
    say "Save"
    docker save "${IMAGES[@]/%/:${VERSION}}" | gzip > "${REPO}/${TAR_FILE}" || die "docker save failed"
    LOCAL_TAR_WRITTEN=1
    KEEP_TAR=1   # --build-only exists to produce the tarball; deleting it would be perverse
    ok "wrote ${TAR_FILE} ($(du -h "${REPO}/${TAR_FILE}" | cut -f1))"
    say "Done (--build-only: nothing was transferred)"
    exit 0
fi

# ---------------------------------------------------------------------------------------------
# Save and transfer
# ---------------------------------------------------------------------------------------------
say "Save"
docker save "${IMAGES[@]/%/:${VERSION}}" | gzip > "${REPO}/${TAR_FILE}" || die "docker save failed"
LOCAL_TAR_WRITTEN=1
ok "wrote ${TAR_FILE} ($(du -h "${REPO}/${TAR_FILE}" | cut -f1))"

say "Transfer to ${REMOTE_HOST}:${REMOTE_DEPLOY_DIR}"
ssh "$REMOTE_HOST" "if not exist \"$(win_path "$REMOTE_DEPLOY_DIR")\" mkdir \"$(win_path "$REMOTE_DEPLOY_DIR")\"" \
    || die "could not create ${REMOTE_DEPLOY_DIR} on ${REMOTE_HOST}"
scp -q "${REPO}/${TAR_FILE}" "${REMOTE_HOST}:${REMOTE_DEPLOY_DIR}/" || die "scp of the image tarball failed"
REMOTE_TAR_WRITTEN=1
ok "copied ${TAR_FILE}"

say "Load on ${REMOTE_HOST}"
ssh "$REMOTE_HOST" "docker load -i \"${REMOTE_DEPLOY_DIR}/${TAR_FILE}\"" || die "remote docker load failed"

# ---------------------------------------------------------------------------------------------
# Compose files
# ---------------------------------------------------------------------------------------------
# Only files git tracks are ever sent. That is the safety property, not a convenience: everything
# carrying a credential or a host path — .env, deploy/*.env, the runtime-config.js the
# host actually serves — is gitignored precisely because this is a public repository, and refusing
# to send an untracked file is what stops this script overwriting the host's filled-in copies with
# templates. The compose files must sit above deploy/ on the host, mirroring the repo layout, so
# that `env_file: ./deploy/api.env` resolves.
say "Sync compose files"
SYNC_FILES=(
    docker-compose.prod.yml
    .env.example
    deploy/api.env.example
    deploy/auth.env.example
    deploy/sql.env.example
    deploy/dbdeploy.env.example
    deploy/Convert-AppSettingsToEnv.ps1
    deploy/www-config/runtime-config.js.example
    deploy/README.md
    deploy/cutover/check-media.sh
    deploy/cutover/cutover.sh
    deploy/cutover/media-paths.sql
    deploy/cutover/migrate.sql
    deploy/cutover/reset-keys.sql
    deploy/cutover/row-counts.sql
    deploy/iis/www/web.config
    deploy/iis/api/web.config
    deploy/iis/auth/web.config
)
for f in "${SYNC_FILES[@]}"; do
    git -C "$REPO" ls-files --error-unmatch "$f" >/dev/null 2>&1 \
        || die "refusing to sync '$f': it is not tracked by git, so it may hold host values or secrets"
done

# Group by destination directory so each scp is one connection rather than one per file.
for dir in . deploy deploy/www-config deploy/cutover deploy/iis/www deploy/iis/api deploy/iis/auth; do
    files=()
    for f in "${SYNC_FILES[@]}"; do [[ "$(dirname "$f")" == "$dir" ]] && files+=("${REPO}/${f}"); done
    [[ ${#files[@]} -eq 0 ]] && continue
    if [[ "$dir" == "." ]]; then dest="$REMOTE_DEPLOY_DIR"; else dest="${REMOTE_DEPLOY_DIR}/${dir}"; fi
    ssh "$REMOTE_HOST" "if not exist \"$(win_path "$dest")\" mkdir \"$(win_path "$dest")\"" \
        || die "could not create ${dest} on ${REMOTE_HOST}"
    scp -q "${files[@]}" "${REMOTE_HOST}:${dest}/" || die "scp to ${dest} failed"
    printf '    %s → %s\n' "${#files[@]} file(s)" "$dest"
done
ok "${#SYNC_FILES[@]} tracked files synced"

# The SQL Server image is pulled, not shipped: it is ~1.6 GB of bytes Microsoft already serves, and
# the tag is read out of the compose file rather than restated here so the two cannot drift.
SQL_IMAGE="$(grep -oP '^\s+image:\s*\Kmcr\.microsoft\.com/mssql/server:\S+' "${REPO}/docker-compose.prod.yml")" \
    || die "no mcr.microsoft.com/mssql/server image found in docker-compose.prod.yml — has the pin moved?"
say "SQL Server base image (${SQL_IMAGE})"
if ssh "$REMOTE_HOST" "docker image inspect ${SQL_IMAGE} >nul 2>&1" 2>/dev/null; then
    ok "already present on ${REMOTE_HOST}"
else
    ssh "$REMOTE_HOST" "docker pull ${SQL_IMAGE}" || warn "pull failed — the stack will not start until this image is present"
fi

# ---------------------------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------------------------
say "Loaded on ${REMOTE_HOST}"
# `docker images` takes at most one repository argument, so the four are named as reference
# filters instead, which OR together.
loaded_filters=""
for image in "${IMAGES[@]}"; do loaded_filters+=" --filter reference=${image}:${VERSION}"; done
loaded="$(ssh "$REMOTE_HOST" "docker images${loaded_filters} --format \"{{.Repository}}:{{.Tag}}  {{.Size}}\"" | tr -d '\r')" \
    || die "could not list images on ${REMOTE_HOST} after the load"
[[ "$(grep -c . <<< "$loaded")" -eq ${#IMAGES[@]} ]] \
    || die "expected ${#IMAGES[@]} images tagged ${VERSION} on ${REMOTE_HOST}, found:
${loaded:-<none>}"
sed 's/^/    /' <<< "$loaded"

# A compose parse on the host is the cheapest way to find a missing variable, and it finds it now
# rather than at `up` time. Skipped silently when the env file has not been created yet, which is
# the expected state on a first run.
ENV_FILE=".env"; COMPOSE_ARGS="-f docker-compose.prod.yml"
if ssh "$REMOTE_HOST" "if exist \"$(win_path "${REMOTE_DEPLOY_DIR}/${ENV_FILE}")\" (exit 0) else (exit 1)" 2>/dev/null; then
    say "Validating the compose model on ${REMOTE_HOST}"
    if ssh "$REMOTE_HOST" "cd /d \"$(win_path "$REMOTE_DEPLOY_DIR")\" && docker compose --env-file ${ENV_FILE} ${COMPOSE_ARGS} config -q"; then
        ok "compose model parses"
    else
        warn "the compose model does not parse on the host — fix ${ENV_FILE} before running up"
    fi
else
    warn "${REMOTE_DEPLOY_DIR}/${ENV_FILE} does not exist yet; skipping the compose parse check"
fi

# ---------------------------------------------------------------------------------------------
# Remote image retention
# ---------------------------------------------------------------------------------------------
# Ranked by creation date, not by version sort: two images can share 1.7.0 and differ only in the
# commit suffix, and it is recency that says which is the rollback candidate. Docker refuses to
# remove an image a container still references, so this cannot delete the running stack's images —
# it just reports the refusal.
say "Retention (keeping the newest ${KEEP_IMAGE_VERSIONS} of each image)"
for image in "${IMAGES[@]}"; do
    old_tags="$(ssh "$REMOTE_HOST" "docker images ${image} --format \"{{.CreatedAt}}|{{.Tag}}\"" 2>/dev/null \
        | tr -d '\r' | sort -r | cut -d'|' -f2 | grep -vxF "${VERSION}" | tail -n +"${KEEP_IMAGE_VERSIONS}" || true)"
    [[ -z "$old_tags" ]] && continue
    # `ssh -n` throughout the loop body: without it ssh reads the here-string as its own stdin
    # and the loop runs exactly once, silently leaving every older tag in place.
    while read -r tag; do
        [[ -z "$tag" || "$tag" == "<none>" ]] && continue
        printf '    removing %s:%s\n' "$image" "$tag"
        ssh -n "$REMOTE_HOST" "docker rmi ${image}:${tag} 2>nul" >/dev/null 2>&1 \
            || warn "${image}:${tag} was not removed (in use, or already gone)"
    done <<< "$old_tags"
done

# ---------------------------------------------------------------------------------------------
say "Done"
cat <<EOF

  Images ttv-{api,auth,www,dbdeploy}:${VERSION} are loaded on ${REMOTE_HOST}.
  Nothing was started, and the running stack — if any — is untouched.

Next, on ${REMOTE_HOST}, in ${REMOTE_DEPLOY_DIR}:

  First deployment: stop here and follow deploy/README.md. The database has to be restored and
  migrated before the application containers start.

  Updating a running stack:

  1. In ${ENV_FILE}, set

         TTV_VERSION=${VERSION}

  2. If this release adds a database migration, back up and run the migrate step in
     deploy/README.md. Do NOT run dbdeploy against production: it deletes catalogue rows that are
     not in its source arrays.

  3. docker compose ${COMPOSE_ARGS} up -d

  To roll back, set TTV_VERSION to the previous tag and run \`up -d\` again.

EOF
exit 0
