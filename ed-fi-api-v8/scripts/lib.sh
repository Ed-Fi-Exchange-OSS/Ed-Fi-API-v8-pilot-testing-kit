#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# Shared Bash helpers for the lifecycle scripts (start.sh, stop.sh, reset.sh, bootstrap.sh)
# and available to any later host wrapper that wants them. Source it, don't execute it:
#   . "$(dirname -- "${BASH_SOURCE[0]}")/scripts/lib.sh"
# This file requires Bash (arrays, ${BASH_SOURCE[0]}); the one-shot container scripts under
# ed-fi-api-v8/init/ are separate and stay POSIX sh (see init/lib.sh).
#
# Public API (everything else here is a private helper, prefixed with an underscore):
#   KIT_DIR                          absolute path of ed-fi-api-v8/, computed from this file's own
#                                     location -- independent of the caller's working directory
#   kit_log / kit_warn / kit_die     stdout / stderr(WARNING) / stderr(ERROR)+exit 1
#   kit_require_docker                docker on PATH and the daemon reachable, else kit_die
#   kit_require_compose               Compose 2.22+ available, else kit_die
#   kit_compose <args...>            runs `docker compose <args...>` from KIT_DIR (never --env-file:
#                                     the included compose files read ./.env themselves)
#   kit_compose_quiet <args...>      same, without Compose's warnings, which can name part of a
#                                     password; progress, errors and the exit status are unchanged
#   kit_compose_stop                 `docker compose stop`, printing neither those warnings nor
#                                     Compose's message about an unreadable .env; kit_die on the latter.
#                                     Also stops the project's containers that the current
#                                     configuration doesn't include
#   kit_compose_tee <file> <args...> kit_compose, streaming stdout+stderr live while also copying them to
#                                     <file>; returns Compose's own exit status
#   kit_env_get <NAME> [default]     read a value from .env (or the default if unset/absent)
#   kit_env_has <NAME>               true if NAME= appears in .env
#   kit_env_set <NAME> <VALUE>       replace or append NAME=VALUE in .env, only where that is
#                                     unambiguous (kit_env_check_settable), else kit_die
#   kit_env_check_settable <NAME>    kit_die, changing nothing, unless kit_env_set could write NAME
#   kit_generate_secret <len> [full|safe]
#                                     a local secret of exactly <len> characters with at least one
#                                     lowercase, one uppercase, one digit, and one special character.
#                                     "safe" (default "full") drops ';' from the special-character
#                                     pool -- see the comment on _KIT_SPECIAL_SAFE below.
#   kit_compose_model [NAME=value...]
#                                     read Compose's resolved model (with the given per-call values)
#                                     into KIT_MODEL_PROJECT, KIT_MODEL_ENGINE, KIT_MODEL_TEMPLATE,
#                                     KIT_MODEL_DB_PORT, KIT_MODEL_DB_IMAGE, KIT_MODEL_HTTPS_PORT,
#                                     KIT_MODEL_HTTP_PORT, KIT_MODEL_NGINX_ADDRESS,
#                                     KIT_MODEL_PUBLIC_ORIGIN, KIT_MODEL_MSSQL_BASE_IMAGE_SET,
#                                     KIT_MODEL_SQLCMD_PINS_SET, KIT_MODEL_UNSET_REFERENCE,
#                                     KIT_MODEL_MSSQL_DB_NAME,
#                                     KIT_MODEL_MSSQL_SA_PASSWORD_SET, KIT_MODEL_MSSQL_SA_PASSWORD_OK
#                                     and KIT_MODEL_MSSQL_SA_PASSWORD_STRONG; kit_die on an invalid
#                                     field, or if Compose can't read the configuration (without
#                                     Compose's own message, which can contain a secret)
#   (The checks below that take no project or engine read them, and every value they check, from
#   the last kit_compose_model, never from .env directly.)
#   kit_check_exported_options <engine-option> <template-option>
#                                     kit_die on an exported empty DATABASE_ENGINE, or an option whose
#                                     variable is exported with a different value
#   kit_check_project_resolved [NAME=value...]
#                                     kit_die if the project name is empty or uses a variable that is empty,
#                                     not set or set below it in .env, so it may be another kit's; the
#                                     values are those given to kit_compose_model
#   kit_check_engine_volumes <project> <engine> [start-hint]
#                                     kit_die if <project> holds the other engine's database volume
#   kit_check_mssql_required         kit_die if Docker doesn't run on an amd64 host, or if the model's
#                                     MSSQL_BASE_IMAGE, SQLCMD_VERSION,
#                                     SQLCMD_SHA256 or MSSQL_SA_PASSWORD is empty, a .env value has an
#                                     unescaped '$' before an unset name, MSSQL_SA_PASSWORD
#                                     has a character the kit doesn't accept or doesn't meet SQL
#                                     Server's rules, or MSSQL_DB_NAME isn't 1-123 letters, digits or
#                                     underscores or is a name SQL Server reserves
#   kit_accept_sql_server_license <option-given:true|false>
#                                     show the license link and ask; kit_die unless accepted
#   kit_find_project_without_env     for reset when .env is missing: sets KIT_FOUND_PROJECT to the project
#                                     it may delete and KIT_DEFAULT_PROJECT to the one a new .env would
#                                     have; kit_die if the project may not be this kit's
#   kit_project_exists <project>     true if <project> has a container (running or not) or a volume
#   kit_remove_engine_volumes <project>
#                                     remove any db-data, mssql-data or pgadmin-data volume of
#                                     <project> left after `down -v`
#   kit_check_db_volume              kit_die, changing nothing, if POSTGRES_IMAGE pins PostgreSQL
#                                     before 18 or the db-data volume still holds a pre-18 cluster
#   (kit_check_engine_volumes, kit_remove_engine_volumes, kit_check_db_volume and kit_ensure_env
#   also kit_die if Docker can't list the project's volumes: none of them reads that as "none".)
#   kit_ensure_env [NAME=value ...]  create .env from .env.example with generated secrets if it
#                                     doesn't exist (the given values, such as start's
#                                     DATABASE_ENGINE option, apply to the model read that guards
#                                     existing volumes); otherwise warn
#                                     (by name) about any variable in .env.example that .env is
#                                     missing. Never modifies an existing .env value, and never prints
#                                     a secret value or the template default of a secret.
#                                     Refuses (kit_die) to generate new secrets if .env is missing
#                                     but this kit's Docker volumes still exist.
#   kit_check_public_origin          kit_die unless PUBLIC_ORIGIN's port matches HTTPS_PORT
#   kit_check_ports_distinct         kit_die, naming both variables, if two of HTTPS_PORT, HTTP_PORT and
#                                     the database port are the same port on overlapping addresses
#   kit_check_ports                  kit_die if HTTPS_PORT, HTTP_PORT, or the database port
#                                     (POSTGRES_PORT or MSSQL_PORT) already accepts connections
#                                     (unless the kit's own nginx or db holds that port); names the
#                                     .env variables to change
#   kit_ensure_certs                 generate ssl/server.{crt,key} if either is missing
#   kit_ensure_dirs                  create .runtime/ and ${LOG_DIR:-./logs}/nginx
#   kit_compose_failures [up-output-file]
#                                     one "service<TAB>reason" line per failing service: those
#                                     named in Compose's `up --wait` errors in <up-output-file>
#                                     first, then any unhealthy, exited(non-zero), never-started, or
#                                     suspect one-shot init- container from `docker compose ps -a`
#   kit_show_failure_logs <service>  last 20 lines of the service's logs, plus the full-log command
#   kit_show_up_failure <up-output-file>
#                                     the full startup-failure report: Compose's own error lines,
#                                     each failing service with its recent logs, and the inspect
#                                     commands
#   kit_print_urls <engine> <origin> <dms-path-base> <cs-path-base>
#                                     the kit's participant-facing URLs, from the values given
#                                     (the launch model's; pgAdmin only on PostgreSQL)
#   kit_current_template <project> <engine> <fallback>
#                                     the template marker row from the database, falling back to
#                                     <fallback> if the query fails or returns nothing valid
#   kit_stack_running [service] [project]
#                                     true if <service> (default "dms") is running

# Git Bash on Windows otherwise rewrites container paths such as /init/... into Windows paths. Harmless when not on Git Bash.
export MSYS_NO_PATHCONV=1

# shellcheck disable=SC1007  # CDPATH= intentionally empty: stops `cd` resolving against CDPATH
_KIT_LIB_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1007
KIT_DIR=$(CDPATH= cd -- "$_KIT_LIB_DIR/.." && pwd)

kit_log() { printf '%s\n' "$*"; }
kit_warn() { printf 'WARNING: %s\n' "$*" >&2; }
kit_die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

# kit_compose <args...> -- always from KIT_DIR, per compose.yml's header warning: the included files
# read ./.env, so this kit never passes --env-file, and every invocation must run from ed-fi-api-v8/.
kit_compose() {
    (cd "$KIT_DIR" && docker compose "$@")
}

# kit_compose_quiet <args...> -- kit_compose without Compose's warnings. For a '$' in .env before a name
# that isn't set, Compose warns with that name, which can be part of a password (NFR-SEC-3). Docker's log
# level silences only warnings. start's `up` doesn't use this: on SQL Server start has already refused such
# a value, and on PostgreSQL the warning is the only sign that a value was shortened.
kit_compose_quiet() {
    (cd "$KIT_DIR" && docker --log-level error compose "$@")
}

# kit_compose_stop -- `docker compose stop` for stop.sh. If .env can't be parsed, Compose's error quotes
# the line, password included, so when the configuration doesn't load, Compose's output is held back and a
# failure goes through _kit_compose_config_failed. `stop` is still tried then: with COMPOSE_PROJECT_NAME
# exported, Compose can find the containers by label without the configuration.
# `docker compose stop` stops only the services in the current configuration, so after DATABASE_ENGINE
# changes from postgresql to mssql it leaves pgadmin running. Whatever is still running with the project's
# label is stopped afterwards, except `docker compose run` containers, which Compose's own `stop` leaves
# alone too. Invoke-KitComposeStop in lib.ps1 does the same.
kit_compose_stop() {
    local err model project left name
    if model=$(kit_compose config 2>/dev/null); then
        project=$(_kit_model_field "$model" - 0 name)
        model=""
        kit_compose_quiet stop
        left=$(docker ps --filter "label=com.docker.compose.project=$project" \
            --filter "label=com.docker.compose.oneoff=False" --format '{{.Names}}') ||
            kit_die "Could not list the running containers of Compose project '$project'."
        for name in $left; do
            docker stop "$name" >/dev/null || kit_die "could not stop container $name"
            kit_log "Stopped $name, which the current configuration doesn't include"
        done
    else
        err=$(kit_compose_quiet stop 2>&1) || _kit_compose_config_failed "$err"
    fi
}

# kit_compose_tee <file> <args...> -- kit_compose, with stdout and stderr (where Compose writes its
# progress and errors) streamed live and also copied to <file>, so a failed `up --wait` can be
# diagnosed from Compose's own messages afterwards. Returns Compose's exit status, not tee's. Since
# the output is now a pipe rather than a terminal, Compose shows its plain (line-by-line) progress.
kit_compose_tee() {
    local file="$1"
    shift
    kit_compose "$@" 2>&1 | tee "$file"
    return "${PIPESTATUS[0]}"
}

kit_require_docker() {
    command -v docker >/dev/null 2>&1 ||
        kit_die "Docker was not found on PATH. Install Docker Desktop (Windows/macOS) or Docker" \
            "Engine (Linux): https://docs.docker.com/get-docker/"
    docker info >/dev/null 2>&1 ||
        kit_die "Docker is installed but not responding (docker info failed). Start Docker Desktop" \
            "(or the Docker daemon) and try again."
}

