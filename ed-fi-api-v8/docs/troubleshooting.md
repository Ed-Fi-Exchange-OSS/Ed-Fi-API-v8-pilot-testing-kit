# Troubleshooting

Companion to the [main README](../README.md). Covers port conflicts, certificate trust failures,
startup timeouts and failures, SQL Server, volume reset, switching templates, bootstrapping
failures, and updating an existing kit.

## Port conflicts

The kit binds `HTTP_PORT` (default `80`) and `HTTPS_PORT` (default `443`) on `BIND_ADDRESS` (default
`127.0.0.1`), and the database port on `127.0.0.1` only, whatever `BIND_ADDRESS` is: `POSTGRES_PORT`
(default `5435`) on PostgreSQL, or `MSSQL_PORT` (default `1435`) on SQL Server. If one of those is
already in use on your host, Compose will fail to bring up `nginx` or `db`. Change the conflicting
value(s) in `.env` before starting -- or before re-running `start` if you already have a `.env` --
and repeat your `start` command, with its options. No other host port is published by this kit.

`start` checks these three ports before it runs Compose, each at the address it binds: the NGINX
ports at `BIND_ADDRESS` (at `127.0.0.1` when that is `0.0.0.0`), and the database port at
`127.0.0.1`. If something is already accepting connections on one, it stops without starting
anything and names the variable(s) to change, with the address. It skips the check for a port the
kit's own running `nginx` or `db` holds, so re-running `start` on a running stack still works. If you
change a port while the kit is running, the new one is checked. A listener bound only to some other
address isn't seen; a conflict the check misses still surfaces as Compose's bind error.

`start` writes `--database-engine` and `--template` to `.env` only after all of its checks pass. If it stops
before that, its last line is the command to repeat. A plain `start` would use the engine and template
already in `.env`: in a new one, PostgreSQL and the minimal template.

`start` also stops, naming both variables, if you gave two of these ports the same number on the same
address. The database port shares an address with the NGINX ports when `BIND_ADDRESS` is `127.0.0.1` or
`0.0.0.0`.

Changing `HTTPS_PORT` also requires changing `PUBLIC_ORIGIN`, because the printed URLs, the saved
credential files (token URL, `apiBaseUrl`, and `dataApiBaseUrl`), and the CORS origins are all built from
`PUBLIC_ORIGIN`. For example, with `HTTPS_PORT=8443` set `PUBLIC_ORIGIN=https://localhost:8443`; with
the default `443`, leave the port off (or write `:443`). `start` stops with an error that names the
exact value to set if the two disagree.

If you change them on a kit that has already run, the next `start` updates the URLs in
`.runtime/bootstrap-credentials.json` and keeps its key and secret. It doesn't change the files that
`new-credential` wrote in `.runtime/credentials/`: edit `tokenUrl`, `apiBaseUrl` and `dataApiBaseUrl` in
them, or create a new credential. Their keys and secrets still work.

## Certificate trust failures

