# Ed-Fi API v8 Pilot Testing Kit

A self-contained [Docker Compose](https://docs.docker.com/compose/) environment for testing a
client integration -- a system that reads from or writes to an Ed-Fi API -- against
[Ed-Fi API v8](https://docs.ed-fi.org/reference/ed-fi-api/8/). It brings up the Ed-Fi API, the
Ed-Fi API Configuration Service (CS; manages API credentials), a database (PostgreSQL by default, or
Microsoft SQL Server if you choose it), an HTTPS ingress, Swagger UI, and, on PostgreSQL, PGAdmin,
pre-loaded with one of two starting data sets and a baseline set of education organizations, so you
can get a credentialed, authenticated API call working without first learning Ed-Fi API Platform
operations.

This document assumes no prior Ed-Fi platform operations experience. Ed-Fi-specific terms are
defined the first time they're used; the full set of definitions is in the
[PRD glossary](../docs/client-integration-pilot-PRD.md#8-glossary).

## Contents

- [Ed-Fi API v8 Pilot Testing Kit](#ed-fi-api-v8-pilot-testing-kit)
  - [Contents](#contents)
  - [Prerequisites](#prerequisites)
  - [Which instructions apply to you](#which-instructions-apply-to-you)
  - [Setup](#setup)
    - [1. Clone and change into the kit directory](#1-clone-and-change-into-the-kit-directory)
    - [2. (Optional) Review configuration before the first start](#2-optional-review-configuration-before-the-first-start)
    - [3. Start the kit](#3-start-the-kit)
      - [Use SQL Server instead of PostgreSQL](#use-sql-server-instead-of-postgresql)
    - [4. Create an integration credential](#4-create-an-integration-credential)
    - [5. Run the smoke test](#5-run-the-smoke-test)
    - [6. Make your first authenticated request](#6-make-your-first-authenticated-request)
  - [URLs, routes, and default credentials](#urls-routes-and-default-credentials)
  - [Trusting the certificate from your own client code](#trusting-the-certificate-from-your-own-client-code)
  - [The bootstrap (admin) credential](#the-bootstrap-admin-credential)
  - [The Data Warehouse claim set](#the-data-warehouse-claim-set)
  - [Applying a claim set change immediately](#applying-a-claim-set-change-immediately)
  - [Things worth knowing before you dig in](#things-worth-knowing-before-you-dig-in)
  - [The populated template](#the-populated-template)
  - [Logs](#logs)
  - [Tuning PostgreSQL for load tests](#tuning-postgresql-for-load-tests)
  - [Privacy](#privacy)
  - [Stopping, resetting, and switching templates](#stopping-resetting-and-switching-templates)
  - [Troubleshooting](#troubleshooting)
  - [Known limitations](#known-limitations)
  - [Feedback](#feedback)

> [!TIP]
> Some names in this source code still use "DMS", the internal acronym for "Data Management Service". This
> acronym may be replaced in future updates to this repository, as we
> want to emphasize the proper application name going forward: Ed-Fi API.

## Prerequisites

- **Docker and Compose.** Docker Desktop (Windows or macOS) or Docker Engine (Linux), with
  Compose 2.22 or later (check with `docker compose version`). This kit was verified with Docker
  Engine 29.7.2 (via Docker Desktop on Windows) on an amd64 host. Docker Engine 28.3.2 with
  Compose 2.38.2 also worked in an independent walkthrough.
- **Bash or PowerShell 7.** Every script comes as a `.sh` and a `.ps1`. The `.ps1` scripts need
  PowerShell 7 or later; run them from `pwsh`, not `powershell`. Windows PowerShell 5.1 isn't
  supported. Check your version with `$PSVersionTable`.
  - **Windows without PowerShell 7:** use the `.sh` scripts from **Git Bash** (installed with
    [Git for Windows](https://git-scm.com/download/win), so it is present wherever you cloned the
    kit with Git). Open "Git Bash", `cd` to the kit directory, and follow the Bash commands
    throughout this document. Docker Desktop must be running. The kit's scripts use the `openssl`
    that ships with Git Bash, and you do not need to set `TMPDIR` or any other environment
    variable. (The optional `curl`/`jq` examples later in this document need those tools on your
    `PATH`; `curl` ships with Git Bash, `jq` does not.)
- **An amd64 machine, ideally.** The kit hasn't been tested on macOS or on arm64 (for example,
  Apple Silicon Macs). It may work there, but nobody has checked. **The SQL Server option needs an
  amd64 host**: Microsoft publishes the SQL Server container image for amd64 only.
- **Internet access for the first build and start.** Docker pulls the container images, and the
  `tools` image build downloads packages from the Ed-Fi Azure Artifacts NuGet feed
  (`pkgs.dev.azure.com`) and Ubuntu's apt repositories. On first start, and again on the first
  start after a `reset`, the kit downloads the Ed-Fi Data Standard from GitHub. With
  [SQL Server](#use-sql-server-instead-of-postgresql) selected, the first build also downloads
  Microsoft's SQL Server base image from `mcr.microsoft.com` and the `go-sqlcmd` release from GitHub.
  Once the kit is built and started, it makes no outbound calls of its own. The one exception is
  your browser: Swagger UI loads its files from `unpkg.com`.
- **Free host ports**, all configurable in `.env` if they're already taken on your machine (if you
  change `HTTPS_PORT`, change `PUBLIC_ORIGIN` too; see [step 2](#2-optional-review-configuration-before-the-first-start)):
  - `80` (`HTTP_PORT`) -- redirects to HTTPS
  - `443` (`HTTPS_PORT`) -- the kit's HTTPS ingress
  - `5435` (`POSTGRES_PORT`) -- PostgreSQL, bound to `127.0.0.1` only, for host database tools
  - `1435` (`MSSQL_PORT`) -- SQL Server instead of PostgreSQL, when you select it; also
    `127.0.0.1` only
- **Disk space.** A few GB for the pulled and locally built images (NGINX, PostgreSQL, PGAdmin,
  CS, Ed-Fi API, and a `tools` image built from a .NET SDK base image on first start), plus the database
  volume itself: roughly 130 MB total for the **minimal** template, or roughly 700 MB total for the
  **populated** template (measured during kit verification; see
  [The populated template](#the-populated-template) for the full breakdown). SQL Server needs about
  2.2 GB more for its base image and the database image built from it, and its database volume is
  larger: roughly 360 MB on **minimal** and 1.5 GB on **populated**.
- **Memory for SQL Server.** If you select SQL Server, it is capped at `MSSQL_MEMORY_LIMIT_MB`
  (default `4096`; SQL Server needs at least `2048`). Docker Desktop (or the WSL 2 VM) needs
  comfortably more than that, because the other services need memory too.
- **A TLS certificate.** `./start.sh` (or `.ps1`) generates a local, self-signed one for you under
  `ssl/` automatically if it doesn't already exist. You can also run `ssl/generate-certificate.sh`
  (or `.ps1`) yourself first if you'd rather do it as a separate step.

## Which instructions apply to you

The kit supports three integration shapes. Pick the row that matches what you're building before
you start anything else:

| You are building... | Starting command | Template | Claim set | Allowed namespace prefixes |
| --- | --- | --- | --- | --- |
| A **SIS** (Student Information System) integration: writing enrollment, demographic, staff, schedule, and calendar data | `./new-credential.sh --shape sis --name <your-name>` | minimal (the default) | `SISVendorEdOrgWrite` -- a kit addition, not a standard Ed-Fi claim set; see [credentials-and-claim-sets.md](docs/credentials-and-claim-sets.md) | `uri://ed-fi.org` (plus `uri://gbisd.edu` on populated) |
| An **assessment provider** integration: writing assessment metadata and student results that reference existing students and education organizations | `./new-credential.sh --shape assessment --name <your-name>` | populated | `AssessmentVendor` | `uri://ed-fi.org` and `uri://gbisd.edu`, plus any you add with `--namespace-prefix` |
| A **downstream data warehouse or analytics** integration: reading data out through full extracts and change queries | `./new-credential.sh --shape warehouse --name <your-name>` | populated | `DataWarehouse` -- a kit addition, not a standard Ed-Fi claim set; see [below](#the-data-warehouse-claim-set) | same as above (reads aren't namespace-restricted) |

**Namespace prefixes have defaults you can extend.** Namespace-based authorization (for example on
assessment metadata) checks that the `namespace` of the data you write starts with one of your
credential's prefixes. The kit sets the defaults shown above; to write under your own namespace, add
it when you create the credential, for example `./new-credential.sh --shape assessment --name
acme-assessment --namespace-prefix uri://acme.example.org` (PowerShell: `-NamespacePrefix`). A write
under a namespace your credential's prefixes don't cover, such as `uri://vendor.example.org/Assessment`,
returns `403` with `The 'Namespace' value of the data does not start with any of the caller's
associated namespace prefixes`. Details: [Namespace
prefixes](docs/credentials-and-claim-sets.md#namespace-prefixes).

A **claim set** is the named authorization configuration that determines which resources and
actions a credential may use. `new-credential` picks the right one for you from `--shape`; you
don't need to look it up yourself.

The warehouse/analytics case needs data to already exist before there's anything to extract, so it
requires the populated template. The assessment case needs existing students and education
organizations to reference, so it also needs the populated template; a SIS integration writes its
own data, so the minimal (empty) template is the better starting point and the default.

See [`docs/credentials-and-claim-sets.md`](docs/credentials-and-claim-sets.md) for the full
`new-credential` flag reference, the per-shape education organization scoping defaults, and more
detail on every claim set.

## Setup

Each step below says what to run and what to expect before moving to the next one. Bash (including
Git Bash on Windows) and PowerShell 7 commands behave identically.

> [!IMPORTANT]
> Already running a previous release (8.1.0-beta1 or earlier)? Don't try to upgrade in place. Delete
> it and start over; see [Upgrading from 8.1.0-beta1](docs/troubleshooting.md#upgrading-from-810-beta1).
> This deletes all of the kit's data.
>
> Already running an 8.1.0 kit and pulling a newer version? See
> [Updating an existing kit](docs/troubleshooting.md#updating-an-existing-kit).

### 1. Clone and change into the kit directory

```bash
git clone https://github.com/Ed-Fi-Exchange-OSS/Ed-Fi-API-v8-pilot-testing-kit
cd Ed-Fi-API-v8-pilot-testing-kit/ed-fi-api-v8
```

### 2. (Optional) Review configuration before the first start

Every setting lives in one file, `.env.example`, with comments. **You can skip this step**:
`./start.sh`/`.ps1` creates `.env` for you in the next step, with freshly generated local secrets.
Only do this yourself first if you need to change something before the first start -- for example
`HTTP_PORT`, `HTTPS_PORT`, `POSTGRES_PORT`, `DATABASE_TEMPLATE`, or `DATABASE_ENGINE`:

```bash
cp .env.example .env
```

> [!IMPORTANT]
> **Is something on your machine already using port 443 or 80?** The kit binds both by default.
> If so, set these three values in `.env` before the first start (`HTTPS_PORT` and `PUBLIC_ORIGIN`
> must change together):
>
> ```shell
> HTTPS_PORT=8443
> HTTP_PORT=8080
> PUBLIC_ORIGIN=https://localhost:8443
> ```
>
> Then the kit is at `https://localhost:8443/api` instead of `https://localhost/api`. With the
> default `443`, `PUBLIC_ORIGIN` has no port. `./start.sh`/`.ps1` checks the ports before starting
> and tells you which variables to change if one is taken. Details:
> [Port conflicts](docs/troubleshooting.md#port-conflicts).

If you copy it yourself, the secret values stay at `.env.example`'s published placeholders (for
example `POSTGRES_PASSWORD=LocalDevOnly-Postgres-1!`) until you change them, because an existing
`.env` is never modified automatically. Letting `start` create `.env` for you avoids that: it
replaces `POSTGRES_PASSWORD`, `CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET`,
`CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET`, `CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET`,
`CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY`, `CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY`,
`PGADMIN_DEFAULT_PASSWORD`, and `MSSQL_SA_PASSWORD` with values generated only for your own
environment.

### 3. Start the kit

```shell
# Bash
./start.sh

# PowerShell
.\start.ps1
```

This checks that Docker is running and Compose 2.22 or later is available, creates `.env` if it
doesn't exist (with generated secrets, as above), generates the TLS certificate if missing, creates
`.runtime/` and the log directory, and runs `docker compose up -d --build --wait`. **The first run
can take a few minutes**: pulling images, building the `tools` image, provisioning the database schema, and
loading the starting template all happen before the command returns. On the `populated` template,
budget about 3-8 minutes for a clean first start, of which roughly 2-5 minutes is the sample data
load (see
[The populated template](#the-populated-template)). While `up` is waiting, you'll see mostly
`Waiting` lines; on `populated`, `start` prints a hint to follow the sample data load from another
terminal, in the kit folder, with `docker compose logs -f init-template`.

On success, you'll see something close to this:

```text
Ed-Fi API v8 pilot kit is up.

  API / Discovery:  https://localhost/api
  Token endpoint:   https://localhost/api/oauth/token
  CS config:       https://localhost/config
  Swagger UI:       https://localhost/swagger
  PGAdmin:          https://localhost/pgadmin

Database engine: postgresql
Template in use: minimal

Bootstrap (admin) credentials: .../ed-fi-api-v8/.runtime/bootstrap-credentials.json
This is an administrative credential for local testing only -- it is not representative of
a production integration client.

Next steps:
  - Create a scoped credential: ./new-credential.sh --shape sis --name <your-name>
  - Run the smoke test:         ./smoke-test.sh
```

If it fails, `start` names the failing service(s), prints their last 20 log lines, and shows the
exact `docker compose logs <service>` command to see more -- see
[Troubleshooting](#troubleshooting). Running `start` again against an already-running stack exits 0
and changes nothing.

To start on the populated template instead of the default minimal one:

```shell
# Bash
./start.sh --template populated

# PowerShell
.\start.ps1 -Template populated
```

This only takes effect on a database that hasn't been initialized yet. Changing `DATABASE_TEMPLATE`
on an already-initialized database requires `./reset.sh --start` (see
[Stopping, resetting, and switching templates](#stopping-resetting-and-switching-templates)).

#### Use SQL Server instead of PostgreSQL

PostgreSQL is the default. To run the Ed-Fi API and CS on Microsoft SQL Server instead, select it
when you first start the kit:

```shell
# Bash
./start.sh --database-engine mssql

# PowerShell
.\start.ps1 -DatabaseEngine mssql
```

The option writes `DATABASE_ENGINE=mssql` to `.env` once `start`'s checks pass (you can also set that
yourself before the first start). If `start` stops before that, for example because a port is taken, its
last line is the command to repeat, with your options. Once it's saved, later `start`, `stop`, `reset`,
`smoke-test`, and `new-credential` runs use SQL Server without it. An exported `DATABASE_ENGINE` overrides
`.env`, as it does for `docker compose` itself.
Add `--template populated` / `-Template populated` as usual: both templates and the smoke test work
on either engine. On success, `start` prints `Database engine: mssql`.

- **It needs an amd64 host.** Microsoft publishes the SQL Server container image for amd64 only.
- **The database image is built on your machine, and must never be published.** SQL Server's
  license doesn't allow publishing a Docker image that contains SQL Server, so the kit ships only
  the recipe, [`sqlserver/Dockerfile`](sqlserver/Dockerfile). The first SQL Server start builds the
  image `edfi-pilot-sqlserver:local` from it, on top of Microsoft's SQL Server 2025 image
  (`MSSQL_BASE_IMAGE` in `.env`, pinned by digest and downloaded from `mcr.microsoft.com`). **Don't
  push this image to any registry, and don't share it any other way.** To build it ahead of the
  first start, or to rebuild it after changing `MSSQL_BASE_IMAGE`, run `docker compose build db` with
  `DATABASE_ENGINE=mssql` in `.env`. Details:
  [`sqlserver/README.md`](sqlserver/README.md).
- **You accept the SQL Server license on every start.** The kit runs SQL Server Developer edition,
  which is free and licensed for development and test only. Every SQL Server start shows the
  [license terms](https://aka.ms/useterms) (on that page, open the entry
  "SQL Server 2025 Developer, Express, Evaluation") and asks
  `Do you accept the SQL Server license terms? [y/N]`. Only `y` or `yes` continues; anything else,
  including Enter, stops with nothing started. Your answer isn't saved anywhere, so every start asks
  again. In scripts or CI, where there is no terminal to ask, pass `--accept-sql-server-eula` (Bash)
  or `-AcceptSqlServerEula` (PowerShell) to accept without the question; without it, `start` stops.
- **Raw `docker compose up` needs the acceptance too.** After you accept, PowerShell keeps
  `MSSQL_ACCEPT_EULA=Y` in the current window until you close it; Bash keeps it only inside
  `start.sh`. The kit's other scripts never create the database container, so they don't need it.
  A raw `docker compose up` that creates or recreates the `db` container does: without
  `MSSQL_ACCEPT_EULA=Y` in its environment, SQL Server refuses to run and says so in
  `docker compose logs db`. In Bash, or in a new PowerShell window, set it yourself for that
  command, which is your own acceptance of the license:

  ```shell
  # Bash
  MSSQL_ACCEPT_EULA=Y docker compose up -d db

  # PowerShell
  $env:MSSQL_ACCEPT_EULA = 'Y'; docker compose up -d db
  ```

- **Memory.** `MSSQL_MEMORY_LIMIT_MB` (default `4096`, minimum `2048`) caps SQL Server's memory.
- **Connecting a database tool.** SQL Server listens on `127.0.0.1,1435` (`MSSQL_PORT`). Log in as
  `sa` with `MSSQL_SA_PASSWORD` from your `.env`; the database is `MSSQL_DB_NAME` (default
  `edfi_datamanagementservice`). SQL Server uses a self-signed certificate, so tell your tool to trust
  it (for example `TrustServerCertificate=true`, or `-C` with `sqlcmd`).
- **Usage data.** SQL Server Developer edition collects usage data for Microsoft, and Microsoft offers no
  way to turn that off in this edition. The kit's database container can't look up names outside the kit,
  so SQL Server can't find Microsoft's servers to send it. This isn't a firewall: the container can still
  connect to an IP address directly.
- **There is no PGAdmin on SQL Server.** PGAdmin works only with PostgreSQL. On SQL Server it isn't
  started, `start` doesn't print its URL, and `https://localhost/pgadmin/` returns the kit's `503`
  "service is not reachable" response.
- **Switching engines deletes the database.** `start` refuses to start one engine while the other
  engine's database still exists. Run `./reset.sh` first, which deletes all of the kit's data, then
  start with the engine you want; see
  [Stopping, resetting, and switching templates](#stopping-resetting-and-switching-templates).

### 4. Create an integration credential

Using the shape table [above](#which-instructions-apply-to-you), for example:

```shell
# Bash
./new-credential.sh --shape sis --name my-sis-client

# PowerShell
.\new-credential.ps1 -Shape sis -Name my-sis-client
```

Expected output (printed once -- the secret can't be recovered later, so save it now):

```text
---------------------------------------------------------------
Credential "my-sis-client" created (shape=sis, claimSet=SISVendorEdOrgWrite)
Key:       <generated>
Secret:    <generated>
Token URL: https://localhost/api/oauth/token
Data API:  https://localhost/api/data
Saved to:  <kit folder>/.runtime/credentials/my-sis-client.json
WARNING: this secret cannot be recovered later -- store it now.
---------------------------------------------------------------
```

The script also makes one authorized request with the new credential before printing this, so a
successful run means the credential already works end to end with no extra configuration.

> **If the secret contains `$`:** Configuration Service generates integration secrets, and they can
> include `$`. Docker Compose interpolates `$` in `.env` and `env_file` values, so when you copy a
> credential into a Compose env file of your own, write each `$` as `$$`; otherwise authentication
> fails with a `401`. Use the secret exactly as printed everywhere else (the credential JSON file,
> `curl -u`, `.http` files, the token request). The kit's own generated `.env` secrets never contain `$`.

### 5. Run the smoke test

```shell
# Bash
./smoke-test.sh

# PowerShell
.\smoke-test.ps1
```

Exercises a token request, Discovery, a descriptor read, a write and read-back, a session in
school year 2050 (the last seeded school year), limit/offset and cursor paging, a change-query
extract, an ETag update plus a deliberately stale ETag, a deliberately invalid request, and -- only
on the populated template -- an assessment-style reference write. Prints one PASS/FAIL/SKIP line per step and a summary, and exits non-zero if
anything failed.

To diagnose an authorization failure (for example a `403` in the assessment step), add `--debug`
(Bash) or `-DebugCredentials` (PowerShell) to print each client key and secret the test uses.
**This prints live secrets**, so don't share or paste the output.

### 6. Make your first authenticated request

Your credential file (`.runtime/credentials/<name>.json`) holds the `key`, `secret`, `tokenUrl`,
`apiBaseUrl`, and `dataApiBaseUrl` you need. Three things trip people up on the first request:

- **The token endpoint accepts HTTP Basic auth only.** Send the key and secret as the Basic
  `Authorization` header, with `grant_type=client_credentials` in the form body. Putting
  `client_id`/`client_secret` in the body instead returns `400 Malformed Authorization header`.
- **`apiBaseUrl` (for example `https://localhost/api`) is the Discovery root, not the data root.**
  Resource requests go to `dataApiBaseUrl` (for example `https://localhost/api/data`), so
  `{apiBaseUrl}/ed-fi/schools` returns `404` while `{dataApiBaseUrl}/ed-fi/schools` works.
  `dataApiBaseUrl` is not built by hand: `new-credential` reads it from the Discovery document
  (`GET {apiBaseUrl}`, no authentication needed) at `urls.dataManagementApi`, and you can do the same
  in your own client.
- **Your claim set decides what you can read.** Pick a first request your credential can actually
  make, from the table below.

| Credential shape | Suggested first request | Why this one |
| --- | --- | --- |
| `sis` | `GET {dataApiBaseUrl}/ed-fi/schools` | the request `new-credential` itself uses to verify this shape |
| `assessment` | `GET {dataApiBaseUrl}/ed-fi/assessments` | the verification request for this shape; on the populated template, `GET {dataApiBaseUrl}/ed-fi/students?limit=1` also works |
| `warehouse` | `GET {dataApiBaseUrl}/ed-fi/students?limit=1` | the verification request for this shape; `DataWarehouse` is read-only, so any `POST`, `PUT`, or `DELETE` returns `403` |

Worked example, using the values from your credential file in place of the placeholders. The
certificate flags are there because the certificate is self-signed; see
[Trusting the certificate](#trusting-the-certificate-from-your-own-client-code).

```shell
# Bash (needs curl and jq)
DATA_API=$(curl --cacert ssl/server.crt -s https://localhost/api | jq -r .urls.dataManagementApi)
TOKEN=$(curl --cacert ssl/server.crt -s -u "<key>:<secret>" \
  -d "grant_type=client_credentials" https://localhost/api/oauth/token | jq -r .access_token)
curl --cacert ssl/server.crt -H "Authorization: Bearer $TOKEN" "$DATA_API/ed-fi/schools?limit=5"
```

```powershell
# PowerShell 7
$secret = ConvertTo-SecureString "<secret>" -AsPlainText -Force
$credential = [pscredential]::new("<key>", $secret)
$dataApi = (Invoke-RestMethod -SkipCertificateCheck -Uri https://localhost/api).urls.dataManagementApi
$token = (Invoke-RestMethod -SkipCertificateCheck -Method Post `
  -Uri https://localhost/api/oauth/token -Authentication Basic -Credential $credential `
  -Body @{ grant_type = "client_credentials" }).access_token
Invoke-RestMethod -SkipCertificateCheck -Uri "$dataApi/ed-fi/schools?limit=5" `
  -Authentication Bearer -Token (ConvertTo-SecureString $token -AsPlainText -Force)
```

A `200` with a JSON array means you're through. A `403` on a path that isn't in the table usually
means your claim set doesn't cover it; see
[`docs/credentials-and-claim-sets.md`](docs/credentials-and-claim-sets.md).

[`http/smoke.http`](http/smoke.http) (open it in VS Code with the
[REST Client](https://marketplace.visualstudio.com/items?itemName=humao.rest-client) extension) is
the same full sequence `smoke-test` runs, one request at a time, with the actual responses visible.
**It needs the bootstrap (admin) credential** from `.runtime/bootstrap-credentials.json`, not an
integration credential from step 4. Parts of it create education organizations and write data that
a read-only `warehouse` credential or an `assessment` credential isn't permitted to touch. The
`.http` files read their secrets from a git-ignored `http/.env`: copy
[`http/.env.example`](http/.env.example) to `http/.env` and fill it in.

## URLs, routes, and default credentials

**Everything below is a local-development-only value** (NFR-SEC-4). NGINX binds only to
`BIND_ADDRESS` (default `127.0.0.1`); changing it to `0.0.0.0` exposes the kit, and every credential
below, to your network.

| Route | What it is | Notes |
| --- | --- | --- |
| `https://localhost/api` | Ed-Fi API v8 Discovery | path from `DMS_PATH_BASE` (default `api`) |
| `https://localhost/api/oauth/token` | OAuth2 token endpoint | client-credentials grant only |
| `https://localhost/config` | CS | path from `CONFIGURATION_SERVICE_PATH_BASE` (default `config`); manages vendors, applications, and credentials |
| `https://localhost/swagger/` | Swagger UI | see [below](#things-worth-knowing-before-you-dig-in) -- needs internet access in your browser |
| `https://localhost/pgadmin/` | PGAdmin | PostgreSQL only; see [below](#things-worth-knowing-before-you-dig-in) -- prompts for the database password |
| `https://localhost/data/v3/...` | rewritten to `/api/data/...` | toggle: `DATA_V3_REWRITE_ENABLED` (default `true`); see the caveat below |
| `127.0.0.1:5435` | PostgreSQL | `POSTGRES_PORT`; for host database tools such as `psql` |
| `127.0.0.1,1435` | SQL Server, when selected | `MSSQL_PORT`; user `sa`; for host database tools such as `sqlcmd` |

**The `/data/v3` rewrite is a pilot compatibility affordance, not a supported Ed-Fi API v8 path.**
It exists so a client that hard-codes the legacy `/data/v3` path segment can participate without a
code change first. Set `DATA_V3_REWRITE_ENABLED=false` in `.env` to test against native v8 paths
only (it then 404s instead of rewriting). If your own client relies on it, the pilot program
specifically wants to know.

**Default credentials.** On first run, `start` creates `.env` from `.env.example` and immediately
replaces the published placeholder values for `POSTGRES_PASSWORD`,
`CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET`, `CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET`,
`CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET`, `CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY`,
`CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY`, `PGADMIN_DEFAULT_PASSWORD`, and `MSSQL_SA_PASSWORD`
with values generated only for your environment -- nothing in the repository is a value you'd
actually authenticate with. Open your own `.env` to read one of them (for example, to log into
PGAdmin below). `PGADMIN_DEFAULT_EMAIL` stays at its example value, `admin@example.com`, unless you
change it.

## Trusting the certificate from your own client code

The kit's HTTPS certificate (`ssl/server.crt`) is self-signed, for `localhost`/`nginx`/`127.0.0.1`
only, and valid for local development only (NFR-SEC-1) -- this is not how production Ed-Fi API v8
deployments terminate TLS. Your client needs to either trust it or skip verification in a way you
would never do for a real endpoint:

- **curl:** `curl --cacert ssl/server.crt https://localhost/api`
- **Python (`requests`):** `requests.get(url, verify="ssl/server.crt")`
- **PowerShell 7:** `Invoke-RestMethod -SkipCertificateCheck -Uri https://localhost/api` skips
  verification for that one call (local development only). To trust the certificate instead, use
  the `certutil` command in the .NET bullet below.
- **Node.js:** set the environment variable `NODE_EXTRA_CA_CERTS=ssl/server.crt` before your process
  starts.
- **.NET:** `HttpClient` validates against the OS certificate trust store by default, so trusting
  `server.crt` at the OS level covers it too:
  - Windows: `certutil -addstore -user Root ssl\server.crt`
  - macOS: `security add-trusted-cert -d -r trustRoot -k ~/Library/Keychains/login.keychain-db ssl/server.crt`
  - Linux: `sudo cp ssl/server.crt /usr/local/share/ca-certificates/edfi-pilot-kit.crt && sudo update-ca-certificates`

  For a quick, dev-only shortcut instead of trusting the certificate at the OS level, a custom
  `HttpClientHandler.ServerCertificateCustomValidationCallback` that returns `true` skips
  verification entirely -- only ever appropriate for this local kit, never for code that might run
  against a real endpoint.

If you use a hostname other than `localhost` to reach the kit, regenerate the certificate to include
it (the script's SANs are `localhost`, `nginx`, and `127.0.0.1`; see `ssl/generate-certificate.sh
--help`).

## The bootstrap (admin) credential

Startup creates one broad-access **bootstrap credential** -- a "Pilot Kit Bootstrap (ADMIN)" vendor
and application using the standard `EdFiSandbox` claim set -- and uses it to create a baseline
**education organization hierarchy** (the parent-child chain from state agency to district to
school; Ed-Fi calls this abstraction an **education organization**): one State Education Agency
(SEA, id `99`), one Local Education Agency (LEA, id `9900`), and three schools (`990001`, `990002`,
`990003`). A participant credential has to be scoped to an education organization to do anything
useful, and a freshly initialized minimal-template database has none yet -- the bootstrap credential
exists to break that chicken-and-egg problem, not to be used for integration testing.

Its key and secret are written to `.runtime/bootstrap-credentials.json`, the only place the secret
is recoverable after creation. It is **not representative of a production integration client**: it
can create, read, update, and delete data anywhere in the hierarchy it's scoped to. It is also
narrower than "everything" -- `EdFiSandbox` reads people (students, staff, contacts) through the
`RelationshipsWithEdOrgsAndPeople` authorization strategy, so this credential cannot read arbitrary
students outside organizations it's related to.

Use a credential from [`new-credential`](#which-instructions-apply-to-you) for integration testing
instead. See [`docs/credentials-and-claim-sets.md`](docs/credentials-and-claim-sets.md) for the
credential file's exact fields and how to rotate or remove this credential once you no longer want
it present.

## The Data Warehouse claim set

No standard Ed-Fi claim set grants broad read access, so the kit adds one: **`DataWarehouse`**,
which grants `Read` and `ReadChanges` (the action that gates `/deletes`, `/keyChanges`, and
change-query extracts) on every resource and descriptor domain, with no education organization
scoping and no Create/Update/Delete. It's defined in version control at
[`bootstrap/claimsets/DataWarehouse.json`](bootstrap/claimsets/DataWarehouse.json), reviewable like
any other file in this repository. The kit's other claim set,
[`bootstrap/claimsets/SISVendorEdOrgWrite.json`](bootstrap/claimsets/SISVendorEdOrgWrite.json), is the
default for `--shape sis`: `SISVendor` plus `Create`/`Read`/`Update`/`Delete` on
`stateEducationAgency`, `localEducationAgency`, and `school`.

Use file [warehouse-claimset.http](./http/warehouse-claimset.http) to create and test a
set of credentials using the `DataWarehouse` claimset.

**This is a kit invention, not a standard Ed-Fi Alliance claim set.** The absence of a read-all
claim set in the platform is itself one of the things this pilot can help confirm one way or the
other -- if you have feedback on whether this claim set's shape matches what a real downstream
integration needs, that is exactly the kind of feedback the pilot wants (see
[Feedback](#feedback)).

## Applying a claim set change immediately

Ed-Fi API v8 caches claim set information, so a claim set imported or changed while Ed-Fi API is already
running isn't picked up right away -- requests can return `HTTP 500` for up to 10 minutes until the
cache refreshes. The kit avoids this for its own `DataWarehouse` claim set by importing it before
Ed-Fi API starts, but if **you** add or change a claim set on an already-running stack, force an immediate
reload:

```http
POST https://localhost/api/management/reload-claimsets
Authorization: Bearer <token with the dms-management-operator role>
```

Only the kit's `PilotKitAdmin` CS client carries the required role
(`DMS_CLAIMSET_RELOAD_ROLE`, default `dms-management-operator`) -- a participant integration
credential gets `403`, and an unauthenticated request gets `401`. Get a token for it the same way
[`http/claimset-test.http`](http/claimset-test.http) does:

```http
POST https://localhost/config/connect/token
Content-Type: application/x-www-form-urlencoded

grant_type=client_credentials&client_id=PilotKitAdmin&client_secret=<CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET from .env>&scope=edfi_admin_api/full_access
```

`GET https://localhost/api/management/view-claimsets` (same bearer token) lists what Ed-Fi API currently
has cached, useful for confirming a reload took effect. Set `DMS_CLAIMSET_RELOAD_ENABLED=false` in
`.env` to turn both endpoints off entirely (`404`); the rest of the stack is unaffected.

## Things worth knowing before you dig in

A few behaviors you'll likely run into, each worth one sentence:

- **PGAdmin prompts for the database password on connect.** The preconfigured server definition
  deliberately stores no password; enter `POSTGRES_PASSWORD` from your `.env` when PGAdmin asks.
  PGAdmin runs only on PostgreSQL; on SQL Server, use your own SQL Server tool (see
  [Use SQL Server instead of PostgreSQL](#use-sql-server-instead-of-postgresql)).
- **A Profile created while Ed-Fi API is already running isn't usable until Ed-Fi API restarts** (or up to 30
  minutes pass, Ed-Fi API's Profile cache window) -- the kit ships no Profiles itself, but if you add one
  through CS, restart Ed-Fi API (`docker compose restart dms`) before relying on it.
- **A school-scoped SIS credential can still read every school in the hierarchy**, not just the one
  it's scoped to -- the SIS claim set's (`SISVendor` and `SISVendorEdOrgWrite`) school read uses an authorization
  strategy that doesn't further restrict by education organization. This is expected Ed-Fi platform
  behavior, not a kit defect.
- **A scoped SIS credential can modify any State Education Agency, Local Education Agency, or school**, not just
  the ones it's scoped to -- `SISVendorEdOrgWrite` grants `Update` and `Delete` on `stateEducationAgency`,
  `localEducationAgency`, and `school` with `NoFurtherAuthorizationRequired`. That is acceptable for a single-tenant
  pilot kit; it would not be for a shared deployment.
- **Swagger UI needs internet access in your browser.** `/swagger/` loads `swagger-ui-dist` from
  `unpkg.com` at browse time; if your network blocks it, the page won't render even though the rest
  of the kit is unaffected.

## The populated template

The **populated template** (DS 5.2's published synthetic sample data set, on top of the minimal
template's descriptors) exists for read-oriented and reference-resolving testing, which needs data
to already be there. It adds:

- the sample district **Local Education Agency 255901 ("Grand Bend ISD")**, an education service
  center (`255950`), a post-secondary institution (`6000203`), and a community provider
  (`19255901`) -- none of these collide with the kit's own baseline hierarchy (`99`/`9900`/`990001`-`990003`)
- 3 sample schools under that LEA, for 6 schools total once the baseline hierarchy is also created
- **960 students**, 1,873 contacts, 68 staff, 40,320 grades, 13,667 course transcripts, 13,440
  student section associations, and 71 student health records

**Cost relative to the minimal template** (FR-TMPL-9, NFR-PORT-5): about 2 - 5 minutes of sample
data loading on the first start (typically 3 - 8 minutes for a whole clean start), about +140 MB of database
size (about 194 MB total), and about +570 MB of volume size on disk (about 700 MB total for `db-data`).
These are PostgreSQL figures. It contains **only the published Ed-Fi synthetic sample data** -- no
real student records of any kind.

**On SQL Server** (Ed-Fi API 8.1.0), the populated template takes about 5 minutes of sample data
loading on the first start (about 7 minutes for a whole clean start, with the images already built),
and adds about 1.1 GB of volume size on disk (about 1.5 GB total for `mssql-data`, against about
360 MB on the minimal template). That is on top of the SQL Server images described in
[Prerequisites](#prerequisites).

These are single-host measurements, not a performance benchmark (NFR-PERF-4): a single-machine
Compose environment is not a performance-representative deployment, so don't read throughput or
timing claims into these numbers beyond "how long will my own first start take."

## Logs

- **NGINX** writes one JSON object per request to `${LOG_DIR:-./logs}/nginx/access.json` (time,
  request and correlation IDs, client address, method, the raw and rewritten URI, status, sizes,
  timing, the upstream service/address/status/time, and whether the `/data/v3` rewrite applied), and
  warnings/errors to `error.log` in the same directory. Both survive `docker compose down`, since
  they're on the host filesystem, not only in the container.
- **Ed-Fi API and CS are not file-logged to that directory.** Read their logs with
  `docker compose logs dms` / `docker compose logs config` (or `docker logs`). Set `DMS_LOG_LEVEL` /
  `CONFIGURATION_SERVICE_LOG_LEVEL` in `.env` (`Debug`, `Information`, `Warning`, `Error`) to change
  verbosity; Ed-Fi API defaults to `Warning` because at `Information` it writes enough per request that
  Docker's own log rotation can discard an error window within minutes during a populated-template load.
- **A correlation ID ties a request together across services.** Send a `correlationid` request
  header yourself, or NGINX generates one; it appears in both the NGINX access log and the Ed-Fi API
  log lines for that request.
- `MASK_REQUEST_BODY_IN_LOGS=true` (the default) keeps request bodies out of `Debug`-level logs --
  leave it on unless you specifically need bodies and understand they may contain submitted data.

## Tuning PostgreSQL for load tests

These settings apply only to PostgreSQL. On SQL Server, the one exposed setting is
`MSSQL_MEMORY_LIMIT_MB`.

The kit ships PostgreSQL settings tuned from a tester's load runs. Four settings are exposed in
`.env`:

| Variable                      | Kit default | PostgreSQL stock |
| ----------------------------- | ----------- | ---------------- |
| `POSTGRES_SHARED_BUFFERS`     | `2560MB`    | `128MB`          |
| `POSTGRES_WORK_MEM`           | `32MB`      | `4MB`            |
| `POSTGRES_MAX_WAL_SIZE`       | `8GB`       | `1GB`            |
| `POSTGRES_CHECKPOINT_TIMEOUT` | `30min`     | `5min`           |

**On a small machine** (Docker or the WSL 2 VM with under roughly 4 GB of memory), set the stock
values in `.env` instead:

```text
POSTGRES_SHARED_BUFFERS=128MB
POSTGRES_WORK_MEM=4MB
POSTGRES_MAX_WAL_SIZE=1GB
POSTGRES_CHECKPOINT_TIMEOUT=5min
```

This is one tester's observation from a single small side-by-side run, not a guarantee. The tuned
stack was modestly faster, and the stock stack produced occasional HTTP 502 responses on token
requests under load that the tuned stack did not. Your results will depend on your hardware and
workload; treat the profile as a starting point and compare against your own baseline.

Things to know:

- **Memory.** `shared_buffers=2560MB` (2.5 GB) needs Docker Desktop (or the WSL 2 VM) to have
  comfortably more memory than that, since the other services need memory too. On Windows, raise
  `memory=` in `%UserProfile%\.wslconfig` and run `wsl --shutdown`. `work_mem` is per sort/hash
  operation per connection, so it can multiply under concurrency.
- **Shared memory (`/dev/shm`).** `shared_buffers` is allocated from regular memory, not `/dev/shm`,
  so the profile above does not need a larger `shm_size`. Docker's 64 MB `/dev/shm` is used by
  parallel queries; if you see `could not resize shared memory segment`, raise `POSTGRES_SHM_SIZE`
  (for example `256m`).
- **Disk and recovery.** A larger `max_wal_size` and longer `checkpoint_timeout` mean fewer
  checkpoints but more WAL on disk (up to about 8 GB here) and a longer crash recovery after an
  unclean stop.
- **Applying changes.** The settings are read when the container starts, so recreate the `db`
  container: run `./start.sh` / `start.ps1`, or `docker compose up -d db`. The `db-data` volume is
  kept, so no data is lost; no reset is needed. Verify with
  `docker compose exec db psql -U postgres -c "SHOW shared_buffers"`.
- **Existing `.env` files.** Start warns about variables missing from your `.env` and prints their
  defaults; you do not need to add them unless you want to change them.

## Privacy

This kit's data stores -- the databases Ed-Fi API and CS read from and write to -- are intended for
**synthetic or de-identified data only**. Do not submit real student records into this environment.
The populated template's sample data is itself entirely synthetic. Logs and anything you extract
from the API may contain payload fragments and identifiers from whatever you did submit; review
them before sharing outside your organization. `./reset.sh` removes the persisted database
contents; it does not remove `${LOG_DIR:-./logs}/` or anything under `.runtime/credentials/` on its
own initiative beyond what's documented in
[Stopping, resetting, and switching templates](#stopping-resetting-and-switching-templates) --
delete those directories yourself if you want logs and saved credentials gone too.

## Stopping, resetting, and switching templates

- **Stop, keep data:** `./stop.sh` / `.ps1` (`docker compose stop`, plus any container left running
  from before a `DATABASE_ENGINE` change). Persisted data -- the database, the ApiSchema volume, and
  PGAdmin's data -- is kept. Start it again with `./start.sh`.
- **Destructive reset:** `./reset.sh` / `.ps1` (`docker compose down -v --remove-orphans`) removes
  every persisted volume, including the database of either engine, and every file under `.runtime/`
  except `.gitkeep` -- the bootstrap credential and any credentials you provisioned stop working.
  `.env` and the TLS certificate are kept. Without `--force`/`-Force`, it prompts for confirmation
  and shows exactly what will be removed first; answering anything but `yes`, or running it with no
  terminal attached, changes nothing. Add `--start`/`-Start` to bring the kit back up immediately afterward.
  On SQL Server with no terminal attached, also add `--accept-sql-server-eula`/`-AcceptSqlServerEula`,
  which reset passes on to start; without it, reset stops before deleting anything.
- **Switching `DATABASE_TEMPLATE`:** only takes effect on a database that hasn't been initialized
  yet. Changing it in `.env` (or via `./start.sh --template populated`) against an already-initialized
  database does not reload anything -- the template loader detects the mismatch and leaves the
  database as-is, logging a warning that a reset is required. Run `./reset.sh --start` to actually
  switch.
- **Switching `DATABASE_ENGINE`** (PostgreSQL or SQL Server): `start` checks the selected engine
  against the database that already exists, however you selected it (the option, `.env`, or an
  exported variable). If the other engine's database exists, it stops, changes nothing, and tells
  you to reset. Run `./reset.sh` (which deletes all of the kit's data), then start with the new
  engine, for example `./start.sh --database-engine mssql` (PowerShell:
  `.\start.ps1 -DatabaseEngine mssql`).
- **Repair bootstrapping without a full reset:** `./bootstrap.sh` / `.ps1` reruns the bootstrap
  credential and baseline hierarchy creation against an already-running stack (`docker compose run
  --rm --no-deps init-bootstrap`); useful if `bootstrap-credentials.json` was lost or a baseline
  record was deleted by hand. Requires the stack to already be running, and leaves its containers as
  they are.

## Troubleshooting

See [`docs/troubleshooting.md`](docs/troubleshooting.md) for port conflicts, certificate trust
failures, startup timeouts and failures, SQL Server, volume reset, switching templates, and
bootstrapping failures, each with the exact command or message to look for.

## Known limitations

- **The comparative Ed-Fi ODS/API 7.3.2 environment described in the PRD is not in this version.**
  The `odsapi` Compose profile, ODS Admin API, and every requirement tagged `FR-COMP` are out of
  scope for this build, as are the v7 halves of a few other requirements. ODS/API v7 comparison
  support is planned for a later version.
- **There is no scripted metrics/reporting tooling.** Log parsing and run reports (PRD section
  3.11, `FR-MET-*`) are explicitly out of scope for this build; error counts, record counts, and
  timing are things you'll need to assemble yourself from the logs described above.
- **Ed-Fi API and CS logs aren't written to the log directory, for now.** Only NGINX writes there. Read
  Ed-Fi API and CS logs with `docker compose logs dms` / `docker compose logs config` (see [Logs](#logs)).
  Docker's log rotation can discard older lines.
- **macOS and arm64 are untested.** Every build and measurement in this kit's verification was done
  on Windows, on an amd64 host. The kit has not been run on macOS, and the locally built `tools`
  image has not been built or run on arm64 (for example, Apple Silicon Macs).
- **SQL Server needs an amd64 host.** Microsoft publishes the SQL Server container image for amd64
  only, so the SQL Server option doesn't run on arm64.
- **On Ed-Fi API 8.1.0, writes to SQL Server are slower than to PostgreSQL.** In the kit's CI, a
  clean start on the populated template took about 11 minutes on SQL Server against about 7 on
  PostgreSQL, image downloads and builds included. Ed-Fi API 8.1.1 fixes the slow SQL Server writes
  (DMS-1721) and another SQL Server write-path issue (DMS-1724); the kit will move to it once it is
  published. Keep this in mind when you compare the two engines' timings.
- **PGAdmin is PostgreSQL only.** On SQL Server, `/pgadmin/` returns `503`; use your own SQL Server
  tool against `127.0.0.1,1435`.
- **The SQL Server database image is built on your machine.** Its license doesn't allow publishing
  it, so there is no prebuilt image to pull: the first SQL Server start builds it (see
  [Use SQL Server instead of PostgreSQL](#use-sql-server-instead-of-postgresql)).
- **Minimum RAM and CPU haven't been measured.** The kit doesn't publish a RAM or CPU requirement.
- **The first build and start need internet access.** See [Prerequisites](#prerequisites) for what
  the kit downloads. After that, only your browser reaches out, to load Swagger UI from `unpkg.com`.
- **Swagger UI needs internet access in your browser.** If your network blocks `unpkg.com`,
  `/swagger/` won't render. The rest of the kit is unaffected.
- **A `studentAssessment` that references an assessment in a disallowed namespace returns `500`
  instead of `403`.** The response is `An unexpected problem has occurred.`, and on PostgreSQL the
  Ed-Fi API log (`docker compose logs dms`) shows `Npgsql.PostgresException 42P08: could not
  determine data type of parameter $1` in
  `CompositeRelationalWriteSecondCommand.MapAuthorizationFailureAsync`. This is an upstream Ed-Fi API
  issue, not something the kit can fix. Workaround: use an allowed namespace prefix for the
  assessment (see [Namespace prefixes](docs/credentials-and-claim-sets.md#namespace-prefixes)).
- **Swagger UI leaves `pageSize` empty.** Ed-Fi API v8 advertises a default `pageSize` of 500, but rejects
  `pageSize` without `pageToken`. So the kit's Swagger UI removes that default. To page with a
  cursor in Swagger UI, fill in both.
- **A claim set change on an already-running stack can take up to 10 minutes to take effect** if you
  don't call the reload endpoint described [above](#applying-a-claim-set-change-immediately) -- the
  kit's own `DataWarehouse` claim set avoids this by importing before Ed-Fi API starts, but a claim set
  you add yourself will need either the reload call or a Ed-Fi API restart.
- **A Profile created while Ed-Fi API is running isn't usable for up to 30 minutes** without a Ed-Fi API
  restart (see [above](#things-worth-knowing-before-you-dig-in)).
- **Self-signed HTTPS is friction against a fast setup.** Certificate trust is the most likely place
  to stall; see [Trusting the certificate](#trusting-the-certificate-from-your-own-client-code) and
  [Troubleshooting](#troubleshooting).
- **The `DataWarehouse` claim set is a kit invention**, so authorization results observed through it
  are not reproducible against a stock Ed-Fi API v8 platform; see
  [above](#the-data-warehouse-claim-set).
- **The bootstrap credential is a standing broad-access credential in your environment** until you
  remove it (see [`docs/credentials-and-claim-sets.md`](docs/credentials-and-claim-sets.md));
  authorization behavior observed through it is not representative of a production client.
- Ed-Fi Admin App, Keycloak or any external identity provider, multi-tenancy, custom education
  organization hierarchies, Data Standard versions other than 5.2, Ed-Fi extensions/TPDM, and
  production deployment guidance are all out of scope for this kit.

## Feedback

GitHub Issues are enabled for everyone on this repository -- post problems or requests there rather
than through an Ed-Fi Community case (see the [root README](../README.md)). Feedback the pilot
specifically wants:

- Whether the `DataWarehouse` claim set's shape (read-everything, no education organization
  scoping) matches what a real downstream integration needs.
- Whether your client relied on the `/data/v3` compatibility rewrite rather than native v8 paths.
- Anything else that made setup slower or more confusing than this document implies it should be.

Review logs, extracted data, and anything else you plan to share for identifiers or payload
fragments first (see [Privacy](#privacy)).