# Compose 2.22 or later: compose.yml uses top-level `include` (2.20), and before 2.22 `docker compose config`
# doesn't indent list items, which _kit_model_field and _kit_model_port can't read.
kit_require_compose() {
    local version major minor
    version=$(docker compose version --short 2>/dev/null) ||
        kit_die "Docker Compose v2 was not found (docker compose version failed). Update Docker" \
            "Desktop, or install the compose-plugin: https://docs.docker.com/compose/install/"
    # --short prints e.g. 2.29.7, v2.22.0, or 2.40.3-desktop.1.
    version=${version#v}
    major=${version%%.*}
    minor=${version#*.}
    minor=${minor%%[!0-9]*}
    if ! [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]]; then
        kit_warn "Could not read the Docker Compose version ('$version'); this kit needs 2.22" \
            "or later."
        return 0
    fi
    if ((major < 2 || (major == 2 && minor < 22))); then
        kit_die "Docker Compose $version is too old; this kit needs 2.22 or later. Update Docker" \
            "Desktop, or install the compose-plugin: https://docs.docker.com/compose/install/"
    fi
}

# ----------------------------------------------------------------------------------------------
# .env access
# ----------------------------------------------------------------------------------------------

_kit_env_file() { printf '%s' "$KIT_DIR/.env"; }

kit_env_has() {
    _keh_name="$1"
    _keh_file=$(_kit_env_file)
    [ -f "$_keh_file" ] && grep -qE "^${_keh_name}=" "$_keh_file"
}

kit_env_get() {
    _keg_name="$1"
    _keg_default="${2:-}"
    _keg_file=$(_kit_env_file)
    if [ ! -f "$_keg_file" ] || ! grep -qE "^${_keg_name}=" "$_keg_file"; then
        printf '%s' "$_keg_default"
        return 0
    fi
    grep -E "^${_keg_name}=" "$_keg_file" | tail -n1 | cut -d'=' -f2-
}

# _kit_env_problem <NAME> -- why kit_env_set can't write NAME into .env, or nothing if it can. The
# rule (identical in lib.ps1) refuses rather than interprets, because re-implementing Compose's
# dotenv parser is what this kit avoids (see kit_compose_model):
#   - any assignment line whose value opens a " or ' without closing it on that line: the file has a
#     multiline value, and a NAME= line inside it is not an assignment, so nothing can be rewritten
#     safely;
#   - lines matching ^\s*(export\s+)?NAME\s*[=:]: zero means append; exactly one that starts NAME=
#     means rewrite it; anything else (an export line, a "NAME: value" line, or two lines, where
#     Compose takes the later one) is refused.
# The .env that .env.example produces always passes.
_kit_env_problem() {
    local name="$1" file count first
    file=$(_kit_env_file)
    [ -f "$file" ] || {
        printf '%s does not exist' "$file"
        return 0
    }
    if awk '
        /^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_.]*[[:space:]]*[=:]/ {
            v = $0
            sub(/^[^=:]*[=:][[:space:]]*/, "", v)
            q = substr(v, 1, 1)
            if (q == "\"") {
                rest = substr(v, 2); gsub(/\\./, "", rest)
                if (index(rest, "\"") == 0) found = 1
            } else if (q == "\047") {
                if (index(substr(v, 2), "\047") == 0) found = 1
            }
        }
        END { exit found ? 0 : 1 }
    ' "$file"; then
        printf '.env has a multiline quoted value, so the line to change cannot be told apart safely'
        return 0
    fi
    count=$(grep -cE "^[[:space:]]*(export[[:space:]]+)?${name}[[:space:]]*[=:]" "$file" || true)
    [ "$count" -eq 0 ] && return 0
    first=$(grep -E "^[[:space:]]*(export[[:space:]]+)?${name}[[:space:]]*[=:]" "$file" | head -n1)
    if [ "$count" -eq 1 ] && [[ "$first" == "${name}="* ]]; then
        return 0
    fi
    printf '.env sets %s on %s line(s) not of the plain form %s=value' "$name" "$count" "$name"
}

# kit_env_check_settable <NAME> -- see the public API comment above.
kit_env_check_settable() {
    local problem
    problem=$(_kit_env_problem "$1")
    [ -z "$problem" ] && return 0
    kit_die "Cannot set $1 in $(_kit_env_file) automatically: $problem." \
        "Edit .env by hand so it has a single plain '$1=...' line, then run start again." \
        "Nothing was changed."
}

# kit_env_set <NAME> <VALUE> -- rewrites the single NAME= line in place (preserving every other line
# untouched, including any '=' inside other values) or appends NAME=VALUE on a line of its own if
# absent; refuses (kit_die, before writing) wherever _kit_env_problem finds the line to change
# ambiguous. A .env edited by hand may lack its final newline: the append then ends that last line
# first, so NAME=VALUE isn't glued onto its value (or into a trailing comment), as Set-KitEnvValue in
# lib.ps1 does by rewriting line by line.
kit_env_set() {
    _kes_name="$1"
    _kes_value="$2"
    _kes_file=$(_kit_env_file)
    kit_env_check_settable "$_kes_name"
    _kes_tmp=$(mktemp "${TMPDIR:-/tmp}/kit-env.XXXXXX")
    if grep -qE "^${_kes_name}=" "$_kes_file"; then
        K="$_kes_name" V="$_kes_value" awk '
            BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"] }
            index($0, k "=") == 1 { print k "=" v; next }
            { print }
        ' "$_kes_file" >"$_kes_tmp"
    else
        cat "$_kes_file" >"$_kes_tmp"
        # $(...) drops a trailing newline, so this is non-empty only if the last byte isn't one.
        if [ -s "$_kes_file" ] && [ -n "$(tail -c 1 "$_kes_file")" ]; then
            printf '\n' >>"$_kes_tmp"
        fi
        printf '%s=%s\n' "$_kes_name" "$_kes_value" >>"$_kes_tmp"
    fi
    mv "$_kes_tmp" "$_kes_file"
}

# ----------------------------------------------------------------------------------------------
# Secret generation. LOCAL DEVELOPMENT ONLY -- see .env.example's header. Every generated value has
# at least one lowercase letter, one uppercase letter, one digit, and one special character, which
# satisfies both the 32-128 character client-secret rule and the exactly-32-character
# CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY rule (call with the exact length wanted).
# ----------------------------------------------------------------------------------------------

_KIT_LOWER='abcdefghijklmnopqrstuvwxyz'
_KIT_UPPER='ABCDEFGHIJKLMNOPQRSTUVWXYZ'
_KIT_DIGIT='0123456789'
# No '$' (in both the full and safe pools): Compose interpolates it in .env and env_file values (it would need
# writing as '$$'), which would corrupt the secret and make authentication fail with a 401. Keep lib.sh and lib.ps1 identical.
# No '&' or '=': CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET (and the other
# CONFIGURATION_SERVICE_*_CLIENT_SECRET values generated from this pool) is embedded unescaped into
# application/x-www-form-urlencoded request bodies built by naive string concatenation -- see
# http/claimset-test.http's
# "grant_type=client_credentials&client_id=...&client_secret={{CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET}}
# &scope=..." line, where the VS Code REST Client extension substitutes the placeholder as literal text
# without urlencoding it. A literal '&' in the secret would be read as a field separator, and a literal '='
# would make everything after it in that chunk part of the wrong field, corrupting the request.
# No '+' or '%' for the same reason: form decoding turns a literal '+' into a space and reads '%XX'
# as a percent-escape, so either one would silently change the secret the server compares against.
_KIT_SPECIAL_FULL='!@#^*()-_[]{}:;,.?'
# Same set without ';'. POSTGRES_PASSWORD is embedded, unescaped, into semicolon-delimited
# ADO.NET/Npgsql-style connection strings elsewhere in the kit (compose.db-postgresql.env
# DatabaseSettings__DatabaseConnection and DATABASE_CONNECTION_STRING_ADMIN, and the connection
# string init/datastore.sh registers with CS); a literal ';' in the password would truncate or
# corrupt those. PGADMIN_DEFAULT_PASSWORD and
# CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY use the same safe pool
# out of caution, even though neither is known to need it today.
_KIT_SPECIAL_SAFE='!@#^*()-_[]{}:,.?'

