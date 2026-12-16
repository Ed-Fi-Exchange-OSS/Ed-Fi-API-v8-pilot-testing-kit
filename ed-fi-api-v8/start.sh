#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# Starts the Ed-Fi API v8 pilot kit. A thin wrapper around `docker compose up`; the actual
# initialization work happens in the one-shot containers under init/ (compose.init.yml). See
# scripts/lib.sh for the shared helpers this and its siblings (stop.sh, reset.sh, bootstrap.sh) use.

set -euo pipefail

# Git Bash on Windows otherwise rewrites container paths such as /init/... into Windows paths. scripts/lib.sh also sets this, so this line matters only if that ever changes.
export MSYS_NO_PATHCONV=1

# shellcheck disable=SC1007  # CDPATH= intentionally empty: stops `cd` resolving against CDPATH
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./scripts/lib.sh
. "$SCRIPT_DIR/scripts/lib.sh"

usage() {
    cat <<'EOF'
Usage: ./start.sh [--database-engine postgresql|mssql] [--template minimal|populated]
                  [--accept-sql-server-eula] [--help]

Starts the Ed-Fi API v8 pilot kit:
  1. Checks that Docker is running and Compose 2.22 or later is available.
  2. Creates .env from .env.example with freshly generated local secrets, if .env doesn't exist yet
     (an existing .env is never modified except by the options below; missing variables are only
     reported).
  3. Reads the configuration the way Compose resolves it (.env plus exported variables), and stops,
     changing nothing, if the selected database engine doesn't match an existing database: switching
     between PostgreSQL and SQL Server needs ./reset.sh first.
  4. On SQL Server: stops if the project name is empty or uses a variable that is empty, not set or
     set below it in .env. Then checks that Docker runs on an amd64 host, then MSSQL_BASE_IMAGE,
     SQLCMD_VERSION, SQLCMD_SHA256, MSSQL_SA_PASSWORD and MSSQL_DB_NAME, and that no .env value has a
     '$' that should be written '$$'. Then asks you to accept the SQL Server license terms. It
     asks on every SQL Server start; the answer is never saved.
  5. Stops, naming the .env variables to change, if HTTPS_PORT, HTTP_PORT, or the database port
     (POSTGRES_PORT or MSSQL_PORT) is already in use on this host, or if two of them are the same
     port on the same address (PUBLIC_ORIGIN must carry the same port as HTTPS_PORT).
  6. Generates a local, self-signed TLS certificate under ssl/, if one doesn't exist yet.
  7. Creates .runtime/ and the NGINX log directory, if needed.
  8. Runs `docker compose up -d --build --wait`. On SQL Server this builds the database image on this
     machine from sqlserver/Dockerfile; it is never published.

Options:
  --database-engine postgresql|mssql
                                 Set DATABASE_ENGINE in .env before starting. Switching engines on an
                                 existing database requires ./reset.sh first (start refuses otherwise).
  --template minimal|populated  Set DATABASE_TEMPLATE in .env before starting. Only takes effect on
                                 a database that has not been initialized yet -- changing it on an
                                 existing database requires ./reset.sh (see ./reset.sh --help).
  --accept-sql-server-eula      Accept the SQL Server license terms without being asked (needed when
                                 no terminal is attached, for example in CI). Not saved anywhere.
  --help                        Show this help and exit.

Exported DATABASE_ENGINE, DATABASE_TEMPLATE and other .env variables override .env, as they do for
docker compose itself.

On success, prints the kit's URLs, the database engine, the template actually in use, and the
bootstrap credentials file path. On failure, shows Compose's own error, names the service(s) that
failed, shows their recent logs, prints the exact `docker compose logs <service>` command, and exits
non-zero. Running ./start.sh again against an already-running stack exits 0 and makes no changes.
EOF
}

# An option given with an empty value is refused below, as start.ps1 refuses it, so "given" is tracked
# apart from the value. After that check, an empty value means the option was left out.
engine=""
engine_given=false
template=""
template_given=false
accept_eula=false
while [ $# -gt 0 ]; do
    case "$1" in
        --database-engine)
            [ $# -ge 2 ] || {
                usage >&2
                kit_die "--database-engine requires a value (postgresql or mssql)"
            }
            engine="$2"
            engine_given=true
            shift 2
            ;;
        --database-engine=*)
            engine="${1#*=}"
            engine_given=true
            shift
            ;;
        --template)
            [ $# -ge 2 ] || {
                usage >&2
                kit_die "--template requires a value (minimal or populated)"
            }
            template="$2"
            template_given=true
            shift 2
            ;;
        --template=*)
            template="${1#*=}"
            template_given=true
            shift
            ;;
        --accept-sql-server-eula)
            accept_eula=true
            shift
            ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            usage >&2
            kit_die "unknown argument: $1"
            ;;
    esac
