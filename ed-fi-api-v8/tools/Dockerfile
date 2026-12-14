# syntax=docker/dockerfile:1

# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# Ed-Fi pilot kit "tools" image: the base for the one-shot init containers.
#
# Contents:
#   /opt/tools/api-schema-tools                         EdFi.Api.SchemaTools (.NET tool shim, on PATH)
#   /opt/bulkloadclient/EdFi.BulkLoadClient.Console.dll EdFi.Suite3.BulkLoadClient.Console
#   /usr/local/bin/bulkloadclient                       wrapper: dotnet .../EdFi.BulkLoadClient.Console.dll "$@"
#   curl, jq, psql (postgresql-client), openssl, unzip, ca-certificates
#   /usr/local/bin/sqlcmd                               go-sqlcmd, only when DATABASE_ENGINE=mssql
#
# DATABASE_ENGINE (postgresql or mssql) selects the variant: a PostgreSQL build downloads nothing
# for SQL Server.
#
# Every default below is a pin. See README.md in this directory for provenance and how to bump.

ARG DOTNET_SDK_IMAGE=mcr.microsoft.com/dotnet/sdk:10.0.401-noble@sha256:35d40304542c8689331f8cab17c65926cdf48fe711e289321d71924b230a7d29
ARG DOTNET_RUNTIME_IMAGE=mcr.microsoft.com/dotnet/runtime:10.0.12-noble@sha256:ff17a18b639a0327e52c7c296fa2e1abe6e03eb61d8121a8ef67cc6aa430a27e

# ---------------------------------------------------------------------------------------------
# Stage 1: download the pinned packages, verify their SHA-256, and install them.
# ---------------------------------------------------------------------------------------------
FROM ${DOTNET_SDK_IMAGE} AS build

# NuGet v3 "flat container" (PackageBaseAddress) of the Ed-Fi Azure Artifacts feed. Resolved from
# https://pkgs.dev.azure.com/ed-fi-alliance/Ed-Fi-Alliance-OSS/_packaging/EdFi/nuget/v3/index.json
ARG EDFI_NUGET_FLAT_BASE=https://pkgs.dev.azure.com/ed-fi-alliance/Ed-Fi-Alliance-OSS/_packaging/EdFi/nuget/v3/flat2
ARG SCHEMATOOLS_VERSION=8.1.0
ARG SCHEMATOOLS_SHA256=ad5a45b13f6fe97e01f378b0363c4ec2a62255f06048dfb8c802cfd1f1bc3e0c
ARG BULKLOADCLIENT_VERSION=7.3.20162
ARG BULKLOADCLIENT_SHA256=8149171a717297314a1b3429f59ca67259df9d458f8537fa6fa8d9170cf6390c
ARG DATABASE_ENGINE=postgresql
# go-sqlcmd (MIT): no defaults, so a SQL Server build with no pins fails instead of guessing.
ARG SQLCMD_VERSION=
ARG SQLCMD_SHA256=
ARG SQLCMD_RELEASES=https://github.com/microsoft/go-sqlcmd/releases

ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

WORKDIR /pkgs

# Download each .nupkg once and check it against the pinned hash before anything uses it. The
# tool installs below then read only from this local folder, so nothing unverified is installed
# and the feed is contacted exactly once per build.
RUN fetch() { \
        local id="${1,,}" version="${2,,}" sha="$3"; \
        local file="${id}.${version}.nupkg"; \
        if [ -z "$sha" ]; then echo "ERROR: no SHA-256 pin supplied for ${id} ${version}" >&2; exit 1; fi; \
        curl -fsSL --retry 3 --retry-connrefused -o "$file" "${EDFI_NUGET_FLAT_BASE}/${id}/${version}/${file}"; \
        echo "${sha}  ${file}" | sha256sum --check --strict -; \
    }; \
    fetch edfi.api.schematools "$SCHEMATOOLS_VERSION" "$SCHEMATOOLS_SHA256"; \
    fetch edfi.suite3.bulkloadclient.console "$BULKLOADCLIENT_VERSION" "$BULKLOADCLIENT_SHA256"

