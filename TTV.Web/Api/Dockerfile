# syntax=docker/dockerfile:1
#
# Build context is the repository root, not this directory:
#   docker build -f TTV.Web/Api/Dockerfile -t ttv-api:1.7.0 .
# The project references five siblings plus AssemblyVersionInfo.cs at the root, so a
# context scoped to TTV.Web/Api cannot see what it needs to compile.

# ---------------------------------------------------------------- build ----
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
ARG BUILD_CONFIGURATION=Release
WORKDIR /src

# Restore against the project files alone. NuGet restore is by far the slowest step and
# it depends only on the csproj graph, so copying sources in first would invalidate its
# layer on every edit. global.json comes along because it sets the SDK floor.
COPY global.json ./
COPY TTV.Domain/TTV.Domain.csproj TTV.Domain/
COPY TTV.Application/TTV.Application.csproj TTV.Application/
COPY TTV.Infrastructure/TTV.Infrastructure.csproj TTV.Infrastructure/
COPY TTV.Web/Shared/TTV.Web.Shared.csproj TTV.Web/Shared/
COPY TTV.Web/Hosting/TTV.Web.Hosting.csproj TTV.Web/Hosting/
COPY TTV.Web/Api/TTV.Web.Api.csproj TTV.Web/Api/
RUN dotnet restore TTV.Web/Api/TTV.Web.Api.csproj

COPY AssemblyVersionInfo.cs ./
COPY TTV.Domain/ TTV.Domain/
COPY TTV.Application/ TTV.Application/
COPY TTV.Infrastructure/ TTV.Infrastructure/
COPY TTV.Web/Shared/ TTV.Web/Shared/
COPY TTV.Web/Hosting/ TTV.Web/Hosting/
COPY TTV.Web/Api/ TTV.Web/Api/
RUN dotnet publish TTV.Web/Api/TTV.Web.Api.csproj \
    -c $BUILD_CONFIGURATION \
    -o /app/publish \
    --no-restore

# Stage the writable directories here, because the chiseled runtime below has no shell
# and `RUN mkdir` is therefore impossible in it. Docker seeds a fresh named volume's
# ownership from the mount point in the image, so creating these with the right owner
# is what makes the volumes come up writable for a non-root process.
RUN mkdir -p /staged/logs /staged/keys

# -------------------------------------------------------------- runtime ----
# Chiseled: no shell, no package manager, no root, default non-root user. A process that
# gets code execution here has no sh, curl, wget or apt to stage a payload with. The
# `-extra` variant over plain chiseled buys ICU (so culture-sensitive formatting in the
# email templates behaves) and tzdata, without which TZ below would be inert.
FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled-extra AS final

# The domain records timestamps with DateTime.Now, so every PlacedOn and IssuedAt is in
# the process's local zone. Without TZ a container is UTC — two hours off, silently.
ENV ASPNETCORE_HTTP_PORTS=8080 \
    TZ=Africa/Johannesburg \
    Serilog__WriteTo__file__Args__path=/logs/api/log.txt

WORKDIR /app

# --chown is the only way to set ownership here; there is no chmod to run afterwards.
COPY --from=build --chown=$APP_UID:$APP_UID /staged/logs /logs/api
COPY --from=build --chown=$APP_UID:$APP_UID /staged/keys /keys
COPY --from=build /app/publish ./

USER $APP_UID
EXPOSE 8080
ENTRYPOINT ["dotnet", "TTV.Web.Api.dll"]