done

if [ "$engine_given" = true ] && [ "$engine" != "postgresql" ] && [ "$engine" != "mssql" ]; then
    usage >&2
    kit_die "--database-engine must be 'postgresql' or 'mssql', got '$engine'"
fi
if [ "$template_given" = true ] && [ "$template" != "minimal" ] && [ "$template" != "populated" ]; then
    usage >&2
    kit_die "--template must be 'minimal' or 'populated', got '$template'"
fi

kit_require_docker
kit_require_compose

# DMS-1740 decision 9: everything below is checked against the model Compose resolves under the
# exact environment `up` will get, and `up` is then pinned to it.

# 1. Checks on the process environment, which is exact, before anything reads a model or writes.
kit_check_exported_options "$engine" "$template"

option_values=()
[ -z "$engine" ] || option_values+=("DATABASE_ENGINE=$engine")
[ -z "$template" ] || option_values+=("DATABASE_TEMPLATE=$template")

# The options reach .env only in step 6, so that a refused start never changes an existing .env. If anything
# stops this script before then, a plain ./start.sh would use .env's engine and template instead (on a fresh
# .env, PostgreSQL and minimal), so the last line printed is the command to repeat.
start_hint="./start.sh"
[ -z "$engine" ] || start_hint="$start_hint --database-engine $engine"
[ -z "$template" ] || start_hint="$start_hint --template $template"
[ "$accept_eula" = false ] || start_hint="$start_hint --accept-sql-server-eula"
warn_options_not_saved() {
    kit_warn "start stopped before saving your options in .env. To use them, repeat them: $start_hint"
}
[ ${#option_values[@]} -eq 0 ] || trap warn_options_not_saved EXIT

# 2. A fresh checkout gets its .env. Its guard against existing volumes reads the model with the
#    options, so a SQL Server first start needs only SQL Server's settings. Then check that each
#    option can be written, so nothing is asked before a write that would be refused.
kit_ensure_env ${option_values[@]+"${option_values[@]}"}
[ -z "$engine" ] || kit_env_check_settable DATABASE_ENGINE
[ -z "$template" ] || kit_env_check_settable DATABASE_TEMPLATE

# 3. The candidate model (the options, nothing else added) says whether this is a SQL Server start.
#    A switch of an initialized stack is sent to reset before anything is asked.
kit_compose_model ${option_values[@]+"${option_values[@]}"}
candidate_engine="$KIT_MODEL_ENGINE"
if [ "$candidate_engine" = mssql ]; then
    kit_check_project_resolved ${option_values[@]+"${option_values[@]}"}
fi
kit_check_engine_volumes "$KIT_MODEL_PROJECT" "$KIT_MODEL_ENGINE" "$start_hint"

# 4. SQL Server: required values, then the license (DMS-1740 decision 11). The answer only decides
#    whether MSSQL_ACCEPT_EULA=Y goes into the launch environment below; it is never written to .env.
launch_values=(${option_values[@]+"${option_values[@]}"})
if [ "$candidate_engine" = mssql ]; then
    kit_check_mssql_required
    kit_accept_sql_server_license "$accept_eula"
    launch_values+=("MSSQL_ACCEPT_EULA=Y")
fi

# 5. The launch model: exactly what `up` will resolve. Every check through kit_check_ports reads it
#    (kit_check_mssql_required, kit_check_db_volume, kit_check_public_origin, kit_check_ports_distinct
#    and kit_check_ports take their values from it), so no model is read again before they run.
kit_compose_model ${launch_values[@]+"${launch_values[@]}"}
if [ "$KIT_MODEL_ENGINE" != "$candidate_engine" ]; then
    kit_die "The database engine depends on accepting the SQL Server license: Compose resolves" \
        "$candidate_engine without it and $KIT_MODEL_ENGINE with it. Check DATABASE_ENGINE in .env" \
        "(it should not use MSSQL_ACCEPT_EULA). Nothing was started."
fi
launch_project="$KIT_MODEL_PROJECT"
launch_engine="$KIT_MODEL_ENGINE"
launch_template="$KIT_MODEL_TEMPLATE"
# The printed URLs come from this model too: step 6 re-reads it and overwrites KIT_MODEL_*.
launch_origin="$KIT_MODEL_PUBLIC_ORIGIN"
launch_dms_base="$KIT_MODEL_DMS_PATH_BASE"
launch_cs_base="$KIT_MODEL_CS_PATH_BASE"
kit_check_engine_volumes "$launch_project" "$launch_engine" "$start_hint"
if [ "$launch_engine" = mssql ]; then
    kit_check_mssql_required
else
    kit_check_db_volume
fi
kit_check_public_origin
kit_check_ports_distinct
kit_check_ports

# 6. Write the options, then re-read the model with no per-call values and without any
#    MSSQL_ACCEPT_EULA: what the other wrappers and raw `docker compose` will resolve, in any shell,
#    must be what `up` gets, so the license acceptance can't change the project, engine or template.
if [ -n "$engine" ]; then
    previous=$(kit_env_get DATABASE_ENGINE "postgresql")
    kit_env_set DATABASE_ENGINE "$engine"
    [ "$previous" = "$engine" ] || kit_log "DATABASE_ENGINE set to '$engine' in .env."
fi
if [ -n "$template" ]; then
    previous=$(kit_env_get DATABASE_TEMPLATE "minimal")
    kit_env_set DATABASE_TEMPLATE "$template"
    if [ "$previous" != "$template" ]; then
        kit_log "DATABASE_TEMPLATE set to '$template' in .env."
        kit_log "This only affects a database that has not been initialized yet: if one already"
        kit_log "exists with a different template, init-template will warn and skip instead of"
        kit_log "reloading. Run './reset.sh --start' to switch templates on existing data."
    fi
fi
trap - EXIT
kit_compose_model -MSSQL_ACCEPT_EULA
if [ "$KIT_MODEL_PROJECT" != "$launch_project" ] || [ "$KIT_MODEL_ENGINE" != "$launch_engine" ] ||
    [ "$KIT_MODEL_TEMPLATE" != "$launch_template" ]; then
    kit_die "Without this start's own values, Compose resolves project '$KIT_MODEL_PROJECT', engine" \
        "'$KIT_MODEL_ENGINE', template '$KIT_MODEL_TEMPLATE'; this start would use project" \
        "'$launch_project', engine '$launch_engine', template '$launch_template'. Later commands" \
        "(stop, reset, smoke-test, docker compose) would act on a different stack. Check .env for a" \
        "later line or an exported variable overriding them, or a value that depends on" \
        "MSSQL_ACCEPT_EULA. Nothing was started."
fi

kit_ensure_certs
kit_ensure_dirs

kit_log "Starting the stack (docker compose up -d --build --wait)."
kit_log "This can take a few minutes on first run: image pulls, the tools image build, schema"
kit_log "provisioning, and the template load all happen before this command returns."
if [ "$launch_engine" = mssql ]; then
    kit_log "The SQL Server database image is built on this machine from sqlserver/Dockerfile; it is"
    kit_log "never published. Don't push it to any registry."
fi
if [ "$launch_template" = "populated" ]; then
    kit_log "To watch the sample data load, run this from the kit folder in another terminal:"
    kit_log "  docker compose logs -f init-template"
fi

# Compose's own `--wait` error (for example "container ... has no healthcheck configured") is often
# the only statement of what went wrong, so its output is captured, as well as streamed, for the
# failure report.
up_log=$(mktemp "${TMPDIR:-/tmp}/kit-up.XXXXXX")
trap 'rm -f "$up_log"' EXIT

# 7. `up`, pinned to the checked project, with exactly the launch model's per-call values.
# BUILDX_NO_DEFAULT_ATTESTATIONS: by default every build, even a fully cached one, attaches a new attestation
# to the image, which changes its id. Some Compose versions (2.22 and 5.1.3, for example) then recreate the
# containers of every locally built image on each rerun, including the running SQL Server database
# (FR-LIFE-4).
if ! (
    [ ${#launch_values[@]} -eq 0 ] || export "${launch_values[@]}"
    export BUILDX_NO_DEFAULT_ATTESTATIONS=1
    kit_compose_tee "$up_log" -p "$launch_project" up -d --build --wait
); then
    kit_show_up_failure "$up_log"
    exit 1
fi

kit_log ""
kit_log "Ed-Fi API v8 pilot kit is up."
kit_log ""
kit_print_urls "$launch_engine" "$launch_origin" "$launch_dms_base" "$launch_cs_base"
kit_log ""
kit_log "Database engine: $launch_engine"
kit_log "Template in use: $(kit_current_template "$launch_project" "$launch_engine" "$launch_template")"
kit_log ""
kit_log "Bootstrap (admin) credentials: $KIT_DIR/.runtime/bootstrap-credentials.json"
kit_log "This is an administrative credential for local testing only -- it is not representative of"
kit_log "a production integration client."
kit_log ""
kit_log "Next steps:"
kit_log "  - Create a scoped credential: ./new-credential.sh --shape sis --name <your-name>"
kit_log "  - Run the smoke test:         ./smoke-test.sh"
