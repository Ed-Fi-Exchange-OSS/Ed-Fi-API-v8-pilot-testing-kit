#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# FR-LIFE-6: the kit's explicit, clearly labelled destructive reset. Removes every
# persisted volume and the runtime credential files, then optionally starts the kit again fresh --
# the supported way to switch DATABASE_TEMPLATE (FR-TMPL-5) or recover from a corrupted environment
# (NFR-REL-5). Keeps .env and the TLS certificate: only data, not configuration, is destroyed.

set -euo pipefail

export MSYS_NO_PATHCONV=1

# shellcheck disable=SC1007  # CDPATH= intentionally empty: stops `cd` resolving against CDPATH
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=./scripts/lib.sh
. "$SCRIPT_DIR/scripts/lib.sh"

usage() {
    cat <<'EOF'
Usage: ./reset.sh [--force] [--start [--accept-sql-server-eula]] [--help]

DESTRUCTIVE. Removes every persisted volume of the kit's Compose project -- the database of either
engine (PostgreSQL's and SQL Server's), the ApiSchema volume, the Data Standard download cache, and
pgAdmin's data -- and every file under .runtime/ except .runtime/.gitkeep: the bootstrap credentials
and any provisioned integration credentials become invalid. .env and the TLS certificate
(ssl/server.crt, ssl/server.key) are kept. This is also the way to switch DATABASE_ENGINE.

If .env is missing, the project is the one whose containers were started from this folder's compose.yml,
and the next start creates a new .env. If that doesn't settle it, reset changes nothing, even with
--force, and asks for the name in KIT_PROJECT_NAME: the default project may belong to another copy of
the kit. If there is nothing to delete, it says so, changes nothing, and exits with 0.

The project is the one Compose resolves from .env and exported variables (KIT_PROJECT_NAME,
COMPOSE_PROJECT_NAME). Runs: docker compose -p <project> down -v --remove-orphans, then
docker volume rm for any database or pgAdmin volume of that project still left (the other engine's).
The name must be written out in full in .env, or in this shell. If it is empty or uses a variable, reset
changes nothing, even with --force: a shortened name can be another copy of the kit. To name the project
for one run: KIT_PROJECT_NAME=<name> ./reset.sh

Options:
  --force   Skip the interactive confirmation (for scripts and CI).
  --start   After resetting, run ./start.sh.
  --accept-sql-server-eula
            With --start only: passed on to ./start.sh, which then accepts the SQL Server license
            terms without asking (needed on SQL Server when no terminal is attached). Not saved.
  --help    Show this help and exit.

Without --force, this prompts for confirmation and shows exactly what will be removed. Answering
anything other than "yes" -- or running without --force with no terminal attached to ask --
changes nothing and exits non-zero.

With --start, it first makes these checks, which ./start.sh would also make, and stops before
anything is deleted if one fails:
  - DATABASE_ENGINE must not be exported but empty in this shell;
  - HTTPS_PORT and PUBLIC_ORIGIN, as Compose resolves them (.env plus exported values), must
    agree: PUBLIC_ORIGIN carries HTTPS_PORT's port (none, or :443, for 443);
  - HTTPS_PORT, HTTP_PORT and the database port (POSTGRES_PORT or MSSQL_PORT) must not be the same
    port on the same address;
  - on SQL Server (DATABASE_ENGINE=mssql), Docker must run on an amd64 host;
    MSSQL_BASE_IMAGE, SQLCMD_VERSION, SQLCMD_SHA256 and MSSQL_SA_PASSWORD must be set,
    the password usable (plain ASCII) and within SQL Server's rules, and MSSQL_DB_NAME 1-123
    letters, digits or underscores and not a name SQL Server reserves; no .env value may have
    a '$' that should be written '$$'; and with no terminal attached to ask about the SQL
    Server license, --accept-sql-server-eula is needed.
Without --start, none of that applies.
EOF
}

# start_if_asked -- with --start, hands over to ./start.sh and doesn't return.
start_if_asked() {
    [ "$start_after" = true ] || return 0
    kit_log ""
    kit_log "Starting the stack again (--start)..."
    if [ "$accept_eula" = true ]; then
        exec "$SCRIPT_DIR/start.sh" --accept-sql-server-eula
    fi
    exec "$SCRIPT_DIR/start.sh"
}

force=false
start_after=false
accept_eula=false
for arg in "$@"; do
    case "$arg" in
        --force | -Force) force=true ;;
        --start) start_after=true ;;
        --accept-sql-server-eula) accept_eula=true ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            usage >&2
            kit_die "unknown argument: $arg"
            ;;
    esac
done
# Acceptance belongs to a start; a reset alone never involves the license.
if [ "$accept_eula" = true ] && [ "$start_after" != true ]; then
    kit_die "--accept-sql-server-eula applies only with --start (it is passed on to ./start.sh)." \
        "Nothing was changed."
fi

