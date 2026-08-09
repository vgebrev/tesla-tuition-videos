# syntax=docker/dockerfile:1
#
# Build context is the repository root, for consistency with the other three images and so the
# single root .dockerignore applies:
#   docker build -f TTV.Web/Svelte/Dockerfile -t ttv-www:1.7.0 . \
#     --build-arg PUBLIC_OIDC_AUTHORITY=https://auth.example.co.za \
#     --build-arg PUBLIC_API_BASEURL=https://api.example.co.za \
#     ...

# ---------------------------------------------------------------- build ----
FROM node:24-alpine AS build
WORKDIR /src

# .npmrc sets engine-strict=true, so it has to be in place before npm ci or transitive engine
# constraints stop being enforced. Lockfile-only copy first, so the install layer is cached
# until a dependency actually changes.
COPY TTV.Web/Svelte/package.json TTV.Web/Svelte/package-lock.json TTV.Web/Svelte/.npmrc ./
RUN npm ci

COPY TTV.Web/Svelte/ ./

# Vite inlines PUBLIC_* at build time. With adapter-static there is no server left to read them
# at run time, so they are baked into the bundle and each environment needs its own image — that
# is inherent to shipping a static SPA, not a shortcut taken here. Everything below is a public
# value (endpoint URLs, the bank details already shown at checkout, banner text). Nothing secret
# belongs in this list, because anyone who can load the site can read it.
#
# These are *defaults*, not the last word: static/runtime-config.js is bind-mounted over the copy
# in the image and overrides any of them at run time, which is how a deployed site changes its
# announcement or its Payfast host without a rebuild. Baking them anyway means an image with no
# mount still serves something sensible.
ARG PUBLIC_OIDC_AUTHORITY
ARG PUBLIC_API_BASEURL
ARG PUBLIC_PAYFAST_ENGINE_URL
ARG PUBLIC_ISTESTENVIRONMENT=false
ARG PUBLIC_ANNOUNCEMENT_ACTIVE=false
ARG PUBLIC_ANNOUNCEMENT_ID
ARG PUBLIC_ANNOUNCEMENT_TITLE
ARG PUBLIC_ANNOUNCEMENT_MESSAGE
ARG PUBLIC_ANNOUNCEMENT_ENDDATE
ARG PUBLIC_BANKACCOUNT_BANKNAME
ARG PUBLIC_BANKACCOUNT_ACCOUNTNUMBER
ARG PUBLIC_BANKACCOUNT_BRANCHCODE

ENV PUBLIC_OIDC_AUTHORITY=$PUBLIC_OIDC_AUTHORITY \
    PUBLIC_API_BASEURL=$PUBLIC_API_BASEURL \
    PUBLIC_PAYFAST_ENGINE_URL=$PUBLIC_PAYFAST_ENGINE_URL \
    PUBLIC_ISTESTENVIRONMENT=$PUBLIC_ISTESTENVIRONMENT \
    PUBLIC_ANNOUNCEMENT_ACTIVE=$PUBLIC_ANNOUNCEMENT_ACTIVE \
    PUBLIC_ANNOUNCEMENT_ID=$PUBLIC_ANNOUNCEMENT_ID \
    PUBLIC_ANNOUNCEMENT_TITLE=$PUBLIC_ANNOUNCEMENT_TITLE \
    PUBLIC_ANNOUNCEMENT_MESSAGE=$PUBLIC_ANNOUNCEMENT_MESSAGE \
    PUBLIC_ANNOUNCEMENT_ENDDATE=$PUBLIC_ANNOUNCEMENT_ENDDATE \
    PUBLIC_BANKACCOUNT_BANKNAME=$PUBLIC_BANKACCOUNT_BANKNAME \
    PUBLIC_BANKACCOUNT_ACCOUNTNUMBER=$PUBLIC_BANKACCOUNT_ACCOUNTNUMBER \
    PUBLIC_BANKACCOUNT_BRANCHCODE=$PUBLIC_BANKACCOUNT_BRANCHCODE

# An unset build arg is an empty string, not an error, and an SPA built with an empty API base
# URL fails only in the browser, long after the build looked fine. Fail here instead.
RUN test -n "$PUBLIC_OIDC_AUTHORITY" || { echo "build-arg PUBLIC_OIDC_AUTHORITY is required" >&2; exit 1; } && \
    test -n "$PUBLIC_API_BASEURL"    || { echo "build-arg PUBLIC_API_BASEURL is required"    >&2; exit 1; }

RUN npm run build:prod

# -------------------------------------------------------------- runtime ----
# nginx-unprivileged rather than plain nginx:alpine: it already runs as UID 101 on port 8080
# with its pid and temp paths under /tmp, so it works under `read_only: true` and
# `cap_drop: [ALL]` as shipped. Plain nginx starts as root to bind :80 and drops privileges
# afterwards, which needs CAP_NET_BIND_SERVICE and a writable /var/run.
FROM nginxinc/nginx-unprivileged:1.29-alpine AS final

COPY TTV.Web/Svelte/docker/nginx-site.conf       /etc/nginx/conf.d/default.conf
COPY TTV.Web/Svelte/docker/security-headers.conf /etc/nginx/ttv-security-headers.conf
COPY --from=build /src/build /usr/share/nginx/html

USER 101
EXPOSE 8080