# _kit_random_from_pool <pool> <count> -- <count> characters drawn from <pool> using OpenSSL's CSPRNG
# (one openssl invocation for the whole batch, not per character). Uniformity has a slight bias from
# the byte % pool_len reduction, which is immaterial for a local-only development secret.
_kit_random_from_pool() {
    local pool="$1" count="$2" pool_len out byte idx
    [ "$count" -gt 0 ] || {
        printf ''
        return 0
    }
    pool_len=${#pool}
    out=""
    for byte in $(openssl rand "$count" | od -An -tu1); do
        idx=$((byte % pool_len))
        out="$out${pool:idx:1}"
    done
    printf '%s' "$out"
}

# _kit_shuffle_string <s> -- a Fisher-Yates shuffle of <s>'s characters, so the guaranteed
# lowercase/uppercase/digit/special characters kit_generate_secret injects aren't always in the
# first four positions.
_kit_shuffle_string() {
    local s="$1" n i j tmp byte
    n=${#s}
    local -a arr=()
    i=0
    while [ "$i" -lt "$n" ]; do
        arr+=("${s:i:1}")
        i=$((i + 1))
    done
    i=$((n - 1))
    if [ "$i" -gt 0 ]; then
        for byte in $(openssl rand "$n" | od -An -tu1); do
            [ "$i" -le 0 ] && break
            j=$((byte % (i + 1)))
            tmp="${arr[i]}"
            arr[i]="${arr[j]}"
            arr[j]="$tmp"
            i=$((i - 1))
        done
    fi
    out=""
    for tmp in "${arr[@]}"; do
        out="$out$tmp"
    done
    printf '%s' "$out"
}

# _kit_avoid_leading_dash <s> -- swaps the first and last character if <s> starts with '-'. Nothing
# in this kit passes a generated secret as a bare CLI argument today (every call site embeds it in a
# larger string: KEY=VALUE, "key:secret", "client_secret=value"), but a value that could be mistaken
# for a flag by some future consumer is a cheap footgun to remove at generation time.
_kit_avoid_leading_dash() {
    local s="$1" n first last
    n=${#s}
    first="${s:0:1}"
    if [ "$first" = "-" ] && [ "$n" -gt 1 ]; then
        last="${s:n-1:1}"
        s="${last}${s:1:n-2}${first}"
    fi
    printf '%s' "$s"
}

# kit_generate_secret <length> [full|safe] -- see the pool comments above. <length> must be >= 4.
kit_generate_secret() {
    local len="$1" pool_name="${2:-full}" special all guaranteed rest out
    if [ "$pool_name" = "safe" ]; then
        special="$_KIT_SPECIAL_SAFE"
    else
        special="$_KIT_SPECIAL_FULL"
    fi
    all="$_KIT_LOWER$_KIT_UPPER$_KIT_DIGIT$special"
    guaranteed="$(_kit_random_from_pool "$_KIT_LOWER" 1)$(_kit_random_from_pool "$_KIT_UPPER" 1)"
    guaranteed="$guaranteed$(_kit_random_from_pool "$_KIT_DIGIT" 1)$(_kit_random_from_pool "$special" 1)"
    rest="$(_kit_random_from_pool "$all" "$((len - 4))")"
    out="$(_kit_avoid_leading_dash "$(_kit_shuffle_string "$guaranteed$rest")")"
    # A missing or failing openssl yields empty output with exit 0 inside the pipelines above, so
    # verify the result instead of trusting it. kit_die can't be used here: callers run this in $().
    if [ "${#out}" -ne "$len" ]; then
        printf 'ERROR: secret generation produced %s characters instead of %s; is openssl working?\n' \
            "${#out}" "$len" >&2
        return 1
    fi
    printf '%s' "$out"
}

# ----------------------------------------------------------------------------------------------
# Compose's resolved model (DMS-1740 decision 9)
# ----------------------------------------------------------------------------------------------

# The project, the database engine, the published ports and addresses, PUBLIC_ORIGIN and the
# PostgreSQL image decide what reset deletes, which engine's checks run, which ports are probed and
# whether start goes ahead. They are read from Compose's own resolved model, never from
# .env directly: Compose's dotenv syntax (export, quotes, NAME: value, multiline quoted values,
# interpolation, and exported variables winning) is wider than any re-implementation here.

# Microsoft's page lists the terms of many products, so the prompt also names the entry to open there. It
# must match the SQL Server version and edition of MSSQL_BASE_IMAGE and MSSQL_PID. Same in lib.ps1.
KIT_SQL_SERVER_LICENSE_URL='https://aka.ms/useterms'
KIT_SQL_SERVER_LICENSE_ENTRY='SQL Server 2025 Developer, Express, Evaluation'

# _kit_model_field <yaml> <service|-> <indent> <key> [raw] -- the value of <key> at exactly <indent>
# spaces inside <service>'s block of `docker compose config` YAML ("-" for the top level), with one
# pair of surrounding quotes removed ("raw": as Compose wrote it, quotes and escapes included).
# Anchored on the indentation, so a line inside a multiline value (indented deeper) never matches.
# Compose folds a long value containing spaces onto deeper-indented lines; those are joined back
# with single spaces, as YAML reads them. A block scalar (a value with a line break) is returned as
# written, starting with its | or > indicator. YAML escapes are never decoded.
_kit_model_field() {
    printf '%s\n' "$1" | awk -v svc="$2" -v pfx="$(printf '%*s' "$3" '')$4: " \
        -v more="$(printf '%*s' "$(($3 + 1))" '')" -v raw="${5:-}" '
        BEGIN { insvc = (svc == "-") }
        found {
            if (index($0, more) != 1) exit
            line = $0
            sub(/^ +/, "", line)
            v = v " " line
            next
        }
        svc != "-" && /^  [^ ]/ { insvc = ($0 == "  " svc ":") }
        svc != "-" && /^[^ ]/ { insvc = 0 }
        insvc && index($0, pfx) == 1 {
            v = substr($0, length(pfx) + 1)
            found = 1
        }
        END {
            if (!found) exit
            if (raw == "" && (v ~ /^".*"$/ || v ~ /^\047.*\047$/)) v = substr(v, 2, length(v) - 2)
            print v
        }
    '
}

# _kit_model_port <yaml> <service> <target> <key> -- <key> (published, host_ip, ...) of the entry in
# <service>'s `ports:` list whose container port is <target>, in `docker compose config` YAML, with one
# pair of surrounding quotes removed; nothing if there is no such entry. Compose writes each entry as
# "      - <first key>: ..." followed by its other keys 8 spaces in.
_kit_model_port() {
    printf '%s\n' "$1" | awk -v svc="$2" -v want="$3" -v key="$4" '
        function take(s, k, val) {
            k = s
            sub(/:.*/, "", k)
            val = s
            sub(/^[^:]*:[ ]*/, "", val)
            if (val ~ /^".*"$/ || val ~ /^\047.*\047$/) val = substr(val, 2, length(val) - 2)
            if (k == "target") t = val
            if (k == key) v = val
        }
        function flush() {
            if (t == want && !found) { out = v; found = 1 }
            t = ""
            v = ""
        }
        /^[^ ]/ || /^  [^ ]/ { if (inports) flush(); inports = 0; insvc = ($0 == "  " svc ":"); next }
        !insvc { next }
        /^    [^ ]/ { if (inports) flush(); inports = ($0 == "    ports:"); next }
        !inports { next }
        /^      - / { flush(); take(substr($0, 9)); next }
        /^        [^ ]/ { take(substr($0, 9)); next }
        END { if (inports) flush(); if (found) print out }
    '
}

# _kit_mssql_password_usable <yaml-scalar> -- succeeds if the value, given as `docker compose config`
# wrote it (_kit_model_field ... raw), has only characters the kit accepts. It goes unquoted into the
# kit's SQL Server connection strings (compose.db-mssql.env, init/db-mssql.sh), and
# Microsoft.Data.SqlClient can't parse a value with ';' in it, a leading or trailing quote, a leading
# '=' (read as an escaped '=' in the key), or some control characters, and it trims leading and
# trailing spaces. So, identically in lib.ps1's Test-KitMssqlPasswordUsable: only printable ASCII
# (0x20-0x7E), no semicolon, single or double quote anywhere, no leading '=', and no leading or trailing
# space.
# ASCII only is the kit's own restriction: SQL Server accepts other characters, but the two shells
# can't count or classify them alike, so _kit_mssql_password_strong couldn't tell whether SQL Server
# would take the value, and reset --start would delete the data first.
# Neither YAML's quoting here nor PowerShell's decoding of Compose's output (which follows the console
# code page) can change the answer:
#   - a quote is refused anywhere, and YAML's escaped forms ('' and \") hold one only when the value
#     does;
#   - Compose writes a control character only as an escape in a double-quoted scalar (\t, \r, \e,
#     \x7f, ...), or a line feed as a block scalar (| or >), and a non-ASCII character as it is or as
#     an escape (\xXX, \uXXXX, \_, ...). In a double-quoted scalar, escaped backslashes (\\) are
#     removed, and any escape left is refused; every block scalar is refused. Compose also
#     double-quotes values that would read as another YAML type, such as "12345678"; those carry no
#     escape and are checked as they are.
_kit_mssql_password_usable() {
    local LC_ALL=C # makes the range below exact, byte by byte
    local v="$1"
    case "$v" in
        '|'* | '>'*) return 1 ;;
        \"*\")
            v="${v:1:${#v}-2}"
            v="${v//\\\\/}"
            case "$v" in *\\*) return 1 ;; esac
            ;;
        \'*\') v="${v:1:${#v}-2}" ;;
    esac
    case "$v" in
        *[!\ -~]* | *\;* | *\'* | *\"* | =* | ' '* | *' ') return 1 ;;
    esac
    return 0
}

# _kit_mssql_password_strong <yaml-scalar> -- succeeds if the value, given as for
# _kit_mssql_password_usable and accepted by it, meets SQL Server's sa password rule: 8 to 128
# characters, from three of uppercase, lowercase, digits and symbols. Test-KitMssqlPasswordStrong in
# lib.ps1 follows the same rule. Compose writes each '$' of a value as '$$', which counts as one
# character here. LC_ALL=C, for this function only, makes ranges such as A-Z exact.
_kit_mssql_password_strong() {
    local LC_ALL=C
    local v="$1" classes=0
    case "$v" in
        \"*\")
            v="${v:1:${#v}-2}"
            v="${v//\\\\/!}"
            ;;
        \'*\') v="${v:1:${#v}-2}" ;;
    esac
    v="${v//\$\$/!}"
    case "$v" in *[A-Z]*) classes=$((classes + 1)) ;; esac
    case "$v" in *[a-z]*) classes=$((classes + 1)) ;; esac
    case "$v" in *[0-9]*) classes=$((classes + 1)) ;; esac
    case "$v" in *[!A-Za-z0-9]*) classes=$((classes + 1)) ;; esac
    [ "${#v}" -ge 8 ] && [ "${#v}" -le 128 ] && [ "$classes" -ge 3 ]
}

# _kit_mssql_db_name_valid <name> -- succeeds if <name> is 1-123 ASCII letters, digits or underscores
# and not, in any letter case, a SQL Server system database or a Windows device name (SQL Server can't
# create files with those). 123 is SQL Server's limit when, as here, CREATE DATABASE names no log file:
# it adds _log to the name. The same rule as lib.ps1's Assert-KitSqlServerRequired, and as
# sqlserver/entrypoint.sh enforces in the container. LC_ALL=C because in a locale such as
# en_US.UTF-8 bash's [A-Z] also matches accented letters, which the container refuses.
_kit_mssql_db_name_valid() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9_]{1,123}$ ]] || return 1
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        master | model | msdb | tempdb | mssqlsystemresource) return 1 ;;
        con | prn | aux | nul | com[1-9] | lpt[1-9]) return 1 ;;
    esac
    return 0
}

# _kit_compose_config_failed <stderr> -- kit_die: `docker compose config` failed. Compose's errors about
# .env quote the line they can't parse, and its warnings name the text after a '$', so either can print
# part of a password (NFR-SEC-3). Only what is known to be safe is shown, rebuilt from the recognized
# message, and everything else gets fixed text. The wording is the same as Stop-KitComposeConfigError
# in lib.ps1.
_kit_compose_config_failed() {
    local err missing port
    err=$(printf '%s\n' "$1" | tr -d '\r')
    # The engine picks the included compose.db-<engine>.yml and its .env; Compose 2.22 and 2.23 name the
    # missing .env, later versions the .yml. The kit's own two exist, so an error that names one of those
    # is about something else.
    if printf '%s\n' "$err" | grep -vE 'compose\.db-(postgresql|mssql)\.' |
        grep -qE 'compose\.db-.*\.(yml|env)'; then
        kit_die "DATABASE_ENGINE must be postgresql or mssql (lowercase). Fix it in .env (or the" \
            "environment) and run again."
    fi
    # Every ${NAME:?...} in the Compose files says "NAME must be set in .env".
    missing=$(printf '%s\n' "$err" |
        sed -nE 's/^(.* )?required variable ([A-Z0-9_]+) is missing a value: \2 must be set in \.env$/\2/p' |
        head -n1)
    if [ -n "$missing" ]; then
        # Only beta1's .env has CMS_* names. This only picks the wording; nothing is decided from .env.
        if grep -q '^CMS_' "$(_kit_env_file)" 2>/dev/null; then
            kit_die "$missing is not set, and .env has beta1's CMS_* variable names. This looks like a" \
                "beta1 .env, which also pins beta1 images, so don't add the missing variables to it." \
                "Note its KIT_PROJECT_NAME if you changed it, delete .env and run ./reset.sh --force, then" \
                "see 'Upgrading from 8.1.0-beta1' in docs/troubleshooting.md. Nothing was changed."
        fi
        kit_die "$missing must be set in .env."
    fi
    port=$(printf '%s\n' "$err" | sed -nE 's/^invalid hostPort: ([^ ]+)$/\1/p' | head -n1)
    [ -z "$port" ] || kit_die "A port in .env is not a valid port number: $port."
    kit_die "Compose could not read .env or a Compose file. Its message isn't shown here because it can" \
        "contain a value from .env, such as a password. Likely causes in .env: a quote that is never" \
        "closed, a line with no '=', text after a closing quote, or '\${' in a value (write '\$' as" \
        "'\$\$'). To see the message, run 'docker compose config -q' in $KIT_DIR, and don't share its" \
        "output."
}

# _kit_export_values [NAME=value | -NAME ...] -- kit_compose_model's per-call values. Call it in a subshell.
_kit_export_values() {
    local _kcm_arg
    for _kcm_arg in "$@"; do
        case "$_kcm_arg" in
            -*) unset "${_kcm_arg#-}" ;;
            *)
                # Bash can't assign some names, such as UID, and says so: those are exported as they are.
                # shellcheck disable=SC2163  # exports the NAME=value argument, by design
                export "$_kcm_arg" 2>/dev/null || export "${_kcm_arg%%=*}"
                ;;
        esac
    done
}

# _kit_compose_config [NAME=value | -NAME ...] -- `docker compose config` from KIT_DIR, with those values.
_kit_compose_config() (
    env_args=()
    [ -f "$(_kit_env_file)" ] || env_args=(--env-file .env.example)
    cd "$KIT_DIR" || exit 1
    _kit_export_values "$@"
    docker compose ${env_args[@]+"${env_args[@]}"} config
)

# _kit_read_project_file <file> [NAME=value | -NAME ...] -- `docker compose config`, warnings included, of a
# Compose file given as text, from KIT_DIR and with those values. The text comes from outside the subshell,
# where a value could replace a variable of this function.
_kit_read_project_file() {
    printf '%s\n' "$1" | (
        shift
        cd "$KIT_DIR" || exit 1
        _kit_export_values "$@"
        docker compose -f - config 2>&1
    )
}

