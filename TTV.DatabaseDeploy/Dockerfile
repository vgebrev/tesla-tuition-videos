# syntax=docker/dockerfile:1
#
# Build context is the repository root:
#   docker build -f TTV.DatabaseDeploy/Dockerfile -t ttv-dbdeploy:1.7.0 .
#
# A run-to-completion job, not a service. It applies the application schema and then
# populates the lesson catalogue.
#
# NEVER run this as part of `docker compose up`. SampleData.PopulateAsync is
# unconditional and destructive: it deletes rows that are not present in its source
# arrays, and it is not gated on environment. Run it deliberately —
#   docker compose -f docker-compose.prod.yml run --rm dbdeploy
# — and only when you intend the catalogue to be reset to what is in the code.

# ---------------------------------------------------------------- build ----
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
ARG BUILD_CONFIGURATION=Release
WORKDIR /src

COPY global.json ./
COPY TTV.Domain/TTV.Domain.csproj TTV.Domain/
COPY TTV.Application/TTV.Application.csproj TTV.Application/
COPY TTV.Infrastructure/TTV.Infrastructure.csproj TTV.Infrastructure/
COPY TTV.DatabaseDeploy/TTV.DatabaseDeploy.csproj TTV.DatabaseDeploy/
RUN dotnet restore TTV.DatabaseDeploy/TTV.DatabaseDeploy.csproj

COPY AssemblyVersionInfo.cs ./
COPY TTV.Domain/ TTV.Domain/
COPY TTV.Application/ TTV.Application/
COPY TTV.Infrastructure/ TTV.Infrastructure/
COPY TTV.DatabaseDeploy/ TTV.DatabaseDeploy/
RUN dotnet publish TTV.DatabaseDeploy/TTV.DatabaseDeploy.csproj \
    -c $BUILD_CONFIGURATION \
    -o /app/publish \
    --no-restore

# -------------------------------------------------------------- runtime ----
# `runtime`, not `aspnet`: this is a console application and has no HTTP surface, so the
# ASP.NET shared framework would be dead weight. `-extra` still applies — it needs ICU
# and tzdata for the same reasons the web images do.
FROM mcr.microsoft.com/dotnet/runtime:10.0-noble-chiseled-extra AS final

ENV TZ=Africa/Johannesburg

WORKDIR /app
COPY --from=build /app/publish ./

USER $APP_UID
ENTRYPOINT ["dotnet", "TTV.DatabaseDeploy.dll"]