- **A client rejects the certificate as untrusted:** see [Trusting the certificate from your own
  client code](../README.md#trusting-the-certificate-from-your-own-client-code) in the main README
  for the `curl`/.NET/Python/Node approaches.
- **You changed the hostname you use to reach the kit** (something other than `localhost`): the
  shipped certificate generators (`ssl/generate-certificate.sh` and `.ps1`) hard-code the names the
  certificate is valid for -- its Subject Alternative Names are only `localhost`, `nginx`, and
  `127.0.0.1` -- so regenerating it does not add your hostname. To use another hostname, supply your
  own `ssl/server.crt` and `ssl/server.key` whose SANs include it, then restart NGINX:

  ```shell
  docker compose restart nginx
  ```

- **`ssl/generate-certificate.(sh | ps1)` refuses to run:** when both `server.crt` and
  `server.key` already exist, it won't overwrite them without `--force`/`-Force`. That's deliberate -- confirm you actually want to replace
  the certificate (every client that trusted the old one will need to trust the new one too) before
  passing it.
- **NGINX fails to start citing a missing certificate:** `start` generates one automatically if
  `ssl/server.crt` or `ssl/server.key` is missing, so this should only happen if certificate
  generation itself failed. Re-run `./ssl/generate-certificate.sh` directly and read its error
  output; it requires `openssl` on `PATH` (or PowerShell 7 for the `.ps1` version).
- **Certificate generation fails under Git Bash on Windows** with errors about not being able to open
  or write a file under `/tmp`: older copies of the script created its scratch files in Git Bash's
  `/tmp`, which the Windows build of OpenSSL can't see. Current versions work in a temporary
  `.generate.*` directory inside `ssl/` and need no setup. If you still have an old copy, update
  the kit, or as a workaround set `TMPDIR` to a Windows-visible directory, for example
  `export TMPDIR="$(cygpath -m "$LOCALAPPDATA/Temp")"`. A leftover `ssl/.generate.*` directory
  (from an interrupted run) is safe to delete.

## Windows without PowerShell 7

The `.ps1` scripts require PowerShell 7 (`pwsh`) and refuse to run in Windows PowerShell 5.1. If
PowerShell 7 isn't installed and you can't install it, run the `.sh` scripts from Git Bash instead.
They behave the same as the `.ps1` scripts. Open Git Bash (installed with Git for Windows), `cd`
to the kit directory, and use `./start.sh`, `./new-credential.sh`, and so on. 
## Startup timeouts and failures

`start` runs `docker compose up -d --build --wait` and waits on service health rather than just
container creation (FR-LIFE-7). If any service doesn't become healthy, or a one-shot
initialization step exits non-zero, `start` prints something like:

```text
Startup did not complete.
Compose reported:
  container edfi-pilot-init-bootstrap-1 has no healthcheck configured

Checking service status...
FAILED: <service> (<reason>)

----- last 20 lines of '<service>' -----
  ...
Full logs: (cd "<path>" && docker compose logs <service>)

Inspect further with:
  (cd "<path>" && docker compose ps -a)
  (cd "<path>" && docker compose logs)
```

and exits non-zero. "Compose reported" repeats Compose's own `--wait` error (if it doesn't print a
recognizable one, `start` shows Compose's last few output lines instead). Each `FAILED` service is
one that error names, or one that `docker compose ps -a` shows as:

- `unhealthy`, or `exited with code <n>` for a non-zero exit code.
- `never started`: the container was created but never started, usually because a service it
  depends on failed first.
- A one-shot `init-` service that `exited with code 0` (or is `still running`), with a note that
  Compose `--wait` may have checked it as a long-running service. Compose does that for any service
  that no other service depends on with `condition: service_completed_successfully`, and then fails
  because a finished one-shot container can never become healthy.

Run the printed `docker compose logs <service>` command for the full history. If no failing service
can be identified, use the two inspect commands at the end of the report.

`start.sh` and `start.ps1` copy Compose's output as it streams in order to report this, so Compose
shows its plain, line-by-line progress output rather than its interactive progress display.

**Expected startup order**, if you're trying to figure out where a failure sits in the chain: `db`
and `config` (CS) become healthy first, then identity seeding, then the schema and data store
init steps, then the template load, then `dms`, then bootstrapping. A failure early in that chain
(for example, `init-identity`) usually means a problem with a secret in `.env` -- `init-identity`
validates each CS client secret (32-128 characters, with a lowercase letter, an uppercase letter, a
digit, and a special character) before touching the database, and fails naming the `.env` variable
if one is invalid.

The first `up` on a clean host also builds the `tools` image (a locally built image used by every
one-shot init step) and, on `DATABASE_TEMPLATE=populated`, loads the sample data set -- budget
several minutes for a clean first start before concluding something has hung. On SQL Server, the
first `up` also downloads the SQL Server base image and builds the database image from it.

## SQL Server

These apply only with `DATABASE_ENGINE=mssql`; see
[Use SQL Server instead of PostgreSQL](../README.md#use-sql-server-instead-of-postgresql).

- **`start` stops at the license question.** Every SQL Server start asks
  `Do you accept the SQL Server license terms? [y/N]`, and anything but `y` or `yes` stops it with
  `The SQL Server license terms were not accepted. Nothing was started.` With no terminal to ask
  (a script, CI, or redirected input), it stops with `No terminal to ask whether you accept the SQL
  Server license terms`. Pass `--accept-sql-server-eula` (Bash) or `-AcceptSqlServerEula`
  (PowerShell) to accept without the question. `reset` with `--start` takes the same option and
  passes it on; see [Volume reset](#volume-reset).
- **`start` says `MSSQL_BASE_IMAGE is empty`, `SQLCMD_VERSION or SQLCMD_SHA256 is empty`, or
  `MSSQL_SA_PASSWORD is empty`.** Your `.env` predates the SQL Server option. Copy into `.env` the
  SQL Server section of `.env.example` and the `SQLCMD_VERSION` and `SQLCMD_SHA256` lines from its
  "Pinned images and tools" section. Set your own `MSSQL_SA_PASSWORD`: 8 to 128 characters, from
  three of uppercase, lowercase, digits, and symbols, within the limits in the next item.
- **`start` says a value in `.env` `has a '$' followed by a name that isn't set`.** Compose reads
  `$NAME` in `.env` as a variable, so a password such as `abc$Def1` would silently become `abc`. Write
  each literal `$` as `$$`. Look first at `MSSQL_SA_PASSWORD`; any other value in `.env` can cause it
  too. The message leaves the name out because it can be part of a password.
- **`start` says `MSSQL_SA_PASSWORD can't be used`.** The kit accepts only plain ASCII characters in
  the `sa` password: no accented letters or emoji. This is the kit's own restriction. SQL Server
  accepts some of those passwords, but the kit's scripts can't check them reliably before a reset
  deletes your data. The kit also puts the password into SQL Server connection strings, which can't
  carry a semicolon, a quote, or a control character, a leading `=`, or a leading or trailing space.
  Choose a value without any of these in `.env`. If SQL Server has already initialized its database
  with the old value, also run `./reset.sh`, which deletes the kit's data (SQL Server keeps the
  password it was first given).
- **`start` says `MSSQL_SA_PASSWORD doesn't meet SQL Server's rules`.** SQL Server refuses an `sa`
  password with fewer than 8 or more than 128 characters, or without three of uppercase, lowercase,
  digits, and symbols. Choose another one in `.env`.
- **`start` says `MSSQL_DB_NAME must be 1-123 letters (A-Z, a-z), digits or underscores, and not a name
  SQL Server reserves`.** Rename the database in `.env`, for example `pilot_2027` instead of
  `pilot-2027`. The reserved names, in any letter case, are SQL Server's system databases (`master`,
  `model`, `msdb`, `tempdb`, and `mssqlsystemresource`) and Windows device names such as `con` and
  `aux`. A longer name that contains one, such as `master_data`, is fine.
- **`start` says the project `already holds a PostgreSQL database` (or `a SQL Server database`).**
  You selected one engine while the other engine's database still exists. Switching engines needs a
  reset, which deletes all of the kit's data: run `./reset.sh`, then start with the engine you want.
  To keep your data instead, set `DATABASE_ENGINE` back in `.env` (or unset an exported one).
- **`MSSQL_PORT` is in use.** The default is `1435`, not SQL Server's usual `1433`, so a SQL Server
  you already run is unlikely to collide. If something holds it anyway, set `MSSQL_PORT` to a free
  port in `.env` and repeat your `start` command, with its options (see [Port conflicts](#port-conflicts)).
- **The database image doesn't build.** The build downloads `MSSQL_BASE_IMAGE` from
  `mcr.microsoft.com`; a network that blocks it fails the build with a pull error. To retry the
  build alone, run `docker compose build db` (with `DATABASE_ENGINE=mssql` in `.env`).
- **`start` says `SQL Server needs an amd64 host`.** SQL Server isn't supported on arm64 hosts (for
  example Apple Silicon): Microsoft publishes its container image for amd64 only. Use PostgreSQL on
  that machine.
- **The `db` service never becomes healthy.** `db` is healthy only once SQL Server is running and the
  database `MSSQL_DB_NAME` is online with snapshot isolation on. `start` waits about 6 minutes for that
  before it fails. Read its log:

  ```shell
  docker compose logs db
  ```

  The kit's own lines start with `[kit-sqlserver]`, and a successful start ends with
  `database edfi_datamanagementservice is ready (ONLINE, READ_COMMITTED_SNAPSHOT ON,
  ALLOW_SNAPSHOT_ISOLATION ON)`. Common causes:
  - **Memory.** SQL Server needs at least 2048 MB. Keep `MSSQL_MEMORY_LIMIT_MB` at `2048` or more
    (default `4096`), and give Docker Desktop (or the WSL 2 VM) comfortably more than that.
  - **The license wasn't accepted for this container.** SQL Server's log says the license (EULA)
    must be accepted. That happens when a raw `docker compose up` created or recreated `db` without
    `MSSQL_ACCEPT_EULA=Y` in its environment; run `./start.sh` (or `.\start.ps1`) instead, which asks.
  - **The `sa` password.** SQL Server rejects a `MSSQL_SA_PASSWORD` that doesn't meet its
    complexity rules, and its log says so. It also sets the password only the first time it
    initializes its volume, so changing `MSSQL_SA_PASSWORD` in `.env` later makes the kit's logins
    fail. In either case, fix the value in `.env`, run `./reset.sh` (which deletes the kit's data),
    and start again.

## Token requests return HTTP 429

Configuration Service rate-limits its `/connect/*` token routes (8.1.0 defaults: 120 requests per
source per window, 30 per client, 60-second window). Ed-Fi API v8 proxies clients' token requests to
Configuration Service, so they may all count against one source. If many clients or frequent token
refreshes get 429, raise `CONFIGURATION_SERVICE_CONNECT_RATE_LIMIT_SOURCE_PERMIT_LIMIT` (and, if one
client is the problem, `..._CLIENT_PERMIT_LIMIT`) in `.env`, then `./start.sh` to recreate the `config`
container. Also reuse tokens until they expire instead of requesting one per call. This is separate
from the NGINX `RATE_LIMIT_*` settings, which limit API requests.

## Volume reset

Use `./reset.sh` / `.ps1` to return to a clean state -- for a corrupted environment, or because you
want to switch templates (see below). It requires `--force`/`-Force` or an interactive "yes"
confirmation; without either, it changes nothing and exits non-zero:

```bash
./reset.sh            # prompts for confirmation, shows exactly what will be removed
./reset.sh --force     # skips the prompt (for scripts and CI)
./reset.sh --force --start   # reset, then start again immediately
./reset.sh --force --start --accept-sql-server-eula   # the same on SQL Server, with no terminal
```

Reset also changes nothing, even with `--force`, unless the project name is written out in full, as in
`KIT_PROJECT_NAME=edfi-pilot-second`. It refuses a name that is empty or uses a variable, because what is
left of it can be another copy of the kit on the same host: with `KIT_PROJECT_NAME=edfi-pilot$SUFFIX` and no
value in `SUFFIX`, Compose resolves `edfi-pilot`. It refuses even if the variable has a value. Write the
full name in `.env`, without a `$`, or name the project for one run:

```bash
KIT_PROJECT_NAME=edfi-pilot-second ./reset.sh
```

```powershell
$env:KIT_PROJECT_NAME = 'edfi-pilot-second'; ./reset.ps1; Remove-Item Env:KIT_PROJECT_NAME
```

Use the name that the kit was started with. `docker compose ls -a` lists the projects on this host. If
`.env` sets `COMPOSE_PROJECT_NAME`, Compose uses that one instead, so write it out in full too, or remove
it.

If the full name is already in `.env`, something in your shell replaces it: an empty `KIT_PROJECT_NAME` or
`COMPOSE_PROJECT_NAME`, or `COMPOSE_DISABLE_ENV_FILE` or `COMPOSE_ENV_FILES`, which keep Compose from reading
`.env`. Remove it with `unset NAME`, or `Remove-Item Env:NAME` in PowerShell, where `$env:NAME = ''` can leave
the variable empty instead of removing it.

With `--start`, reset first makes some of start's checks on the configuration, and stops before
deleting anything if one fails. It refuses a `DATABASE_ENGINE` that is exported (or, in PowerShell,
set in the session) but empty, an `HTTPS_PORT` that `PUBLIC_ORIGIN` doesn't match, and two of the kit's
ports set to the same number on the same address (see [Port conflicts](#port-conflicts)), all as Compose
resolves them, exported values included. On SQL Server it also checks the SQL Server settings, and with
no terminal attached it needs `--accept-sql-server-eula` (PowerShell: `-AcceptSqlServerEula`), which it
passes on to start. That option is accepted only together with `--start`. Start's other checks, such as
a port another program holds or a pre-18 `POSTGRES_IMAGE`, still run only after the reset, when start
runs.

It removes the database volume (PostgreSQL's or SQL Server's), the ApiSchema volume, the Data
Standard download cache, PGAdmin's data volume, and every file under `.runtime/` except `.gitkeep`
(so the bootstrap credential and any credentials you provisioned with `new-credential` stop
working). It keeps `.env` and the TLS certificate -- only data, not configuration, is destroyed.
Reset is also how you switch between PostgreSQL and SQL Server.

## Switching templates

`DATABASE_TEMPLATE` (`minimal` or `populated`) only takes effect the **first** time a database is
initialized. If you change it in `.env` -- or run `./start.sh --template populated` -- against a
database that was already initialized with the other template, nothing reloads. The template
loader detects the mismatch and logs:

```text
WARNING: this database was initialized with DATABASE_TEMPLATE='<old>', but .env now sets
DATABASE_TEMPLATE='<new>'. Changing the template on an existing database requires a reset: run
'docker compose down -v' and start again. Leaving the database as it is.
```

To actually switch, reset first:

```bash
./reset.sh --force --start
```

(`start` will pick up whatever `DATABASE_TEMPLATE` is currently set to in `.env`, or pass
`--template` again to be explicit.)

## Bootstrapping failures

Bootstrapping (the bootstrap credential and the baseline education organization hierarchy) runs as
part of `start`, and fails startup with a message naming the specific step that failed rather than
reporting success with a partially prepared environment. The step names you'll see in
`docker compose logs init-bootstrap` (each wrapped in `[brackets]`) are, in order:
`validate-env`, `validate-baseline-file`, `cms-token`, `bootstrap-credential`, `credentials-file`,
`dms-token`, `baseline-records`, and `summary`. A failure naming:

- `validate-env` or `cms-token` usually points at a CS secret problem in `.env`, or CS not yet
  being reachable.
- `validate-baseline-file` means `bootstrap/baseline-edorgs.json` is missing or malformed -- this
  should only happen if the repository checkout itself is damaged.
- `baseline-records` names the specific education organization resource and natural key that failed,
  with the HTTP status and response body CS or Ed-Fi API v8 returned.

To retry bootstrapping on its own, without a destructive reset, once the underlying problem is
fixed:

```shell
# Bash
./bootstrap.sh

# PowerShell
.\bootstrap.ps1
```

This requires the stack to already be running (`./start.sh` first) -- otherwise it fails fast with
a message telling you to start the stack first. It runs only the bootstrap step and leaves every other
container as it is; to rerun the other initialization steps too, run `start` again.

## Updating an existing kit

What happens when you pull a newer version of this kit into a folder where it already runs:

- **Your `.env` is kept as it is.** Nothing rewrites it. `start` lists any variables that are new in
  `.env.example`, with their defaults (secret values aren't shown); add one to your `.env` only to
  change it.
- **Your data is kept.** Steps that run only when a database is first initialized, such as loading
  the template and seeding school years, don't run again.
- **When a kit version moves to new Ed-Fi API images,** your `.env` still pins the old ones. To move
  to the new ones, which deletes all of the kit's data:
  1. Reset: `./reset.sh` (or `.\reset.ps1`). It comes first, because `start` won't create a new
     `.env` while the old data exists.
  2. Delete `.env`, after noting any settings you changed (for example ports).
  3. Start, with the same `--database-engine` and `--template` options as before. It writes a fresh
     `.env` with new secrets. If a port you had changed is taken, start stops before running
     anything: set it in the new `.env` and repeat the same command, with its options.

**This version** (the SQL Server option, still on Ed-Fi API 8.1.0) keeps the same images, so your
`.env` and data keep working on PostgreSQL, and a running API needs no step. Before you use
`new-credential`, `smoke-test` or `bootstrap` again, run `start` once; it keeps your data. These
scripts use a local tools image that has a new name in this version. Until it is built,
`new-credential` and `smoke-test` stop with `has not been built yet: run start first`, and `bootstrap`
fails with Docker's `No such image`. (To build only that image: `docker compose build init-identity`.)

This version needs Docker Compose 2.22 or later, on PostgreSQL too; earlier versions of the kit accepted
2.20. Check `docker compose version` before you pull, and update Docker Desktop or the Compose plugin
if yours is older. Until you do, every script stops with `is too old`, including `stop` and `reset`.

Two things need a reset, which deletes all of the kit's data:

- **School years through 2050.** Kits set up before this version seeded school years only through
  2037. Reset and start again to get 1991-2050. Until you do, the smoke test fails its
  `school-year-2050` step and exits non-zero. That means only that the year is missing, not that the
  API is broken.
- **Using SQL Server.** Reset, then either delete `.env` and run `./start.sh --database-engine mssql`
  (PowerShell: `.\start.ps1 -DatabaseEngine mssql`) for a fresh `.env` with every new setting, or keep
  your `.env` and first copy into it the SQL Server section and the `SQLCMD_VERSION` and
  `SQLCMD_SHA256` lines from `.env.example`, with your own `MSSQL_SA_PASSWORD` (see
  [SQL Server](#sql-server) for the characters it can't contain). Without them, start (or the tools
  image build) stops and names what's missing.

## Upgrading from 8.1.0-beta1

There is no in-place upgrade. 8.1.0 renames the `.env` variables, changes every image pin, and
moves to PostgreSQL 18, which cannot read a PostgreSQL 16 data volume. Delete the old kit and start
over. This deletes all Ed-Fi API v8 and Configuration Service data in the kit.

1. **Delete `.env`.** It still pins beta1 images (including `DMS_IMAGE`) and uses the old `CMS_*`
   variable names, and `reset` keeps `.env`. Nothing in it is worth keeping: the reset below removes
   every volume, so regenerating the secrets is safe. If you had changed `KIT_PROJECT_NAME` or the
   ports, for example to run two copies of the kit, note them first.

   ```shell
   # Bash
   rm .env

   # PowerShell
   Remove-Item .env
   ```

2. **Reset.** This removes the containers and volumes of the kit in this folder. With no `.env`, `reset`
   finds them by the Compose file they were started from, this folder's `compose.yml`, and leaves other
   Compose projects alone; the next `start` creates your new `.env`:

   ```shell
   # Bash
   ./reset.sh --force

   # PowerShell
   .\reset.ps1 -Force
   ```

   If no container was started from this folder's `compose.yml` (you removed them, or moved or
   re-downloaded the kit), `reset` can't tell this kit's data from another copy's. It then changes
   nothing and shows how to name the project to delete. If it says `Nothing was deleted`, it found no
   data under that name: if you had changed `KIT_PROJECT_NAME`, your old data is still there under the
   other one.
3. **Delete `http/.env`** if you created one for the REST Client files. Copy `http/.env.example` again
   after the new stack is running.
4. **Continue with Setup.** Follow [Setup](../README.md#setup) from the start.
   Reset also replaced the credentials under `.runtime/`, so any you saved from there are invalid.