# _kit_project_incomplete <project> [NAME=value | -NAME ...] -- succeeds if the project name that Compose
# resolved with these per-call values isn't the full name: a variable it uses is empty, not set or set below
# it in .env, or the name in .env wasn't used. If that can't be told, it succeeds too: reset must not delete
# on a guess.
# Compose reads .env from top to bottom, so the name gets the value that a variable has on the name's line,
# and Compose warns about only some of the empty ones. So this reads a Compose file that has only the project
# name and the value each variable ends up with. Then it reads that again with those values exported, which
# gives them to every line of .env, and with 0, which is valid in a name, for a variable that ends up with
# none. If the name was complete, the project stays the same.
#   - The variables are all those after a '$' in .env. This is the one place that looks for something in .env
#     itself, and it takes only names: Compose decides their values and what the project becomes.
#   - A variable that this shell exports with a value is skipped: every line gets that value already, and 0
#     in PATH, for example, would break docker.
#   - A value that can't be part of a project name can only matter by being there, so 0 stands in for it.
#   - A variable that Compose warns about gets 0 too. COMPOSE_PROJECT_NAME needs that: Compose gives it a
#     value of its own.
#   - Each is exported alone, because one that uses another has a value that can itself be incomplete, and
#     then all together, because two can matter only together, as in ${A:+$B}.
#   - An empty COMPOSE_PROJECT_NAME is removed: Compose ignores it, so it can only hide the one in .env.
#     COMPOSE_DISABLE_ENV_FILE and COMPOSE_ENV_FILES are removed because they keep Compose from reading .env.
# The names and values can be part of a password (NFR-SEC-3), so they are never printed or passed as a
# program's argument.
_kit_project_incomplete() {
    local project="$1" names name file out known warned pair line
    local -a base pairs=()
    shift
    base=("$@" -COMPOSE_DISABLE_ENV_FILE -COMPOSE_ENV_FILES)
    [ -n "${COMPOSE_PROJECT_NAME:-}" ] || base+=(-COMPOSE_PROJECT_NAME)
    # grep fails when .env has none, which is the usual case.
    names=$(LC_ALL=C grep -oE '\$\{?[A-Za-z_][A-Za-z0-9_]*' "$(_kit_env_file)" |
        tr -d '{$' | LC_ALL=C sort -u) || true
    file="name: \${KIT_PROJECT_NAME:-$project}
services:
  names:
    image: none
    command:
      - \"KIT_PROJECT_NAME=\${KIT_PROJECT_NAME-set}\""
    for name in $names; do
        file="$file
      - \"$name=\${$name-}\""
    done
    out=$(_kit_read_project_file "$file" "${base[@]}") || return 0
    [ "$(_kit_model_field "$out" - 0 name)" = "$project" ] || return 0

    case "$out" in
        *$'\n      - KIT_PROJECT_NAME=\n'*) pairs+=("KIT_PROJECT_NAME=0") ;;
    esac
    # The exact indentation: a line inside a multiline value has more.
    known=$(printf '%s\n' "$out" | LC_ALL=C sed -nE 's/^      - ([A-Za-z_][A-Za-z0-9_]*=[a-z0-9_-]+)$/\1/p')
    warned=$(printf '%s\n' "$out" |
        sed -nE 's/^.*"([A-Za-z_][A-Za-z0-9_]*)\\?" variable is not set\..*$/\1/p')
    for name in $names; do
        # Bash has variables that it doesn't export, such as HOSTNAME, and Compose never sees those.
        if [ -n "${!name:-}" ] && [[ "$(declare -p "$name" 2>/dev/null)" =~ ^declare\ -[A-Za-z]*x ]]; then
            continue
        fi
        pair="$name=0"
        for line in $known; do
            [ "${line%%=*}" != "$name" ] || pair="$line"
        done
        for line in $warned; do
            [ "$line" != "$name" ] || pair="$name=0"
        done
        pairs+=("$pair")
    done
    [ "${#pairs[@]}" -gt 0 ] || return 1
    for pair in "${pairs[@]}"; do
        out=$(_kit_read_project_file "$file" "${base[@]}" "$pair") || return 0
        [ "$(_kit_model_field "$out" - 0 name)" = "$project" ] || return 0
    done
    [ "${#pairs[@]}" -gt 1 ] || return 1
    out=$(_kit_read_project_file "$file" "${base[@]}" "${pairs[@]}") || return 0
    [ "$(_kit_model_field "$out" - 0 name)" != "$project" ]
}

# kit_compose_model [NAME=value | -NAME ...] -- reads Compose's resolved model, from KIT_DIR, in
# this process's environment plus the given per-call values (which outrank .env, even inside .env
# interpolation; -NAME removes NAME for this read only), and sets:
#   KIT_MODEL_PROJECT                the top-level name (the Compose project)
#   KIT_MODEL_ENGINE                 AppSettings__Datastore of the config service
#   KIT_MODEL_TEMPLATE               DATABASE_TEMPLATE of the init-template service
#   KIT_MODEL_DB_PORT                the db service's published host port, or range (5435-5440)
#   KIT_MODEL_DB_IMAGE               the db service's image (POSTGRES_IMAGE on PostgreSQL)
#   KIT_MODEL_HTTPS_PORT             nginx's published host port for 443 (HTTPS_PORT)
#   KIT_MODEL_HTTP_PORT              nginx's published host port for 80 (HTTP_PORT)
#   KIT_MODEL_NGINX_ADDRESS          the host address nginx publishes them on (BIND_ADDRESS)
#   KIT_MODEL_PUBLIC_ORIGIN          PUBLIC_ORIGIN of the init-bootstrap service
#   KIT_MODEL_DMS_PATH_BASE          DMS_PATH_BASE of the init-bootstrap service (the path base
#                                    written into the bootstrap credential file)
#   KIT_MODEL_CS_PATH_BASE           CONFIGURATION_SERVICE_PATH_BASE of the nginx service
#   KIT_MODEL_MSSQL_BASE_IMAGE_SET   true/false: db's MSSQL_BASE_IMAGE build arg is non-empty
#   KIT_MODEL_SQLCMD_PINS_SET        true/false: init-identity's SQLCMD_VERSION and SQLCMD_SHA256
#                                    build args (the go-sqlcmd pins of a SQL Server tools build) are
#                                    both non-empty
#   KIT_MODEL_UNSET_REFERENCE        true/false: Compose warned that a '$NAME' it read isn't set, so it
#                                    dropped that part of a value. The warning's text is never kept: the
#                                    name can be part of a password
#   KIT_MODEL_MSSQL_DB_NAME          MSSQL_DB_NAME of the db service (empty on PostgreSQL)
#   KIT_MODEL_MSSQL_SA_PASSWORD_SET  true/false: db's MSSQL_SA_PASSWORD is non-empty
#   KIT_MODEL_MSSQL_SA_PASSWORD_OK   true/false: db's MSSQL_SA_PASSWORD has only characters the kit
#                                    accepts (_kit_mssql_password_usable)
#   KIT_MODEL_MSSQL_SA_PASSWORD_STRONG
#                                    true/false: it meets SQL Server's sa password rule
#                                    (_kit_mssql_password_strong); the value itself is never kept
# With no .env yet, it reads .env.example instead (--env-file is honored only when ./.env is
# missing). Every field is validated on every read; anything else is fatal, naming the setting. If
# Compose can't read the configuration, that is fatal too, without its message
# (_kit_compose_config_failed).
# The model holds secrets: it stays in a local variable, never logged or written to a file.
# shellcheck disable=SC2120  # per-call values are optional; most callers pass none
kit_compose_model() {
    local model err rc errfile db_port_var sa_password
    errfile=$(mktemp "${TMPDIR:-/tmp}/kit-model.XXXXXX")
    rc=0
    model=$(_kit_compose_config "$@" 2>"$errfile") || rc=$?
    err=$(cat "$errfile")
    rm -f "$errfile"
    if [ "$rc" -ne 0 ] || [ -z "$model" ]; then
        _kit_compose_config_failed "$err"
    fi
    KIT_MODEL_UNSET_REFERENCE=false
    case "$err" in
        *'variable is not set. Defaulting to a blank string'*) KIT_MODEL_UNSET_REFERENCE=true ;;
    esac
    KIT_MODEL_PROJECT=$(_kit_model_field "$model" - 0 name)
    err=""

    KIT_MODEL_ENGINE=$(_kit_model_field "$model" config 6 AppSettings__Datastore)
    KIT_MODEL_TEMPLATE=$(_kit_model_field "$model" init-template 6 DATABASE_TEMPLATE)
    KIT_MODEL_DB_PORT=$(_kit_model_field "$model" db 8 published)
    KIT_MODEL_DB_IMAGE=$(_kit_model_field "$model" db 4 image)
    KIT_MODEL_HTTPS_PORT=$(_kit_model_port "$model" nginx 443 published)
    KIT_MODEL_HTTP_PORT=$(_kit_model_port "$model" nginx 80 published)
    KIT_MODEL_NGINX_ADDRESS=$(_kit_model_port "$model" nginx 443 host_ip)
    KIT_MODEL_PUBLIC_ORIGIN=$(_kit_model_field "$model" init-bootstrap 6 PUBLIC_ORIGIN)
    # shellcheck disable=SC2034  # read by start.sh, for kit_print_urls
    KIT_MODEL_DMS_PATH_BASE=$(_kit_model_field "$model" init-bootstrap 6 DMS_PATH_BASE)
    # shellcheck disable=SC2034  # read by start.sh, for kit_print_urls
    KIT_MODEL_CS_PATH_BASE=$(_kit_model_field "$model" nginx 6 CONFIGURATION_SERVICE_PATH_BASE)
    KIT_MODEL_MSSQL_BASE_IMAGE_SET=false
    [ -n "$(_kit_model_field "$model" db 8 MSSQL_BASE_IMAGE)" ] && KIT_MODEL_MSSQL_BASE_IMAGE_SET=true
    KIT_MODEL_SQLCMD_PINS_SET=false
    [ -n "$(_kit_model_field "$model" init-identity 8 SQLCMD_VERSION)" ] &&
        [ -n "$(_kit_model_field "$model" init-identity 8 SQLCMD_SHA256)" ] && KIT_MODEL_SQLCMD_PINS_SET=true
    KIT_MODEL_MSSQL_DB_NAME=$(_kit_model_field "$model" db 6 MSSQL_DB_NAME)
    KIT_MODEL_MSSQL_SA_PASSWORD_SET=false
    [ -n "$(_kit_model_field "$model" db 6 MSSQL_SA_PASSWORD)" ] && KIT_MODEL_MSSQL_SA_PASSWORD_SET=true
    sa_password=$(_kit_model_field "$model" db 6 MSSQL_SA_PASSWORD raw)
    KIT_MODEL_MSSQL_SA_PASSWORD_OK=true
    _kit_mssql_password_usable "$sa_password" || KIT_MODEL_MSSQL_SA_PASSWORD_OK=false
    KIT_MODEL_MSSQL_SA_PASSWORD_STRONG=true
    _kit_mssql_password_strong "$sa_password" || KIT_MODEL_MSSQL_SA_PASSWORD_STRONG=false
    sa_password=""
    model=""

    [[ "$KIT_MODEL_PROJECT" =~ ^[a-z0-9][a-z0-9_-]*$ ]] ||
        kit_die "Compose resolved the project name '$KIT_MODEL_PROJECT', which is not valid." \
            "Check KIT_PROJECT_NAME (and COMPOSE_PROJECT_NAME, if set) in .env and the environment."
    case "$KIT_MODEL_ENGINE" in
        postgresql | mssql) ;;
        *) kit_die "DATABASE_ENGINE must be postgresql or mssql (lowercase); Compose resolved" \
            "'$KIT_MODEL_ENGINE'. Fix it in .env (or the environment) and run again." ;;
    esac
    case "$KIT_MODEL_TEMPLATE" in
        minimal | populated) ;;
        *) kit_die "DATABASE_TEMPLATE must be minimal or populated; Compose resolved" \
            "'$KIT_MODEL_TEMPLATE'. Fix it in .env (or the environment) and run again." ;;
    esac
    db_port_var=POSTGRES_PORT
    [ "$KIT_MODEL_ENGINE" = mssql ] && db_port_var=MSSQL_PORT
    [[ "$KIT_MODEL_DB_PORT" =~ ^[0-9]+(-[0-9]+)?$ ]] ||
        kit_die "$db_port_var must be a port number; Compose resolved '$KIT_MODEL_DB_PORT'."
}