kit_require_docker
kit_require_compose
# Compose needs every .env variable even to tear down. A missing .env (e.g. one just deleted to upgrade from
# beta1) isn't created here: kit_ensure_env refuses to while the volumes this script deletes exist. Instead
# .env.example stands in for it, as in kit_compose_model (Compose honors --env-file only when ./.env is
# missing), and the next start creates .env. It stands in for the settings only: its project name can be
# another kit's on this host, so kit_find_project_without_env decides the project, below.
env_args=()
kept="Kept: .env and the TLS certificate (ssl/server.crt, ssl/server.key)."
if [ -f "$KIT_DIR/.env" ]; then
    kit_ensure_env
else
    env_args=(--env-file .env.example)
    kept="Kept: the TLS certificate (ssl/server.crt, ssl/server.key)."
fi

# With --start, an exported but empty DATABASE_ENGINE makes Compose resolve postgresql whatever .env
# says, and the ./start.sh run below refuses it: so refuse it here, with start's own check, before
# anything is deleted.
if [ "$start_after" = true ]; then
    kit_check_exported_options "" ""
fi

# The project, resolved once from Compose's model (DMS-1740 decision 9) and used for the
# confirmation, `down` and the volume removal alike, so the name shown is the project deleted. The
# engine from the same model is the one the --start run of ./start.sh will resolve.
if [ -f "$KIT_DIR/.env" ]; then
    kit_compose_model
    kit_check_project_resolved
    project="$KIT_MODEL_PROJECT"
else
    kit_find_project_without_env
    project="$KIT_FOUND_PROJECT"
    if [ "$start_after" = true ] && [ "$project" != "$KIT_DEFAULT_PROJECT" ]; then
        kit_die "--start would create a .env for Compose project '$KIT_DEFAULT_PROJECT', not for" \
            "'$project'. Run reset without --start, then create .env from .env.example with" \
            "KIT_PROJECT_NAME=$project, and start. Nothing was changed."
    fi
fi

# With --start, what start would refuse on configuration alone is refused here, before anything is
# deleted, with start's own checks on this model: on SQL Server, the SQL Server settings and the
# license gate when no terminal can answer it (the same [ -t 0 ] test kit_accept_sql_server_license
# makes; with a terminal, start asks); on either engine, HTTPS_PORT against PUBLIC_ORIGIN, and
# the kit's ports against each other.
if [ "$start_after" = true ]; then
    kit_log "--start: checking what ./start.sh needs before deleting anything."
    if [ "$KIT_MODEL_ENGINE" = mssql ]; then
        kit_check_mssql_required
        if [ "$accept_eula" != true ] && [ ! -t 0 ]; then
            kit_die "--start would run ./start.sh on SQL Server, which needs you to accept the SQL" \
                "Server license terms, and there is no terminal to ask. Read them at" \
                "$KIT_SQL_SERVER_LICENSE_URL and re-run with --start --accept-sql-server-eula to" \
                "accept. Nothing was changed."
        fi
    fi
    kit_check_public_origin
    kit_check_ports_distinct
fi

# Without .env the project can be the wrong one, so an empty project isn't reported as a reset: the kit's data
# may still be there under another name. .runtime/ is kept too, as its credentials may belong to that data.
# Not an error, so that reset, then start, works in a fresh checkout.
if [ ! -f "$KIT_DIR/.env" ]; then
    if ! kit_project_exists "$project"; then
        kit_log "Nothing was deleted: there is no .env, and Compose project '$project' has no containers"
        kit_log "or volumes. If this kit had another KIT_PROJECT_NAME, its data is still there: find the"
        kit_log "name with 'docker volume ls' (<name>_db-data or <name>_mssql-data), then run:"
        kit_log "  KIT_PROJECT_NAME=<name> ./reset.sh"
        start_if_asked
        exit 0
    fi
    kit_log "No .env found: resetting Compose project '$project'. ./start.sh creates a new .env."
fi

if [ "$force" != true ]; then
    if [ ! -t 0 ]; then
        kit_die "no terminal attached to confirm. Re-run with --force to reset non-interactively."
    fi
    cat <<EOF
This permanently deletes, for Compose project '$project':
  - the database volume of either engine (PostgreSQL's db-data, SQL Server's mssql-data): all
    Ed-Fi API v8 and CS data, including anything bootstrapped or written since the last reset
  - the ApiSchema volume
  - the Data Standard download cache
  - pgAdmin's data volume
  - every file under $KIT_DIR/.runtime/ except .gitkeep -- the bootstrap credentials and any
    provisioned integration credentials in .runtime/credentials/ become invalid

$kept

Runs: docker compose -p $project down -v --remove-orphans, then docker volume rm for any database
or pgAdmin volume of that project still left.
EOF
    printf 'Type "yes" to continue: '
    read -r confirm
    if [ "$confirm" != "yes" ]; then
        kit_log "Not confirmed. Nothing was changed."
        exit 1
    fi
fi

kit_compose_quiet ${env_args[@]+"${env_args[@]}"} -p "$project" down -v --remove-orphans
# `down -v` removes only volumes a selected service mounts, so the other engine's are removed here.
kit_remove_engine_volumes "$project"

if [ -d "$KIT_DIR/.runtime" ]; then
    find "$KIT_DIR/.runtime" -mindepth 1 ! -name '.gitkeep' -exec rm -rf {} +
fi

kit_log ""
kit_log "Reset complete. $kept"

start_if_asked
