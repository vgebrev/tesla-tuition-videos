# syntax=docker/dockerfile:1
#
# Build context is the repository root:
#   docker build -f TTV.Web/Auth/Dockerfile -t ttv-auth:1.7.0 .
#
# The same image serves both roles. Normal startup runs the host; `/seed` applies the
# Identity and Duende migrations and then exits, which is why ENTRYPOINT/CMD are split —
# `docker compose run --rm auth /seed` appends the argument rather than replacing the
# command. Seeding is create-if-absent throughout, but it is still a deliberate act.

# ---------------------------------------------------------------- build ----
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
ARG BUILD_CONFIGURATION=Release
WORKDIR /src

COPY global.json ./
COPY TTV.Domain/TTV.Domain.csproj TTV.Domain/
COPY TTV.Application/TTV.Application.csproj TTV.Application/
COPY TTV.Infrastructure/TTV.Infrastructure.csproj TTV.Infrastructure/
COPY TTV.Web/Hosting/TTV.Web.Hosting.csproj TTV.Web/Hosting/
COPY TTV.Web/Auth/TTV.Web.Auth.csproj TTV.Web/Auth/
RUN dotnet restore TTV.Web/Auth/TTV.Web.Auth.csproj

COPY AssemblyVersionInfo.cs ./
COPY TTV.Domain/ TTV.Domain/
COPY TTV.Application/ TTV.Application/
COPY TTV.Infrastructure/ TTV.Infrastructure/
COPY TTV.Web/Hosting/ TTV.Web/Hosting/
COPY TTV.Web/Auth/ TTV.Web/Auth/
RUN dotnet publish TTV.Web/Auth/TTV.Web.Auth.csproj \
    -c $BUILD_CONFIGURATION \
    -o /app/publish \
    --no-restore

# See the note in TTV.Web/Api/Dockerfile: the chiseled runtime has no shell, so every
# directory the app needs to write to has to be created here and copied across.
RUN mkdir -p /staged/logs /staged/keys

# -------------------------------------------------------------- runtime ----
FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled-extra AS final

ENV ASPNETCORE_HTTP_PORTS=8080 \
    TZ=Africa/Johannesburg \
    Serilog__WriteTo__file__Args__path=/logs/auth/log.txt

WORKDIR /app

# /keys matters more here than it does for the API. Duende protects its RS256 signing key
# and every persisted grant with the Data Protection key ring, so a ring that does not
# survive container replacement rotates the signing key and invalidates every grant —
# i.e. logs everyone out on each deploy. DataProtection__KeyRingPath is deliberately NOT
# set here: pointing it at a directory on Linux without a certificate throws at startup
# by design, so the path and its certificate are supplied together as environment
# configuration rather than half-committed in the image.
COPY --from=build --chown=$APP_UID:$APP_UID /staged/logs /logs/auth
COPY --from=build --chown=$APP_UID:$APP_UID /staged/keys /keys
COPY --from=build /app/publish ./

USER $APP_UID
EXPOSE 8080
ENTRYPOINT ["dotnet", "TTV.Web.Auth.dll"]
