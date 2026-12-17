# Updating the kit to a new Ed-Fi API release

A maintainer checklist for moving the kit to a new Ed-Fi API v8 release (for example, 8.1.0 to
8.1.1). Participants don't need this; they follow
[Updating an existing kit](../ed-fi-api-v8/docs/troubleshooting.md#updating-an-existing-kit).

Paths below are relative to `ed-fi-api-v8/` unless they start with `docs/` or `.github/`. Run the
commands from `ed-fi-api-v8/` in Bash (Git Bash works on Windows).

## 1. Check the release

Three pins move together, and all three must come from the same release:

| Pin | Where it's published |
| --- | --- |
| `DMS_IMAGE` (the Ed-Fi API) | Docker Hub, `edfialliance/ed-fi-api:<version>` |
| `CONFIGURATION_SERVICE_IMAGE` | Docker Hub, `edfialliance/ed-fi-api-configuration-service:<version>` |
| `SCHEMATOOLS_VERSION` | Ed-Fi Azure Artifacts feed, `EdFi.Api.SchemaTools` |

SchemaTools provisions the database schema the API runs against, so it must come from the same
release as the API image.

- **Wait for the published release.** Don't commit pre-release pins (`-alpha`, `-beta`, `pre`); you
  may test with a matching pre-release set locally, but never commit it.
- **Read the release's changelog** (`docs/changelog/<version>.md` in
  [Data-Management-Service](https://github.com/Ed-Fi-Alliance-OSS/Data-Management-Service)) for:
  - renamed or new settings, which `compose.core.yml` passes as environment variables;
  - changed defaults the kit restates, such as the Configuration Service `/connect/*` rate limit;
  - database requirements (PostgreSQL version, SQL Server version), which may need a new
    `POSTGRES_IMAGE` or `MSSQL_BASE_IMAGE`;
  - upgrade notes for existing data stores, and fixes that let you remove a README known limitation.

## 2. Resolve the pins

Replace `<version>` with the release, for example `8.1.1`.

- **Image digests** (the `Digest:` line, the multi-platform index):

  ```bash
  docker buildx imagetools inspect edfialliance/ed-fi-api:<version>
  docker buildx imagetools inspect edfialliance/ed-fi-api-configuration-service:<version>
  ```

  Pin each as `<repository>:<version>@sha256:<digest>`. CI checks that the running containers use
  exactly this reference.

- **SchemaTools package hash:**

  ```bash
  base=https://pkgs.dev.azure.com/ed-fi-alliance/Ed-Fi-Alliance-OSS/_packaging/EdFi/nuget/v3/flat2
  curl -fsSL "$base/edfi.api.schematools/<version>/edfi.api.schematools.<version>.nupkg" | sha256sum
  ```

- **`API_SCHEMA_SHA256`**, the hash of the Data Standard 5.2 `ApiSchema.json` inside the new API
  image. `init-api-schema` refuses to start if it doesn't match. Git Bash needs
  `MSYS_NO_PATHCONV=1`, or it rewrites the container path; it has no effect elsewhere:

  ```bash
  MSYS_NO_PATHCONV=1 docker run --rm --entrypoint sha256sum edfialliance/ed-fi-api:<version>@sha256:<digest> \
    /app/ApiSchema/Packages/EdFi.DataStandard52.ApiSchema/ApiSchema.json
  ```

- **The release's source commit**, from the SchemaTools package's `nuspec`. At that commit in
  Data-Management-Service, read two values the kit restates:
  - `$PinnedBulkLoadClientVersion` in `eng/Package-Management.psm1`. If it changed, update
    `BULKLOADCLIENT_VERSION` and `BULKLOADCLIENT_SHA256` the same way as SchemaTools (see
    [tools/README.md](../ed-fi-api-v8/tools/README.md#bumping-a-version));
  - the `EdFi.DataStandard52.ApiSchema` version in `src/Directory.Packages.props`, which the
    `API_SCHEMA_SHA256` comment in `.env.example` names.

  ```bash
  curl -fsSL "$base/edfi.api.schematools/<version>/edfi.api.schematools.<version>.nupkg" -o st.nupkg
  unzip -p st.nupkg '*.nuspec' | grep -o '<repository[^>]*>'
  ```

## 3. Change every place a pin or version lives

| File | What to change |
| --- | --- |
| `.env.example` | `DMS_IMAGE`, `CONFIGURATION_SERVICE_IMAGE`, `API_SCHEMA_SHA256` and its package-version comment, `SCHEMATOOLS_VERSION`, `SCHEMATOOLS_SHA256`, `BULKLOADCLIENT_*` if it changed, the "pinned at" comment, and the rate-limit comment if the defaults changed |
| `tools/Dockerfile` | The `SCHEMATOOLS_VERSION` default in **both** stages, and the `SCHEMATOOLS_SHA256` default; the same for `BULKLOADCLIENT_*` if it changed. Compose passes the `.env` values, so a stale default only breaks a standalone build, which is easy to miss |
| `tools/README.md` | The pins table (its date, the versions and their sources) and the package facts heading |
| `compose.core.yml` | Renamed or new settings from the changelog, and the rate-limit defaults and comments |
| `docs/troubleshooting.md` | The rate-limit defaults it quotes, and [Updating an existing kit](../ed-fi-api-v8/docs/troubleshooting.md#updating-an-existing-kit) (see step 4) |
| `README.md` | Known limitations the release fixes or adds, and the populated template figures (step 5) |

Then check that `.env.example` and `tools/Dockerfile` agree:

```bash
grep -E '^(ARG )?(SCHEMATOOLS|BULKLOADCLIENT)_(VERSION|SHA256)=' .env.example tools/Dockerfile
```

Each name must show the same value everywhere it appears.

## 4. Tell existing participants how to update

An existing `.env` is never rewritten, so a participant who pulls the new kit keeps the old image
pins, `API_SCHEMA_SHA256` and SchemaTools pins until they act. An initialized database also never
re-runs template seeding. Update
[Updating an existing kit](../ed-fi-api-v8/docs/troubleshooting.md#updating-an-existing-kit) for the
release. When the pins change, the steps are always these, in this order:

1. **Reset** (`./reset.sh` or `.\reset.ps1`). It comes first because `start` refuses to create a new
   `.env` while the old volumes exist. It deletes all of the kit's data.
2. **Delete `.env`**, after noting any settings you changed (for example ports).
3. **Start**, with the same `--database-engine` and `--template` options as before. It writes a fresh
   `.env` from the new `.env.example`, with newly generated secrets. If a port you had changed is
   taken, start stops before running anything: set it in the new `.env` and repeat the same command,
   with its options. Other settings you had changed can be set in `.env` afterwards, followed by another
   start.

This is the only supported upgrade: pilot environments are disposable, and keeping data would need
hand-edited pins, a database migration and re-seeding.

## 5. Verify

Use a fresh `.env` on your own checkout first (reset, delete `.env`, start), or the old pins survive
your resets.

- **Static checks:** `docker compose config -q`, plus shellcheck and PSScriptAnalyzer as CI runs them
  if any script changed.
- **Four local runs**, one stack at a time, each on clean volumes. Between them they cover both
  shells, both engines and both templates:

  | Run | Command |
  | --- | --- |
  | PostgreSQL minimal, Bash | `./reset.sh --force && ./start.sh --database-engine postgresql --template minimal && ./smoke-test.sh` |
  | PostgreSQL populated, PowerShell | `.\reset.ps1 -Force; .\start.ps1 -DatabaseEngine postgresql -Template populated; .\smoke-test.ps1` |
  | SQL Server minimal, PowerShell | `.\reset.ps1 -Force; .\start.ps1 -DatabaseEngine mssql -Template minimal; .\smoke-test.ps1`, then `.\new-credential.ps1` for each shape |
  | SQL Server populated, Bash | `./reset.sh --force && ./start.sh --database-engine mssql --template populated && ./smoke-test.sh` |

  In each run, while the stack is up, confirm the running images match the pins:
  `bash ../.github/scripts/assert-image-pins.sh .`
- **Populated figures:** time both populated starts and measure their database and volume sizes,
  then update [The populated template](../ed-fi-api-v8/README.md#the-populated-template) in the
  README for both engines.
- **Host checks:** run `QA-host-checks.sh` against a PostgreSQL stack before distribution.
- **CI:** the pull request runs the minimal template on both engines in both shells, and each job
  checks the running images against `.env.example`. Then run the populated template, which runs only
  on schedule or on demand (needs write access to the repository):

  ```bash
  gh workflow run kit-smoke.yml --ref <branch>
  ```

## 6. Release

The kit's GitHub releases are tagged with the Ed-Fi API version they pin (for example `8.1.0`).
After the pull request merges, tag the release and point participants to
[Updating an existing kit](../ed-fi-api-v8/docs/troubleshooting.md#updating-an-existing-kit).

## Pins with their own schedule

These don't follow Ed-Fi API releases. Bump them when they need it, with their own guide. An existing
`.env` keeps the old value of every one of them, so test a new pin with a fresh `.env`, as in step 5:

| Pin | Guide |
| --- | --- |
| `MSSQL_BASE_IMAGE` (SQL Server) | [sqlserver/README.md](../ed-fi-api-v8/sqlserver/README.md#bumping-mssql_base_image) |
| `DOTNET_SDK_IMAGE`, `DOTNET_RUNTIME_IMAGE`, `SQLCMD_*` | [tools/README.md](../ed-fi-api-v8/tools/README.md#bumping-a-version) |
| `PGADMIN_IMAGE` | [pgadmin/README.md](../ed-fi-api-v8/pgadmin/README.md#image-pin-resolved-2026-09-28) |
| `POSTGRES_IMAGE`, `NGINX_IMAGE` | Resolve the new tag's digest with `docker buildx imagetools inspect` |
| `DATA_STANDARD_*` | Only when the kit moves to another Data Standard version |