# kit_check_exported_options <engine-option> <template-option> -- checks against the process
# environment, which is exact. An exported but empty DATABASE_ENGINE would make Compose fall back to
# postgresql silently. An option whose variable is also exported with a different value (empty
# included) would reach `up` while every later wrapper and raw `docker compose` used the export.
kit_check_exported_options() {
    local engine_opt="$1" template_opt="$2"
    if [ "${DATABASE_ENGINE+set}" = set ] && [ -z "$DATABASE_ENGINE" ]; then
        kit_die "DATABASE_ENGINE is exported but empty in this shell. Unset it" \
            "(unset DATABASE_ENGINE) or give it a value (postgresql or mssql)."
    fi
    if [ -n "$engine_opt" ] && [ "${DATABASE_ENGINE+set}" = set ] &&
        [ "$DATABASE_ENGINE" != "$engine_opt" ]; then
        kit_die "--database-engine $engine_opt conflicts with DATABASE_ENGINE=$DATABASE_ENGINE" \
            "exported in this shell, which later commands would use. Unset it or make them match."
    fi
    if [ -n "$template_opt" ] && [ "${DATABASE_TEMPLATE+set}" = set ] &&
        [ "$DATABASE_TEMPLATE" != "$template_opt" ]; then
        kit_die "--template $template_opt conflicts with DATABASE_TEMPLATE='$DATABASE_TEMPLATE'" \
            "exported in this shell, which later commands would use. Unset it or make them match."
    fi
}

# kit_check_project_resolved [NAME=value | -NAME ...] -- after kit_compose_model, with the same values: with
# KIT_PROJECT_NAME=edfi-pilot$SUFFIX and SUFFIX empty, not set or set below that line, Compose resolves
# edfi-pilot, which can be another copy of the kit on this host. reset always calls this, before it deletes
# anything. start calls it on SQL Server only: a PostgreSQL .env like that has always started, and must keep
# working. It isn't part of the model because it needs reads of its own. Assert-KitProjectResolved in lib.ps1
# does the same.
# shellcheck disable=SC2120  # the per-call values are optional; reset passes none
kit_check_project_resolved() {
    ! _kit_project_incomplete "$KIT_MODEL_PROJECT" "$@" ||
        kit_die "Compose resolved project '$KIT_MODEL_PROJECT', which may belong to another copy of the" \
            "kit: KIT_PROJECT_NAME (or COMPOSE_PROJECT_NAME) is empty, uses a variable that isn't set, is" \
            "empty or is set below it in .env, or isn't read from .env. Write the full name in .env, unset" \
            "what this shell exports for it, and run again. Nothing was changed."
}

# _kit_volume_list_failed <project> [volume] -- kit_die: `docker volume ls` failed for <project>. An
# empty listing must mean "no such volume", never "couldn't look": every caller guards something
# (an engine switch, reset's cleanup, the PostgreSQL 18 check, a fresh .env over existing data).
# The wording is the same as Stop-KitVolumeListError in lib.ps1. It claims nothing about changes,
# because in reset it runs after `down -v`.
_kit_volume_list_failed() {
    local what="the Docker volumes of Compose project '$1'"
    [ -z "${2:-}" ] || what="$what (looking for its $2 volume)"
    kit_die "Could not list $what. Check that Docker is running, then try again."
}

# _kit_project_volume <project> <volume> -- sets KIT_PROJECT_VOLUME to the name of <project>'s
# <volume> volume, or to '' if there is none, matched by both Compose labels (the name alone could
# belong to another project). A failed listing is fatal (_kit_volume_list_failed). Call it directly,
# never inside $(...), where kit_die would end only the subshell.
_kit_project_volume() {
    local out
    out=$(docker volume ls -q \
        --filter "label=com.docker.compose.project=$1" \
        --filter "label=com.docker.compose.volume=$2" 2>/dev/null) || _kit_volume_list_failed "$1" "$2"
    KIT_PROJECT_VOLUME=${out%%$'\n'*}
}

# kit_check_engine_volumes <project> <engine> [start-hint] -- DMS-1740 decision 10: a database
# initialized with one engine can't be reused by the other, so stop (changing nothing) if <project>
# already holds the other engine's database volume. A restart on the matching volume proceeds.
kit_check_engine_volumes() {
    local project="$1" engine="$2" hint="${3:-./start.sh}" other other_label found
    if [ "$engine" = mssql ]; then
        other=db-data
        other_label=PostgreSQL
    else
        other=mssql-data
        other_label="SQL Server"
    fi
    _kit_project_volume "$project" "$other"
    found="$KIT_PROJECT_VOLUME"
    [ -n "$found" ] || return 0
    kit_die "DATABASE_ENGINE selects $engine, but project '$project' already holds a $other_label" \
        "database (volume $found). Switching engines needs a reset, which DELETES that data: run" \
        "./reset.sh, then $hint. Nothing was changed."
}

# kit_check_mssql_required -- after kit_compose_model on a SQL Server model: Compose no longer
# requires these (so stop and reset still parse an older .env), so start does. KIT_MODEL_UNSET_REFERENCE
# is refused here, on SQL Server only: a PostgreSQL .env with an unescaped '$' has always started (with
# the shortened value), and must keep working. It comes before the password checks, which would
# otherwise report a password such as '$Name1' as empty. The host comes first: on another architecture no
# setting helps (FR-PLAT-4). Docker's own architecture is read, not this shell's, because the images run
# there.
kit_check_mssql_required() {
    local arch
    arch=$(docker info --format '{{.Architecture}}' 2>/dev/null) ||
        kit_die "Could not read Docker's architecture (docker info failed). Check that Docker is" \
            "running, then try again. Nothing was started."
    case "$arch" in
        x86_64 | amd64) ;;
        *) kit_die "SQL Server needs an amd64 host, because Microsoft publishes its container image for" \
            "amd64 only; Docker reports '$arch'. On this machine, use PostgreSQL" \
            "(DATABASE_ENGINE=postgresql). Nothing was started." ;;
    esac
    [ "$KIT_MODEL_MSSQL_BASE_IMAGE_SET" = true ] ||
        kit_die "MSSQL_BASE_IMAGE is empty. Copy it from .env.example into .env (it pins the SQL" \
            "Server base image the kit builds its database image from). Nothing was started."
    [ "$KIT_MODEL_SQLCMD_PINS_SET" = true ] ||
        kit_die "SQLCMD_VERSION or SQLCMD_SHA256 is empty. Copy both lines from the \"Pinned images" \
            "and tools\" section of .env.example into .env (they pin the go-sqlcmd release the SQL" \
            "Server tools image adds). Nothing was started."
    [ "$KIT_MODEL_UNSET_REFERENCE" = false ] ||
        kit_die "A value in .env has a '\$' followed by a name that isn't set, so Compose dropped that" \
            "part of it. Write a literal '\$' as '\$\$'; check MSSQL_SA_PASSWORD first. The name isn't" \
            "shown here because it can be part of a password. Nothing was started."
    [ "$KIT_MODEL_MSSQL_SA_PASSWORD_SET" = true ] ||
        kit_die "MSSQL_SA_PASSWORD is empty. Set it in .env (8 to 128 characters, from three of" \
            "uppercase, lowercase, digits and symbols). Nothing was started."
    [ "$KIT_MODEL_MSSQL_SA_PASSWORD_OK" = true ] ||
        kit_die "MSSQL_SA_PASSWORD can't be used. This pilot kit accepts only plain ASCII characters in" \
            "it (no accented letters or emoji); that is the kit's own restriction, not SQL Server's." \
            "It also must not contain a semicolon, a quote or a control character, start with '=', or" \
            "start or end with a space, because the kit puts it into SQL Server connection strings." \
            "Choose another value in .env. If SQL Server has already initialized its database with the" \
            "old value, also run ./reset.sh, which deletes the kit's data. Nothing was started."
    [ "$KIT_MODEL_MSSQL_SA_PASSWORD_STRONG" = true ] ||
        kit_die "MSSQL_SA_PASSWORD doesn't meet SQL Server's rules: it needs 8 to 128 characters, from" \
            "three of uppercase, lowercase, digits and symbols. Choose another value in .env. Nothing" \
            "was started."
    _kit_mssql_db_name_valid "$KIT_MODEL_MSSQL_DB_NAME" ||
        kit_die "MSSQL_DB_NAME must be 1-123 letters (A-Z, a-z), digits or underscores, and not a name" \
            "SQL Server reserves, such as master or model; Compose resolved" \
            "'$KIT_MODEL_MSSQL_DB_NAME'. Set it in .env. Nothing was started."
}

# kit_accept_sql_server_license <option-given:true|false> -- DMS-1740 decision 11: every SQL Server
# start asks; the answer is never stored, and any MSSQL_ACCEPT_EULA already set is ignored. Returns
# only if the license was accepted (the option counts as acceptance); otherwise kit_die.
kit_accept_sql_server_license() {
    local answer
    kit_log "SQL Server is Microsoft software. This kit runs SQL Server Developer edition, licensed for"
    kit_log "development and test only. License terms: $KIT_SQL_SERVER_LICENSE_URL"
    kit_log "(open the entry \"$KIT_SQL_SERVER_LICENSE_ENTRY\")"
    if [ "$1" = true ]; then
        kit_log "License accepted with --accept-sql-server-eula."
        return 0
    fi
    [ -t 0 ] || kit_die "No terminal to ask whether you accept the SQL Server license terms. Read" \
        "them at $KIT_SQL_SERVER_LICENSE_URL and, to accept, add --accept-sql-server-eula to your command."
    printf 'Do you accept the SQL Server license terms? [y/N] '
    read -r answer || answer=""
    case "$answer" in
        y | Y | yes | YES | Yes) return 0 ;;
    esac
    kit_die "The SQL Server license terms were not accepted. Nothing was started."
}

# kit_find_project_without_env -- for reset when .env is missing. Only .env says which project this folder's
# kit uses, and the default name in .env.example can belong to another copy of the kit on this host, whose
# data reset must never delete. So sets KIT_FOUND_PROJECT to, in this order:
#   - the project named by an exported KIT_PROJECT_NAME or COMPOSE_PROJECT_NAME: the user chose it;
#   - the one project with containers started from this folder's compose.yml. Compose records the folder and
#     the Compose files on each container. The folder alone proves nothing: a participant can run another
#     Compose file from it, which is a project of its own;
#   - the default project, if it has no container and no volume, so that there is nothing to delete.
# Anything else is fatal, --force or not: this compose.yml's containers in several projects, a project that
# also has containers from anywhere else, or a default project that isn't empty and that nothing shows to be
# this kit's. A folder that can't be matched (moved, or reached through a link) ends there too, never in a
# deletion.
# Also sets KIT_DEFAULT_PROJECT, the project of the .env that start would create, and leaves KIT_MODEL_* as
# kit_compose_model does. Find-KitProjectWithoutEnv in lib.ps1 does the same.
kit_find_project_without_env() {
    local containers here compose_file project folder files candidate found="" count=0 origin
    local others="" shared=false elsewhere=""
    kit_compose_model -KIT_PROJECT_NAME -COMPOSE_PROJECT_NAME
    # shellcheck disable=SC2034  # read by reset.sh
    KIT_DEFAULT_PROJECT="$KIT_MODEL_PROJECT"
    kit_compose_model
    KIT_FOUND_PROJECT="$KIT_MODEL_PROJECT"
    [ -z "${KIT_PROJECT_NAME:-}${COMPOSE_PROJECT_NAME:-}" ] || return 0

    containers=$(docker ps -a --filter "label=com.docker.compose.project.working_dir" --format \
        '{{.Label "com.docker.compose.project"}}\t{{.Label "com.docker.compose.project.working_dir"}}\t'\
'{{.Label "com.docker.compose.project.config_files"}}' 2>/dev/null) ||
        kit_die "Could not list the Docker containers. Check that Docker is running, then try again." \
            "Nothing was changed."
    here="$KIT_DIR"
    compose_file="$KIT_DIR/compose.yml"
    # In Git Bash, Compose still records a Windows path, and Windows ignores its letter case.
    if command -v cygpath >/dev/null 2>&1; then
        here=$(cygpath -w "$here")
        compose_file=$(cygpath -w "$compose_file")
        shopt -s nocasematch
    fi
    # The files are a comma-separated list: a compose.override.yml, for example, adds an entry.
    while IFS=$'\t' read -r project folder files; do
        [ -n "$project" ] || continue
        if [[ "$folder" == "$here" && ",$files," == *",$compose_file,"* ]]; then
            [[ " $found " != *" $project "* ]] || continue
            found="${found:+$found }$project"
            count=$((count + 1))
        else
            others="$others$project"$'\t'"${files:-$folder}"$'\n'
        fi
    done <<<"$containers"
    shopt -u nocasematch
    candidate="${found:-$KIT_FOUND_PROJECT}"
    while IFS=$'\t' read -r project files; do
        [ "$project" = "$candidate" ] || continue
        shared=true
        [[ ", $elsewhere, " == *", $files, "* ]] || elsewhere="${elsewhere:+$elsewhere, }$files"
    done <<<"$others"

    if [ "$count" -gt 1 ]; then
        kit_die "There is no .env, and the containers started from this folder's compose.yml belong to" \
            "several Compose projects: $found. Nothing was changed. Name the one to delete and run again," \
            "for example: KIT_PROJECT_NAME=${found%% *} ./reset.sh"
    fi
    if [ "$count" -eq 1 ]; then
        [ "$shared" = false ] ||
            kit_die "There is no .env, and Compose project '$found' has containers started from this" \
                "folder's compose.yml and others that were not ($elsewhere), so its data may not be only" \
                "this kit's. Nothing was changed. To delete it anyway, name the project and run again:" \
                "KIT_PROJECT_NAME=$found ./reset.sh"
        KIT_FOUND_PROJECT="$found"
        return 0
    fi
    _kit_existing_volumes "$candidate"
    [ "$shared" = true ] || [ -n "$KIT_EXISTING_VOLUMES" ] || return 0
    origin="it has no containers that show where it came from"
    [ "$shared" = false ] || origin="its containers were started from $elsewhere"
    kit_die "There is no .env to say which Compose project this kit uses, and no container was started from" \
        "this folder's compose.yml ($here). The default project, '$candidate', isn't empty, and it may" \
        "not be this kit's: $origin. Nothing was changed. If this kit had another KIT_PROJECT_NAME, use" \
        "that name below." \
        "To delete the data of '$candidate' anyway, name it and run again:" \
        "KIT_PROJECT_NAME=$candidate ./reset.sh"
}