# SchemaTools: a relocatable --tool-path install (the shim resolves .store relatively), copied
# verbatim into the final stage at the same path. The duplicate .nupkg files NuGet leaves in
# .store (~100 MB) are not needed at run time.
#
# BulkLoadClient: installed the same way only to let NuGet do the extraction, then flattened to
# /opt/bulkloadclient so it can be invoked as `dotnet EdFi.BulkLoadClient.Console.dll`, which is
# how the Ed-Fi API v8 seed loader runs it. Its log4net.config names a relative logfile.txt, which log4net
# resolves against the app directory, not the working directory; the non-root user can't write
# there, so the rolling log is repointed at /work.
RUN dotnet tool install edfi.api.schematools \
        --tool-path /opt/tools --version "$SCHEMATOOLS_VERSION" --source /pkgs \
    && find /opt/tools/.store -name '*.nupkg' -delete \
    && dotnet tool install edfi.suite3.bulkloadclient.console \
        --tool-path /tmp/blc --version "$BULKLOADCLIENT_VERSION" --source /pkgs \
    && v="${BULKLOADCLIENT_VERSION,,}" \
    && shopt -s nullglob \
    && dirs=(/tmp/blc/.store/edfi.suite3.bulkloadclient.console/"$v"/edfi.suite3.bulkloadclient.console/"$v"/tools/net*/any) \
    && if [ "${#dirs[@]}" -ne 1 ]; then echo "ERROR: expected one tools/net*/any dir, found ${#dirs[@]}" >&2; exit 1; fi \
    && mkdir -p /opt/bulkloadclient \
    && cp -a "${dirs[0]}/." /opt/bulkloadclient/ \
    && test -f /opt/bulkloadclient/EdFi.BulkLoadClient.Console.dll \
    && sed -i 's|<file value="logfile.txt" />|<file value="/work/logfile.txt" />|' /opt/bulkloadclient/log4net.config \
    && grep -q '<file value="/work/logfile.txt" />' /opt/bulkloadclient/log4net.config

