# syntax=docker/dockerfile:1

# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# The kit's SQL Server database image (DATABASE_ENGINE=mssql), built on each participant's machine
# by compose.db-mssql.yml on top of MSSQL_BASE_IMAGE from .env.
#
# LICENSING: never publish this image. The SQL Server license forbids publishing an image with SQL
# Server as its base layer (Stephen Fuqua, DMS-1740, 2026-12-01). The kit ships only this Dockerfile.
# Don't push the built image (edfi-pilot-sqlserver:local) to any registry, don't add a registry or CI
# layer cache for it, and don't offer a prebuilt copy. CI builds it on the runner and discards it.

# No default: an empty MSSQL_BASE_IMAGE fails the build here.
ARG MSSQL_BASE_IMAGE
FROM ${MSSQL_BASE_IMAGE}

LABEL org.opencontainers.image.title="edfi-pilot-sqlserver" \
      org.opencontainers.image.description="Ed-Fi API v8 pilot kit SQL Server: built locally, never published."

COPY --chmod=0755 entrypoint.sh /usr/local/bin/kit-sqlserver-entrypoint.sh

# Replaces the base image's launch_sqlservr.sh, which runs sqlservr as a background child of a shell
# that never forwards SIGTERM, so `docker stop` kills SQL Server instead of shutting it down. The kit's
# entrypoint runs the same permissions check, then execs sqlservr as PID 1. Setting ENTRYPOINT clears
# the base image's CMD.
ENTRYPOINT ["/usr/local/bin/kit-sqlserver-entrypoint.sh"]