# kit_project_exists <project> -- succeeds if <project> has a container, running or not, or a volume. A failed
# listing is fatal: it must never read as "nothing there". Call it directly, never in $(...).
kit_project_exists() {
    local containers
    containers=$(docker ps -aq --filter "label=com.docker.compose.project=$1" 2>/dev/null) ||
        kit_die "Could not list the containers of Compose project '$1'. Check that Docker is running, then" \
            "try again. Nothing was changed."
    _kit_existing_volumes "$1"
    [ -n "$containers$KIT_EXISTING_VOLUMES" ]
}

# kit_remove_engine_volumes <project> -- DMS-1740 decision 7: `down -v` removes only volumes a
# selected service mounts, so after it remove whatever is left of either engine's database volume
# and pgAdmin's, matched by both labels.
kit_remove_engine_volumes() {
    local project="$1" vol found
    for vol in db-data mssql-data pgadmin-data; do
        _kit_project_volume "$project" "$vol"
        found="$KIT_PROJECT_VOLUME"
        [ -n "$found" ] || continue
        docker volume rm "$found" >/dev/null || kit_die "could not remove volume $found"
        kit_log "Removed volume $found"
    done
}

# ----------------------------------------------------------------------------------------------
# start.sh building blocks (reusable by any future wrapper)
# ----------------------------------------------------------------------------------------------

# _kit_existing_volumes <project> -- sets KIT_EXISTING_VOLUMES to the names of <project>'s Docker
# volumes, one per line ('' if none), found by the Compose project label (the same set reset.sh
# deletes). A failed listing is fatal (_kit_volume_list_failed); call it directly, never in $(...).
_kit_existing_volumes() {
    KIT_EXISTING_VOLUMES=$(docker volume ls -q --filter "label=com.docker.compose.project=$1" 2>/dev/null) ||
        _kit_volume_list_failed "$1"
}

# kit_check_db_volume -- PostgreSQL 18 images keep the cluster in /var/lib/postgresql/<major>/docker
# and compose.db-postgresql.yml mounts db-data at /var/lib/postgresql; pre-18 images keep it in
# /var/lib/postgresql/data. Changing the image does not migrate anything: an 18 container on a
# volume holding a pre-18 cluster (PG_VERSION at the volume root) would silently initialize a second,
# empty cluster, and a pre-18 image on the new mount would not persist its data in db-data. So stop
# here, before `up` can recreate the db container. Nothing is changed or deleted. Call it after
# kit_compose_model on a PostgreSQL model: the project and image are the model's.
kit_check_db_volume() {
    local project="$KIT_MODEL_PROJECT" image="$KIT_MODEL_DB_IMAGE" major volume pg_version
    [ -n "$image" ] || return 0 # Compose reports the missing variable itself
    major=$(printf '%s' "$image" | sed -nE 's/^([^ ]*\/)?postgres:([0-9]+).*/\2/p')
    if [ -n "$major" ] && [ "$major" -lt 18 ]; then
        kit_die "POSTGRES_IMAGE pins PostgreSQL $major ($image), but this kit mounts" \
            "the database volume for PostgreSQL 18 and later, so the data would not be kept. This looks" \
            "like a beta1 .env, which also pins a beta1 DMS_IMAGE. Note its KIT_PROJECT_NAME if you" \
            "changed it, delete .env and run ./reset.sh --force, then see 'Upgrading from 8.1.0-beta1' in" \
            "docs/troubleshooting.md. Nothing was changed."
    fi
    _kit_project_volume "$project" db-data
    volume="$KIT_PROJECT_VOLUME"
    [ -n "$volume" ] || return 0
    pg_version=$(docker run --rm --entrypoint sh -v "$volume:/pgdata:ro" "$image" \
        -c 'cat /pgdata/PG_VERSION 2>/dev/null; exit 0' 2>/dev/null) ||
        kit_die "Could not inspect the Docker volume $volume with $image to check its PostgreSQL" \
            "version (is the image available and the network up?). Nothing was changed."
    pg_version=$(printf '%s' "$pg_version" | tr -d '\r\n ')
    [ -n "$pg_version" ] || return 0
    kit_die "The Docker volume $volume holds a PostgreSQL $pg_version database in the layout used before" \
        "PostgreSQL 18. The PostgreSQL 18 image in this kit cannot use it and would start an empty" \
        "database next to it. Nothing was changed or deleted. To discard it, run ./reset.sh --force." \
        "If this .env came from beta1, see 'Upgrading from 8.1.0-beta1' in docs/troubleshooting.md first."
}

# _kit_secret_keys -- the variable names in .env.example's secrets: everything under a section whose
# header mentions "secrets", plus any name that looks like a password, secret, or encryption key.
_kit_secret_keys() {
    awk '
        /^# ----------/ { inhdr = !inhdr; if (inhdr) section = ""; next }
        inhdr { section = section " " tolower($0); next }
        /^#/ || /^[[:space:]]*$/ { next }
        {
            key = $0; sub(/=.*/, "", key)
            if (section ~ /secret/ || key ~ /PASSWORD|SECRET|ENCRYPTION_KEY/) print key
        }
    ' "$1"
}

# kit_ensure_env [NAME=value ...] -- see the public API comment above. The values go to the
# kit_compose_model call of a missing .env only, so that start's options decide which engine's
# settings Compose requires there (a SQL Server start never needs PostgreSQL's).
# shellcheck disable=SC2120  # the values are optional; reset passes none
kit_ensure_env() {
    local env_file example_file line key missing default_line volumes secret_keys
    local pg_pw svc_secret ro_secret admin_secret db_key id_key pgadmin_pw mssql_pw
    env_file=$(_kit_env_file)
    example_file="$KIT_DIR/.env.example"
    [ -f "$example_file" ] || kit_die ".env.example not found in $KIT_DIR"

    if [ ! -f "$env_file" ]; then
        # New secrets would not match an existing database or the CS state encrypted with the old
        # keys, so refuse rather than generate them. Nothing is deleted here. With .env missing,
        # kit_compose_model reads .env.example under this shell's environment, so Compose applies its
        # own precedence and normalization (an exported KIT_PROJECT_NAME=PilotA is project pilota).
        kit_compose_model "$@"
        _kit_existing_volumes "$KIT_MODEL_PROJECT"
        volumes=$(printf '%s' "$KIT_EXISTING_VOLUMES" | tr '\n' ' ')
        if [ -n "$volumes" ]; then
            kit_die ".env is missing, but this kit's Docker volumes already exist: ${volumes% }." \
                "Freshly generated secrets would not match the existing database and encrypted CS" \
                "state. Restore the original .env into $KIT_DIR, or run ./reset.sh to DELETE that" \
                "data and start fresh."
        fi
        command -v openssl >/dev/null 2>&1 ||
            kit_die "openssl is required to generate the local secrets but was not found on PATH." \
                "Install it (for example, apt install openssl) and re-run."
        kit_log "No .env found. Creating one from .env.example with freshly generated local secrets."
        # Generate every secret before touching .env, so a failure can't leave a half-written file.
        pg_pw=$(kit_generate_secret 32 safe) || kit_die "could not generate POSTGRES_PASSWORD"
        svc_secret=$(kit_generate_secret 48 full) ||
            kit_die "could not generate CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET"
        ro_secret=$(kit_generate_secret 48 full) ||
            kit_die "could not generate CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET"
        admin_secret=$(kit_generate_secret 48 full) ||
            kit_die "could not generate CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET"
        db_key=$(kit_generate_secret 32 safe) ||
            kit_die "could not generate CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY"
        id_key=$(openssl rand -base64 32 | tr -d '\n')
        [ -n "$id_key" ] || kit_die "could not generate CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY"
        pgadmin_pw=$(kit_generate_secret 32 safe) || kit_die "could not generate PGADMIN_DEFAULT_PASSWORD"
        # The safe pool already meets SQL Server's sa password rule (three of four character classes).
        mssql_pw=$(kit_generate_secret 32 safe) || kit_die "could not generate MSSQL_SA_PASSWORD"

        # Owner-only from the start: .env holds secrets, and cp would keep the template's mode.
        (umask 077 && cp "$example_file" "$env_file") || kit_die "could not create $env_file"
        chmod 600 "$env_file" 2>/dev/null || true

        kit_env_set POSTGRES_PASSWORD "$pg_pw"
        kit_env_set CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET "$svc_secret"
        kit_env_set CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET "$ro_secret"
        kit_env_set CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET "$admin_secret"
        kit_env_set CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY "$db_key"
        kit_env_set CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY "$id_key"
        kit_env_set PGADMIN_DEFAULT_PASSWORD "$pgadmin_pw"
        kit_env_set MSSQL_SA_PASSWORD "$mssql_pw"

        kit_log "Generated local secrets for POSTGRES_PASSWORD, CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET,"
        kit_log "CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET, CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET,"
        kit_log "CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY,"
        kit_log "CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY, PGADMIN_DEFAULT_PASSWORD, and MSSQL_SA_PASSWORD."
        kit_log "Values are never printed; see $env_file if you need one of them."
        return 0
    fi

    missing=""
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            \#* | "") continue ;;
        esac
        key=${line%%=*}
        [ -n "$key" ] || continue
        kit_env_has "$key" || missing="$missing $key"
    done <"$example_file"

    if [ -n "$missing" ]; then
        kit_warn ".env exists but is missing variables present in .env.example:$missing"
        kit_warn "Add them to $env_file (existing values in .env are never changed automatically)."
        kit_warn "Defaults from .env.example (secret defaults are not shown; set your own values):"
        secret_keys=$(_kit_secret_keys "$example_file")
        for key in $missing; do
            if _kit_in_list "$key" "$secret_keys"; then
                kit_warn "  $key=<secret: set your own value>"
                continue
            fi
            default_line=$(grep -E "^${key}=" "$example_file" | head -n1)
            kit_warn "  $default_line"
        done
    fi
}