# go-sqlcmd, for SQL Server builds only: the release archive is checked against its pinned SHA-256
# like the packages above, then only the static sqlcmd binary and its third-party notices are kept.
# They're staged under /opt/sqlcmd-root in their final layout, which the final stage copies onto /;
# on a PostgreSQL build that tree is empty, so the copy adds nothing.
# hadolint ignore=DL3008
RUN mkdir -p /opt/sqlcmd-root; \
    case "$DATABASE_ENGINE" in \
        postgresql) echo "DATABASE_ENGINE=postgresql: skipping sqlcmd" ;; \
        mssql) \
            if [ -z "$SQLCMD_VERSION" ] || [ -z "$SQLCMD_SHA256" ]; then \
                echo "ERROR: a SQL Server tools build needs SQLCMD_VERSION and SQLCMD_SHA256;" \
                    "copy both from .env.example into .env" >&2; \
                exit 1; \
            fi; \
            apt-get update; \
            apt-get install -y --no-install-recommends bzip2; \
            rm -rf /var/lib/apt/lists/*; \
            curl -fsSL --retry 3 --retry-connrefused -o sqlcmd.tar.bz2 \
                "${SQLCMD_RELEASES}/download/v${SQLCMD_VERSION}/sqlcmd-linux-amd64.tar.bz2"; \
            echo "${SQLCMD_SHA256}  sqlcmd.tar.bz2" | sha256sum --check --strict -; \
            mkdir -p /tmp/sqlcmd /opt/sqlcmd-root/usr/local/bin /opt/sqlcmd-root/usr/share/doc/go-sqlcmd; \
            tar -xjf sqlcmd.tar.bz2 -C /tmp/sqlcmd sqlcmd NOTICE.md; \
            install -m 0755 /tmp/sqlcmd/sqlcmd /opt/sqlcmd-root/usr/local/bin/sqlcmd; \
            install -m 0644 /tmp/sqlcmd/NOTICE.md /opt/sqlcmd-root/usr/share/doc/go-sqlcmd/NOTICE.md; \
            rm -rf sqlcmd.tar.bz2 /tmp/sqlcmd ;; \
        *) echo "ERROR: DATABASE_ENGINE must be postgresql or mssql (got '${DATABASE_ENGINE}')" >&2; \
            exit 1 ;; \
    esac

# ---------------------------------------------------------------------------------------------
# Stage 2: runtime image. Both tools target net10.0 and need only Microsoft.NETCore.App (see their
# *.runtimeconfig.json), so the smaller dotnet/runtime image is sufficient; no SDK or ASP.NET.
# ---------------------------------------------------------------------------------------------
FROM ${DOTNET_RUNTIME_IMAGE} AS final

ARG DOTNET_RUNTIME_IMAGE
ARG SCHEMATOOLS_VERSION=8.1.0
ARG BULKLOADCLIENT_VERSION=7.3.20162
ARG DATABASE_ENGINE=postgresql

LABEL org.opencontainers.image.title="Ed-Fi pilot kit tools" \
      org.opencontainers.image.description="One-shot init tooling for the Ed-Fi API v8 pilot kit: EdFi.Api.SchemaTools, BulkLoadClient, curl, jq, psql, openssl." \
      org.opencontainers.image.vendor="Ed-Fi Alliance, LLC" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.source="https://github.com/Ed-Fi-Exchange-OSS/Ed-Fi-API-v8-pilot-testing-kit" \
      org.opencontainers.image.base.name="${DOTNET_RUNTIME_IMAGE}" \
      org.ed-fi.kit.schematools.version="${SCHEMATOOLS_VERSION}" \
      org.ed-fi.kit.bulkloadclient.version="${BULKLOADCLIENT_VERSION}" \
      org.ed-fi.kit.database-engine="${DATABASE_ENGINE}"

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

# Package versions float within the digest-pinned Ubuntu 24.04 base so that security updates apply;
# pinning exact apt versions breaks as soon as the archive moves on. postgresql-client on noble is
# PostgreSQL 16, matching the kit's database server major version.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        jq \
        openssl \
        postgresql-client \
        unzip \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /opt/tools /opt/tools
COPY --from=build /opt/bulkloadclient /opt/bulkloadclient
COPY --chmod=0755 bulkloadclient.sh /usr/local/bin/bulkloadclient
COPY --from=build /opt/sqlcmd-root/ /

ENV PATH="/opt/tools:${PATH}" \
    DOTNET_ROOT=/usr/share/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    BULKLOADCLIENT_DLL=/opt/bulkloadclient/EdFi.BulkLoadClient.Console.dll

# Non-root: "app" (UID/GID 1654) is created by the .NET runtime-deps base image. BulkLoadClient
# writes /work/logfile.txt, so /work must be writable. Docker initializes an empty named volume from
# the image's mount point, so owning /app/ApiSchema and /cache here makes fresh api-schema and
# data-standard-cache volumes writable.
RUN install -d -o 1654 -g 1654 /work /app/ApiSchema /cache

# Build-time smoke check: proves both tools start on this runtime image (not just on the SDK), and
# that sqlcmd is present exactly when the variant is SQL Server. It runs as root, so remove the log
# file it creates; otherwise the non-root user couldn't overwrite it.
RUN api-schema-tools --version \
    && bulkloadclient --version \
    && psql --version \
    && jq --version \
    && unzip -v > /dev/null \
    && if [ "$DATABASE_ENGINE" = mssql ]; then sqlcmd --version; \
       elif command -v sqlcmd; then echo "ERROR: sqlcmd in a PostgreSQL build" >&2; exit 1; fi \
    && rm -f /work/logfile.txt

WORKDIR /work
USER 1654:1654

CMD ["sh"]
