#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# Entrypoint of the kit's SQL Server image (sqlserver/Dockerfile). On every start it:
#   1. checks MSSQL_DB_NAME and MSSQL_SA_PASSWORD;
#   2. starts a bounded background job that waits for SQL Server, creates MSSQL_DB_NAME if it is
#      missing, and turns on READ_COMMITTED_SNAPSHOT and ALLOW_SNAPSHOT_ISOLATION where they are off,
#      retrying until the database is ONLINE with both on or INIT_WAIT_SECONDS pass;
#   3. execs sqlservr as PID 1, so `docker stop` shuts SQL Server down cleanly.
# Every step is idempotent, so a restart part-way through initialization finishes the job. The
# healthcheck in compose.db-mssql.yml passes only once the database is ONLINE with both settings on;
# if the job fails, it logs why and the container stays unhealthy.
#
# The sa password reaches sqlcmd only through SQLCMDPASSWORD, never its arguments. ACCEPT_EULA is
# left to sqlservr, which refuses to start without ACCEPT_EULA=Y and says so in the log.

set -euo pipefail

readonly SQLCMD=/opt/mssql-tools18/bin/sqlcmd
readonly SQLSERVR=/opt/mssql/bin/sqlservr
# How long the background job keeps trying, from the start of the container. The healthcheck in
# compose.db-mssql.yml must allow longer than this; change the two together.
readonly INIT_WAIT_SECONDS=300

log() {
    printf '[kit-sqlserver] %s\n' "$*"
}

die() {
    printf '[kit-sqlserver] ERROR: %s\n' "$*" >&2
    exit 1
}

db_name=${MSSQL_DB_NAME:-}
# The same rule as start's: _kit_mssql_db_name_valid in scripts/lib.sh explains the length and the names.
reserved='^(master|model|msdb|tempdb|mssqlsystemresource|con|prn|aux|nul|com[1-9]|lpt[1-9])$'
if [[ ! $db_name =~ ^[A-Za-z0-9_]{1,123}$ || ${db_name,,} =~ $reserved ]]; then
    die "MSSQL_DB_NAME '${db_name}' must be 1-123 letters, digits, or underscores, and not a name SQL" \
        "Server reserves, such as master or model. Set it in .env."
fi
if [[ -z ${MSSQL_SA_PASSWORD:-} ]]; then
    die "MSSQL_SA_PASSWORD is empty. Set it in .env; ./start.sh (or .\\start.ps1) checks it before starting."
fi

# Runs sqlcmd as sa against the local server. -b: a T-SQL error is a nonzero exit; -h -1 -W: bare
# values; -l: login timeout in seconds.
sql() {
    SQLCMDPASSWORD=$MSSQL_SA_PASSWORD "$SQLCMD" -C -S 127.0.0.1 -U sa -b -h -1 -W -l 5 "$@"
}

# Prints one value from sys.databases for the kit's database, or nothing if it doesn't exist.
db_property() {
    sql -Q "SET NOCOUNT ON; SELECT $1 FROM sys.databases WHERE name = N'${db_name}';"
}

# The state the last check_online call logged, so a retry loop logs each state once.
last_state=

# Returns nonzero unless the kit's database is ONLINE, logging its state when it changes.
check_online() {
    local state
    state=$(db_property "state_desc") || return 1
    [[ $state == ONLINE ]] && return 0
    if [[ $state != "$last_state" ]]; then
        log "database ${db_name} is ${state:-missing}, not ONLINE"
        last_state=$state
    fi
    return 1
}

# One pass over the database settings. Each step returns nonzero on failure instead of relying on
# set -e, which bash ignores inside a function called from an if or until list.
apply_settings() {
    local value

    value=$(db_property "COUNT(*)") || return 1
    if [[ $value == 0 ]]; then
        log "creating database ${db_name}"
        sql -Q "CREATE DATABASE [${db_name}];" || return 1
    fi

    # ALTER DATABASE needs the database ONLINE; an OFFLINE one also reads as having both settings off.
    check_online || return 1

    value=$(db_property "is_read_committed_snapshot_on") || return 1
    if [[ $value != 1 ]]; then
        log "turning on READ_COMMITTED_SNAPSHOT for ${db_name}"
        sql -Q "ALTER DATABASE [${db_name}] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;" \
            || return 1
    fi

    value=$(db_property "snapshot_isolation_state") || return 1
    if [[ $value != 1 ]]; then
        log "turning on ALLOW_SNAPSHOT_ISOLATION for ${db_name}"
        sql -Q "ALTER DATABASE [${db_name}] SET ALLOW_SNAPSHOT_ISOLATION ON;" || return 1
    fi

    # The healthcheck's full condition: still ONLINE after the changes.
    check_online
}

# Waits for SQL Server, then retries apply_settings until it succeeds or INIT_WAIT_SECONDS pass. A
# retry rides out transient states: right after a restart an existing database can read ONLINE and
# then RECOVERING while SQL Server starts it, and ALTER DATABASE fails until recovery ends.
initialize() {
    local deadline=$((SECONDS + INIT_WAIT_SECONDS)) value

    # Ready means the system databases (master, tempdb, model, msdb) are ONLINE: SQL Server accepts
    # logins before model has recovered, and CREATE DATABASE copies model.
    log "waiting for SQL Server to be ready (up to ${INIT_WAIT_SECONDS}s)"
    until value=$(sql -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases
                          WHERE database_id <= 4 AND state_desc <> N'ONLINE';" 2>/dev/null) &&
        [[ $value == 0 ]]; do
        if ((SECONDS >= deadline)); then
            log "ERROR: SQL Server was not ready within ${INIT_WAIT_SECONDS}s; see its log above"
            return 1
        fi
        sleep 2
    done
    log "SQL Server is ready"

    local retrying=false
    until apply_settings; do
        if ((SECONDS >= deadline)); then
            log "ERROR: database ${db_name} was not ready within ${INIT_WAIT_SECONDS}s; see the errors above"
            return 1
        fi
        if [[ $retrying == false ]]; then
            log "retrying every 5s for up to $((deadline - SECONDS))s more"
            retrying=true
        fi
        sleep 5
    done
    log "database ${db_name} is ready (ONLINE, READ_COMMITTED_SNAPSHOT ON, ALLOW_SNAPSHOT_ISOLATION ON)"
}

# The base image's launch_sqlservr.sh runs this check first; it only logs the user and file owner.
if [[ -x /opt/mssql/bin/permissions_check.sh ]]; then
    /opt/mssql/bin/permissions_check.sh
fi

# The job runs inside a foreground subshell that exits at once, so the job's parent becomes PID 1
# (Docker's init, `init: true` in compose.db-mssql.yml), which reaps it when it finishes. Started
# directly, its parent would be sqlservr, which leaves it as a zombie.
(
    (
        if ! initialize; then
            log "ERROR: initialization of database ${db_name} failed; the container stays unhealthy." \
                "Fix the cause above, then restart it: docker compose restart db"
        fi
    ) &
)

exec "$SQLSERVR"