# kit_check_public_origin -- PUBLIC_ORIGIN must carry the same port as HTTPS_PORT (none, or :443,
# for 443). Otherwise the printed URLs, the saved credential files, and the CORS origins all point
# at the wrong port. Call it after kit_compose_model: both values are the model's, as Compose resolves
# them (quotes, inline comments, defaults and exported values included).
kit_check_public_origin() {
    local port="$KIT_MODEL_HTTPS_PORT" origin="$KIT_MODEL_PUBLIC_ORIGIN" trimmed explicit effective
    local base expected
    trimmed="${origin%/}"
    explicit=""
    base="$trimmed"
    case "$trimmed" in
        *:[0-9]*)
            explicit="${trimmed##*:}"
            case "$explicit" in
                *[!0-9]*) explicit="" ;;
                *) base="${trimmed%:*}" ;;
            esac
            ;;
    esac
    effective="${explicit:-443}"
    [ "$effective" = "$port" ] && return 0
    expected="$base"
    [ "$port" = "443" ] || expected="$base:$port"
    kit_die "HTTPS_PORT is $port but PUBLIC_ORIGIN is $origin, which implies port $effective." \
        "Set PUBLIC_ORIGIN=$expected in $(_kit_env_file) (or change HTTPS_PORT to match)."
}

# _kit_ports_differ <var> <port> <other-var> <other-port> -- kit_die if the ports are equal. Port 0 and a
# range (8000-8010) never collide: Docker picks a free port for each.
_kit_ports_differ() {
    case "$2" in 0 | *-*) return 0 ;; esac
    if [ "$2" = "$4" ]; then
        kit_die "$1 and $3 are both $2, but each needs its own port. Change one of them in" \
            "$(_kit_env_file) (or the environment). Nothing was started."
    fi
}

# kit_check_ports_distinct -- two of the kit's own ports set to the same number: kit_check_ports can't see
# that, because neither is in use yet, and Docker refuses the second one only during `up`. Call it after
# kit_compose_model. NGINX publishes HTTPS_PORT and HTTP_PORT on one address, so those two always collide.
# The database port is on 127.0.0.1, so it collides with them only when NGINX is there too or on 0.0.0.0;
# Docker accepts the same port on 127.0.0.2, :: or ::1.
kit_check_ports_distinct() {
    local db_var=POSTGRES_PORT
    [ "$KIT_MODEL_ENGINE" = mssql ] && db_var=MSSQL_PORT
    _kit_ports_differ HTTPS_PORT "$KIT_MODEL_HTTPS_PORT" HTTP_PORT "$KIT_MODEL_HTTP_PORT"
    case "$KIT_MODEL_NGINX_ADDRESS" in
        127.0.0.1 | 0.0.0.0 | "")
            _kit_ports_differ HTTPS_PORT "$KIT_MODEL_HTTPS_PORT" "$db_var" "$KIT_MODEL_DB_PORT"
            _kit_ports_differ HTTP_PORT "$KIT_MODEL_HTTP_PORT" "$db_var" "$KIT_MODEL_DB_PORT"
            ;;
    esac
}

# _kit_port_in_use <host> <port> -- true if something already accepts TCP connections there. A
# connect-and-close probe: it binds nothing and changes nothing. Uses bash's /dev/tcp, so it needs no
# extra tools (works in Git Bash); a 2-second cap applies where `timeout` exists.
_kit_port_in_use() {
    local host="$1" port="$2"
    if command -v timeout >/dev/null 2>&1; then
        # shellcheck disable=SC2016  # $1/$2 expand in the inner bash, by design
        timeout 2 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" 2>/dev/null
    else
        (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null
    fi
}

# _kit_held_ports <project> -- sets KIT_HELD_PORTS to the host ports that <project>'s running nginx and db
# containers publish, one "address port" per line. If Docker can't list them, that is fatal: read as "none",
# it would report the kit's own ports as taken. Call it directly, never in $(...).
_kit_held_ports() {
    local service ids ports
    KIT_HELD_PORTS=""
    for service in nginx db; do
        ids=$(docker ps -q --filter "label=com.docker.compose.project=$1" \
            --filter "label=com.docker.compose.service=$service" 2>/dev/null) || _kit_held_ports_failed "$1"
        [ -n "$ids" ] || continue
        # shellcheck disable=SC2086  # one argument per container id
        ports=$(docker inspect --format \
            '{{range .NetworkSettings.Ports}}{{range .}}{{println .HostIp .HostPort}}{{end}}{{end}}' \
            $ids 2>/dev/null) || _kit_held_ports_failed "$1"
        KIT_HELD_PORTS="$KIT_HELD_PORTS$ports"$'\n'
    done
}

_kit_held_ports_failed() {
    kit_die "Could not read the ports of the running containers of Compose project '$1'. Check" \
        "that Docker is running, then try again. Nothing was started."
}

# _kit_port_held <host> <port> -- succeeds if KIT_HELD_PORTS has the port on that address or on all of them.
_kit_port_held() {
    grep -qxF -e "$1 $2" -e "0.0.0.0 $2" -e ":: $2" <<<"$KIT_HELD_PORTS"
}

# kit_check_ports -- fail before `docker compose up` if a host port the kit publishes is taken,
# instead of leaving the user with Compose's bind error after images have been pulled and built.
# A port the kit's own running nginx or db holds is skipped, so re-running start against a running stack
# still exits 0. Either one's: Compose stops every container it replaces before it starts the new ones, so
# the two can exchange ports. A changed port is probed even while its service runs, because Compose would
# remove the working container before it found the new port taken. Each port is probed at the address it is
# published on: NGINX's at BIND_ADDRESS (127.0.0.1 when that is 0.0.0.0, :: or empty), and the database port
# at 127.0.0.1, where compose.db-*.yml always publish it, whatever BIND_ADDRESS is. A listener bound only to
# some other interface is not detected; Compose then reports it. A range (HTTP_PORT=8000-8010) isn't probed:
# Docker picks a free port from it.
#
# Call it after kit_compose_model: the project, the ports and the NGINX address are the ones Compose
# resolved (exported and interpolated values included), so what is probed is what `up` binds. The
# database port's variable is POSTGRES_PORT or MSSQL_PORT by engine.
kit_check_ports() {
    local project="$KIT_MODEL_PROJECT" nginx_host="$KIT_MODEL_NGINX_ADDRESS" conflicts="" entry var
    local rest port host db_var=POSTGRES_PORT
    [ "$KIT_MODEL_ENGINE" = mssql ] && db_var=MSSQL_PORT
    case "$nginx_host" in 0.0.0.0 | "" | "::") nginx_host="127.0.0.1" ;; esac
    _kit_held_ports "$project"
    # VAR:port:host -- the host last, since an IPv6 BIND_ADDRESS contains colons.
    for entry in \
        "HTTPS_PORT:$KIT_MODEL_HTTPS_PORT:$nginx_host" \
        "HTTP_PORT:$KIT_MODEL_HTTP_PORT:$nginx_host" \
        "$db_var:$KIT_MODEL_DB_PORT:127.0.0.1"; do
        var="${entry%%:*}"
        rest="${entry#*:}"
        port="${rest%%:*}"
        host="${rest#*:}"
        [[ "$port" =~ ^[0-9]+-[0-9]+$ ]] && continue
        [[ "$port" =~ ^[0-9]+$ ]] || kit_die "$var must be a port number; Compose resolved '$port'."
        _kit_port_held "$host" "$port" && continue
        if _kit_port_in_use "$host" "$port"; then
            conflicts="$conflicts $var=$port (on $host)"
        fi
    done
    [ -n "$conflicts" ] || return 0
    kit_warn "These host ports are already in use:$conflicts"
    kit_warn "Pick free ports by setting the variable(s) above in $(_kit_env_file), then run start again."
    kit_warn "Example: HTTPS_PORT=8443, HTTP_PORT=8080, PUBLIC_ORIGIN=https://localhost:8443"
    kit_warn "PUBLIC_ORIGIN must carry the same port as HTTPS_PORT (omit the port only for 443)."
    kit_die "port conflict; nothing was started."
}

kit_ensure_certs() {
    local crt="$KIT_DIR/ssl/server.crt" key="$KIT_DIR/ssl/server.key"
    if [ ! -f "$crt" ] || [ ! -f "$key" ]; then
        kit_log "TLS certificate missing; generating a local self-signed certificate."
        "$KIT_DIR/ssl/generate-certificate.sh" ||
            kit_die "certificate generation failed; see ssl/generate-certificate.sh --help"
    fi
}

kit_ensure_dirs() {
    local log_dir
    log_dir=$(kit_env_get LOG_DIR "./logs")
    case "$log_dir" in
        /*) : ;;
        *) log_dir="$KIT_DIR/$log_dir" ;;
    esac
    mkdir -p "$KIT_DIR/.runtime" "$log_dir/nginx" ||
        kit_die "could not create $KIT_DIR/.runtime or $log_dir/nginx"
}

# ----------------------------------------------------------------------------------------------
# Failure diagnosis, used by start.sh (FR-LIFE-9)
# ----------------------------------------------------------------------------------------------

# `docker compose ps --format json` has printed either one JSON object per line, or a single JSON
# array, depending on the Compose version. This normalizes either shape to one object per line. It
# tracks brace depth (skipping braces inside strings) rather than splitting on "},{", because each
# container object itself contains nested objects -- for example one per published port, under
# "Publishers" -- and splitting those apart would separate a container's Health from its Service.
_kit_normalize_json_objects() {
    awk '
        {
            n = length($0)
            for (i = 1; i <= n; i++) {
                c = substr($0, i, 1)
                if (instr) {
                    obj = obj c
                    if (esc) esc = 0
                    else if (c == "\\") esc = 1
                    else if (c == "\"") instr = 0
                    continue
                }
                if (c == "{") depth++
                if (depth > 0) obj = obj c
                if (c == "\"" && depth > 0) instr = 1
                if (c == "}" && depth > 0) {
                    depth--
                    if (depth == 0) {
                        print obj
                        obj = ""
                    }
                }
            }
        }
    '
}

# _kit_json_field <json-object> <field-name> -- a bare grep/sed field extractor (no jq dependency on
# the host), good enough for the flat string/number fields `compose ps --format json` emits.
_kit_json_field() {
    local obj="$1" name="$2" match
    match=$(printf '%s' "$obj" | grep -oE "\"$name\":[[:space:]]*\"[^\"]*\"" | head -n1 || true)
    if [ -n "$match" ]; then
        printf '%s' "$match" | sed -E 's/^"[^"]+":[[:space:]]*"(.*)"$/\1/'
        return 0
    fi
    match=$(printf '%s' "$obj" | grep -oE "\"$name\":[[:space:]]*-?[0-9]+" | head -n1 || true)
    printf '%s' "$match" | sed -E "s/^\"$name\":[[:space:]]*//"
}

# _kit_in_list <item> <newline-separated list> -- true if <item> is exactly one of the lines.
# (Plain lists rather than associative arrays, which macOS's stock Bash 3.2 doesn't have.)
_kit_in_list() {
    [ -n "$1" ] && printf '%s\n' "$2" | grep -qxF -- "$1"
}

# The failure messages `docker compose up --wait` itself prints, in Compose's wording:
#   container <name> has no healthcheck configured
#   container <name> exited (<code>)
#   container <name> is unhealthy
#   service "<service>" didn't complete successfully: exit <code>
# often behind a prefix such as `dependency failed to start: `. Matched case-insensitively, and
# loosely enough to survive small wording changes between Compose versions.
_KIT_WAIT_ERROR_RE='container [^ ]+ (has no healthcheck configured|exited \(-?[0-9]+\)'
_KIT_WAIT_ERROR_RE="$_KIT_WAIT_ERROR_RE"'|is unhealthy)'
_KIT_WAIT_ERROR_RE="$_KIT_WAIT_ERROR_RE"'|service "?[^" ]+"? didn.?t complete successfully'

# Image pull/download failures in `up` output. Compose's raw text for these is a wall of signed CDN
# URLs, so kit_show_up_failure replaces it with one plain message. The timeout wordings only count
# when the same line also mentions a registry/URL/pull, so a service's own timeout isn't mistaken
# for one.
_KIT_PULL_ERROR_RE='failed to copy|pull access denied|error pulling|failed to resolve reference'
_KIT_PULL_ERROR_RE="$_KIT_PULL_ERROR_RE"'|(TLS handshake timeout|i/o timeout).*(pull|registry|https?://|resolve)'
_KIT_PULL_ERROR_RE="$_KIT_PULL_ERROR_RE"'|(pull|registry|https?://|resolve).*(TLS handshake timeout|i/o timeout)'

