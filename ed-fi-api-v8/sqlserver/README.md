# SQL Server database image

`ed-fi-api-v8/sqlserver/Dockerfile` builds `edfi-pilot-sqlserver:local`, the kit's database image
when `DATABASE_ENGINE=mssql`. To use it, follow
[Use SQL Server instead of PostgreSQL](../README.md#use-sql-server-instead-of-postgresql) in the main
README; this page covers the image itself.

## Built on your machine, never published

SQL Server's license doesn't allow publishing a Docker image that has SQL Server as its base layer.
So the kit ships only this Dockerfile and its entrypoint, and each participant builds the image
locally from Microsoft's own SQL Server image:

- **Never push `edfi-pilot-sqlserver:local` to any registry**, public or private, and don't share it
  any other way (for example `docker save`). Build it where you run it.
- The image has a local, unqualified name and `pull_policy: build` in `compose.db-mssql.yml`, so
  Compose always builds it and never tries to pull it.
- The kit's CI builds it on the GitHub-hosted runner, without a registry login, a push, or a layer
  cache export, and the runner discards it.

The image runs SQL Server Developer edition (`MSSQL_PID: Developer`), which is free and licensed for
development and test only. `start` asks you to accept the
[license terms](https://aka.ms/useterms) on every SQL Server start. That page lists many products;
open the entry "SQL Server 2025 Developer, Express, Evaluation".

## What the image adds

The base image is `MSSQL_BASE_IMAGE` from `.env`: a SQL Server 2025 image from `mcr.microsoft.com`,
pinned by tag and digest. The kit adds one file, [`entrypoint.sh`](entrypoint.sh), which replaces
the base image's entrypoint and, on every start:

1. checks `MSSQL_DB_NAME` (1-123 letters, digits, and underscores, and not a name SQL Server reserves,
   such as `master`) and that `MSSQL_SA_PASSWORD` is set;
2. starts a background job that waits for SQL Server, creates the database `MSSQL_DB_NAME` if it is
   missing, and turns on `READ_COMMITTED_SNAPSHOT` and `ALLOW_SNAPSHOT_ISOLATION` where they are
   off. It retries for up to 300 seconds and logs each step with a `[kit-sqlserver]` prefix;
3. runs SQL Server itself, so `docker stop` shuts it down cleanly.

This is SQL Server's counterpart of PostgreSQL's `POSTGRES_DB`: Ed-Fi API v8 and CS share that one
database, and the Ed-Fi API's SQL Server schema expects read committed snapshot isolation to be on.
Without this step, CS would create the database itself, with it off. The `db`
healthcheck in `compose.db-mssql.yml` passes only once the database is online with both settings
on, so CS and the init steps never see a half-prepared database.

## Building and rebuilding

`start` builds the image the first time you start the kit on SQL Server (`docker compose up --build`).
To build it ahead of time, or to rebuild it, run this from `ed-fi-api-v8/` with
`DATABASE_ENGINE=mssql` in `.env` (with PostgreSQL selected, `db` is the PostgreSQL service and has
nothing to build):

```shell
docker compose build db
```

The build downloads the base image (about 2.2 GB) from `mcr.microsoft.com` the first time. A rebuild
keeps the database: the data lives in the `mssql-data` volume, not in the image. After a rebuild,
`./start.sh` (or `.\start.ps1`) recreates the `db` container from the new image.

To remove the image, for example after you finish the pilot:

```shell
docker image rm edfi-pilot-sqlserver:local
```

## Bumping `MSSQL_BASE_IMAGE`

The pin is a SQL Server 2025 cumulative update (CU) tag plus its digest, for example
`mcr.microsoft.com/mssql/server:2025-CU11-GDR1-ubuntu-24.04@sha256:<digest>`.

1. Find the newest 2025 CU, and its newest security update (`GDR`) if it has one, on Ubuntu 24.04.
   Microsoft lists the updates in [Latest updates for SQL Server][sql-updates], and the registry
   lists every tag:

   ```shell
   curl -fsSL https://mcr.microsoft.com/v2/mssql/server/tags/list |
     jq -r '.tags[]' | grep '^2025-CU.*-ubuntu-24.04$' | sort -V
   ```

2. Resolve that tag's digest (the `Digest:` line):

   ```shell
   docker buildx imagetools inspect mcr.microsoft.com/mssql/server:<tag>
   ```

3. Set `MSSQL_BASE_IMAGE=mcr.microsoft.com/mssql/server:<tag>@sha256:<digest>` in `.env.example`.
   The tag and digest must change together. (To try another image only on your own machine, set it in
   your `.env` instead, and skip the next step.)
4. Make your own checkout use the new pin. An existing `.env` keeps the old one, and `reset` keeps
   `.env`. So run `./reset.sh --force`, then delete `.env`, after noting any settings you changed (for
   example ports). The next `start` creates a new one from `.env.example`.
5. Test both templates, each on clean volumes, before publishing the new pin to participants. A database
   keeps the template it was first loaded with, so the reset before each start matters. `start` builds
   the image:

   ```shell
   ./reset.sh --force
   ./start.sh --database-engine mssql --template minimal --accept-sql-server-eula
   docker compose config | grep MSSQL_BASE_IMAGE:
   ./smoke-test.sh
   ```

   Then repeat all four with `--template populated`. Each time, check that `start` printed the template
   you asked for (`Template in use:`), and that the third command shows the new tag and digest. Keep its
   `grep`: the full output contains secrets.
6. If the SQL Server version changes (2025 to a later one), also change the license entry that `start`
   names, in `scripts/lib.sh`, `scripts/lib.ps1`, `.env.example`, the kit's `README.md`, and this file.

[sql-updates]: https://learn.microsoft.com/troubleshoot/sql/releases/download-and-install-latest-updates