# _kit_plain_output <file> -- <file> without carriage returns or ANSI color/cursor sequences.
_kit_plain_output() {
    [ -f "$1" ] || return 0
    tr -d '\r' <"$1" | sed "s/$(printf '\033')\[[0-9;?]*[A-Za-z]//g"
}

# _kit_compose_wait_errors <up-output-file> -- the distinct --wait error lines in captured `up`
# output, trimmed, in the order Compose printed them. Prints nothing if there are none.
_kit_compose_wait_errors() {
    _kit_plain_output "$1" | { grep -iE "$_KIT_WAIT_ERROR_RE" || true; } |
        sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | awk '!seen[$0]++'
}

# _kit_last_output_lines <up-output-file> <count> -- the last <count> non-blank lines, trimmed.
_kit_last_output_lines() {
    _kit_plain_output "$1" | { grep -v '^[[:space:]]*$' || true; } | tail -n "$2" |
        sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'
}

# _kit_completion_dependencies -- the services some other service depends on with
# `condition: service_completed_successfully`, one per line, from `docker compose config --format
# json` (which is held in memory only: it contains the interpolated .env secrets). Returns non-zero
# if the configuration couldn't be read, so the caller can tell "none" from "unknown".
_kit_completion_dependencies() {
    local cfg entry_re
    cfg=$(kit_compose config --format json 2>/dev/null) || return 1
    [ -n "$cfg" ] || return 1
    # Each depends_on entry looks like "<service>": {"condition": "...", "required": true, ...}.
    entry_re='"[^"]+":[[:space:]]*\{[^{}]*"condition":[[:space:]]*"service_completed_successfully"'
    printf '%s' "$cfg" | tr -d '\r\n' | { grep -oE "$entry_re" || true; } |
        sed -E 's/^"([^"]+)".*/\1/' | sort -u
    return 0
}

# _kit_container_problem <json-object> <named:0|1> <deps-known:0|1> <completion-deps> -- the reason
# a container looks like a startup failure, or nothing if it looks fine. <named> is 1 if Compose's
# own --wait error named it; <completion-deps> is _kit_completion_dependencies' output.
_kit_container_problem() {
    local obj="$1" named="$2" deps_known="$3" deps="$4" service state health exitcode
    service=$(_kit_json_field "$obj" Service)
    state=$(_kit_json_field "$obj" State)
    health=$(_kit_json_field "$obj" Health)
    exitcode=$(_kit_json_field "$obj" ExitCode)
    if [ "$health" = "unhealthy" ]; then
        printf 'unhealthy'
    elif [ "$state" = "exited" ] && [ -n "$exitcode" ] && [ "$exitcode" != "0" ]; then
        printf 'exited with code %s' "$exitcode"
    elif [ "$state" = "created" ]; then
        printf 'never started (a dependency likely failed or was not satisfied)'
    elif [[ "$service" == init-* ]] && { [ "$state" = "exited" ] || [ "$state" = "running" ]; } &&
        { { [ "$deps_known" = 1 ] && ! _kit_in_list "$service" "$deps"; } ||
            { [ "$deps_known" = 0 ] && [ "$named" = 1 ]; }; }; then
        # A one-shot init step that finished (or is still going) is only a problem if `--wait` was
        # waiting for it to be *healthy* -- which is what Compose does for any service that nothing
        # else waits on with service_completed_successfully.
        if [ "$state" = "exited" ]; then
            printf 'exited with code 0'
        else
            printf 'still running'
        fi
        printf '; Compose --wait may have checked this one-shot service as a long-running one,'
        printf ' because no other service depends on it with'
        printf ' condition: service_completed_successfully'
    elif [ "$named" = 1 ]; then
        printf "named in Compose's error above (state: %s)" "$state"
    fi
}

# kit_compose_failures [up-output-file] -- one "service<TAB>reason" line per failing service, each
# service at most once: first the services Compose's own --wait errors in <up-output-file> name
# (container names map back to services through `docker compose ps -a`, never by trimming the
# name), then any other container that is unhealthy, exited non-zero, never started, or is a
# one-shot init- service --wait likely treated as long-running. Prints nothing (and returns
# success) if nothing can be identified, or if the queries themselves fail.
kit_compose_failures() {
    local up_log="${1:-}" errors="" named_containers="" named_services="" raw objects
    local deps="" deps_known=0 seen="" pass obj service name named reason svc
    if [ -n "$up_log" ]; then
        errors=$(_kit_compose_wait_errors "$up_log")
        named_containers=$(printf '%s\n' "$errors" |
            { grep -oiE 'container [^ ]+ (has no|exited|is unhealthy)' || true; } |
            sed -E 's/^[^ ]+ \/?([^ ]+) .*/\1/')
        named_services=$(printf '%s\n' "$errors" |
            { grep -oiE 'service "?[^" ]+"? didn.?t' || true; } |
            sed -E 's/^[^ ]+ "?([^" ]+)"? .*/\1/')
    fi
    raw=$(kit_compose ps -a --format json 2>/dev/null) || raw=""
    objects=$(printf '%s' "$raw" | _kit_normalize_json_objects)
    if deps=$(_kit_completion_dependencies); then
        deps_known=1
    fi

    # Two passes over the same containers, so the services Compose named are reported first.
    for pass in named other; do
        while IFS= read -r obj; do
            [ -n "$obj" ] || continue
            service=$(_kit_json_field "$obj" Service)
            [ -n "$service" ] || continue
            name=$(_kit_json_field "$obj" Name)
            named=0
            if _kit_in_list "$name" "$named_containers" ||
                _kit_in_list "$service" "$named_services"; then
                named=1
            fi
            { [ "$pass" = named ] && [ "$named" = 1 ]; } ||
                { [ "$pass" = other ] && [ "$named" = 0 ]; } || continue
            _kit_in_list "$service" "$seen" && continue
            reason=$(_kit_container_problem "$obj" "$named" "$deps_known" "$deps")
            [ -n "$reason" ] || continue
            printf '%s\t%s\n' "$service" "$reason"
            seen="$seen"$'\n'"$service"
        done <<<"$objects"
    done

    # A service Compose named by service name that `ps -a` doesn't list at all.
    while IFS= read -r svc; do
        [ -n "$svc" ] || continue
        _kit_in_list "$svc" "$seen" && continue
        printf "%s\tnamed in Compose's error above (no container found)\n" "$svc"
        seen="$seen"$'\n'"$svc"
    done <<<"$named_services"
}

kit_show_failure_logs() {
    local svc="$1"
    kit_log ""
    kit_log "----- last 20 lines of '$svc' -----"
    # `|| true`: a logs failure must not end the failure report early under start.sh's `set -e`.
    kit_compose logs --no-color --tail=20 "$svc" 2>&1 | sed 's/^/  /' || true
    kit_log "Full logs: (cd \"$KIT_DIR\" && docker compose logs $svc)"
}

# kit_show_up_failure <up-output-file> -- what start.sh prints after `up --wait` fails, given that
# command's captured output: Compose's own --wait error lines (or, if none is recognized, its last
# few output lines), then each failing service with its recent logs, then the inspect commands.
kit_show_up_failure() {
    local up_log="$1" errors last failures svc reason
    kit_log ""
    kit_log "Startup did not complete."
    if _kit_plain_output "$up_log" | grep -qiE "$_KIT_PULL_ERROR_RE"; then
        kit_log "Docker couldn't download one or more images. Check your network/proxy (try" \
            "\`docker pull hello-world\`), then re-run start; it is safe to retry."
        return 0
    fi
    errors=$(_kit_compose_wait_errors "$up_log")
    if [ -n "$errors" ]; then
        kit_log "Compose reported:"
        printf '%s\n' "$errors" | sed 's/^/  /'
    else
        last=$(_kit_last_output_lines "$up_log" 5)
        if [ -n "$last" ]; then
            kit_log "Compose did not report a recognized --wait error. Its last output lines were:"
            printf '%s\n' "$last" | sed 's/^/  /'
        else
            kit_log "Compose printed no output."
        fi
    fi
    kit_log ""
    kit_log "Checking service status..."
    failures=$(kit_compose_failures "$up_log" || true)
    if [ -n "$failures" ]; then
        while IFS="$(printf '\t')" read -r svc reason; do
            [ -n "$svc" ] || continue
            kit_log "FAILED: $svc ($reason)"
            kit_show_failure_logs "$svc"
        done <<<"$failures"
    else
        kit_log "Could not identify a failing service from Compose's output or its service status."
    fi
    kit_log ""
    kit_log "Inspect further with:"
    kit_log "  (cd \"$KIT_DIR\" && docker compose ps -a)"
    kit_log "  (cd \"$KIT_DIR\" && docker compose logs)"
}

# ----------------------------------------------------------------------------------------------
# Success output
# ----------------------------------------------------------------------------------------------

# kit_print_urls <engine> <origin> <dms-path-base> <cs-path-base> -- the participant-facing URLs.
# Pass the launch model's KIT_MODEL_PUBLIC_ORIGIN, KIT_MODEL_DMS_PATH_BASE and
# KIT_MODEL_CS_PATH_BASE: as Compose resolves them, they are what the stack serves and what the
# bootstrap credential file holds (raw .env text can be quoted, commented or overridden).
kit_print_urls() {
    local engine="$1" origin="$2" dms_base="$3" cs_base="$4"
    kit_log "  API / Discovery:  $origin/$dms_base"
    kit_log "  Token endpoint:   $origin/$dms_base/oauth/token"
    kit_log "  CS config:       $origin/$cs_base"
    kit_log "  Swagger UI:       $origin/swagger"
    [ "$engine" = postgresql ] && kit_log "  PGAdmin:          $origin/pgadmin"
    return 0
}

# kit_current_template <project> <engine> <fallback> -- the most recent kit.initialization.template
# row, read live from the database so a stale DATABASE_TEMPLATE can't misreport what's actually
# loaded; <fallback> (the model's template) if the query fails, returns no row yet, or returns
# anything but minimal/populated. The query's exit status is checked, not just its output: a failed
# `exec` can print its error on stdout. On SQL Server sqlcmd reads the password from the db
# container's own environment.
kit_current_template() {
    local project="$1" engine="$2" fallback="$3" val
    if [ "$engine" = mssql ]; then
        # shellcheck disable=SC2016  # expanded by the shell inside the db container
        val=$(kit_compose -p "$project" exec -T db sh -c \
            'SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd -C -S 127.0.0.1 -U sa \
             -d "$MSSQL_DB_NAME" -b -h -1 -W -Q "SET NOCOUNT ON;
             IF OBJECT_ID(N'"'"'kit.initialization'"'"', N'"'"'U'"'"') IS NOT NULL
             SELECT TOP 1 template FROM kit.initialization ORDER BY completed_at DESC"' \
            2>/dev/null) || val=""
    else
        # shellcheck disable=SC2016  # expanded by the shell inside the db container
        val=$(kit_compose -p "$project" exec -T db sh -c \
            'psql -U postgres -d "$POSTGRES_DB" -X -tAc "SELECT template FROM kit.initialization
             ORDER BY completed_at DESC LIMIT 1"' 2>/dev/null) || val=""
    fi
    val=$(printf '%s' "$val" | tr -d '\r\n ')
    case "$val" in
        minimal | populated) ;;
        *) val="$fallback" ;;
    esac
    printf '%s' "$val"
}

# kit_stack_running [service] -- true (exit 0) if <service> (default "dms") is currently running.
# Used to fail fast with "run start first" (bootstrap.sh), because `docker compose run --no-deps` starts
# nothing else.
# An optional <project> pins the Compose project (start.sh passes the one it checked).
kit_stack_running() {
    local service="${1:-dms}"
    local -a project_args=()
    [ -n "${2:-}" ] && project_args=(-p "$2")
    kit_compose ${project_args[@]+"${project_args[@]}"} ps --status running --services 2>/dev/null |
        grep -qx "$service"
}
