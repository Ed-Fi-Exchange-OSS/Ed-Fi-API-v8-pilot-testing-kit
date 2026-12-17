#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) of start and reset in situations the smoke jobs never reach, in Bash and in
# PowerShell (FR-LIFE-3):
#   - a .env from 8.1.0-beta1 is recognized, and the message points to the upgrade guide;
#   - reset works without a .env, as that guide has participants do, and deletes both engines' volumes, but
#     never those of another copy of the kit on the same host, which it can't always tell apart by name, or
#     of another Compose file run from the kit folder;
#   - reset deletes nothing unless the project name is written out in full: not when the name in .env uses a
#     variable, whatever its value, and not when an empty exported variable hides that name, because what is
#     left can be another copy's name. start refuses too, on SQL Server only;
#   - the copy of .env that this check makes, secrets included, is never left behind;
#   - start checks a changed port even while the service that uses it is running;
#   - a port range, which start accepts, doesn't make it fail after reset --start has deleted the data;
#   - SQL Server is refused on a host that isn't amd64, by reset --start before it deletes anything;
#   - when start stops before it has saved its engine and template options, its last line is the command to
#     repeat, and repeating it after the fix starts that engine and template.
#
# Starts no stack: the databases are empty volumes with the labels Compose would give them, each kit's
# containers are one that Compose creates but never starts (in one case a small container that only sleeps
# stands in for a running database), and stubs of `docker` answer for another
# architecture and for `docker compose up`. Everything runs in temporary copies of the kit, whose .env.example
# and compose.yml name Compose projects of their own, so a .env or a stack of the checkout is never touched.
#
# Usage: assert-no-stack-cases.sh <kit-dir>    on Linux, with pwsh installed.

set -euo pipefail

kit_dir=${1:?usage: assert-no-stack-cases.sh <kit-dir>}
real_docker=$(command -v docker)
unset DATABASE_ENGINE DATABASE_TEMPLATE COMPOSE_PROJECT_NAME KIT_PROJECT_NAME
unset HTTPS_PORT HTTP_PORT PUBLIC_ORIGIN MSSQL_PORT PILOT_SUFFIX pilot_suffix PILOT_PART PILOT_ON

# The default project, in .env.example, and the one of a second copy of the kit that was given its own name.
default="kit-no-stack-$$"
second="$default-second"
# The project of a Compose file that isn't the kit's.
helper="$default-helper"

containers() { docker ps -aq --filter "label=com.docker.compose.project=$1"; }
volumes() { docker volume ls -q --filter "label=com.docker.compose.project=$1"; }
remove_projects() {
    local project
    for project in "$default" "$second" "$helper"; do
        containers "$project" | xargs -r docker rm -f >/dev/null
        volumes "$project" | xargs -r docker volume rm >/dev/null
        docker network ls -q --filter "label=com.docker.compose.project=$project" |
            xargs -r docker network rm >/dev/null
    done
}

scratch=$(mktemp -d)
# The kit's temporary files go here too, so that check_cases can tell if any is left.
mkdir "$scratch/tmp"
export TMPDIR="$scratch/tmp"
listener=""
cleanup() {
    [ -z "$listener" ] || kill "$listener" 2>/dev/null || true
    remove_projects
    rm -rf "$scratch"
}
trap cleanup EXIT

# The kit under test, and another copy of it.
cp -R "$kit_dir" "$scratch/kit"
cd "$scratch/kit"
rm -f .env
sed -i "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=$default/" .env.example
# compose.yml's own default too: some cases leave the name empty, and Compose then uses that default. If
# reset's check ever failed there, it would delete the data of a real kit on this machine.
sed -i "s/:-edfi-pilot}/:-$default}/" compose.yml
grep -qF "name: \${KIT_PROJECT_NAME:-$default}" compose.yml || {
    echo "ERROR: could not change the default project in compose.yml." >&2
    exit 1
}
cp -R "$scratch/kit" "$scratch/other"

cat >"$scratch/one-container.yml" <<'YAML'
services:
  one:
    image: bash:3.2@sha256:c96e207d53f6a1cd1758e53319fb534940b0715547f0db50b498e36db743015a
YAML

cat >"$scratch/running-db.yml" <<'YAML'
services:
  db:
    image: bash:3.2@sha256:c96e207d53f6a1cd1758e53319fb534940b0715547f0db50b498e36db743015a
    command: sleep 600
    init: true
    ports: ["127.0.0.1:1435:1433"]
YAML

mkdir "$scratch/arm64"
cat >"$scratch/arm64/docker" <<STUB
#!/usr/bin/env bash
if [ "\$*" = "info --format {{.Architecture}}" ]; then echo aarch64; else exec "$real_docker" "\$@"; fi
STUB
chmod +x "$scratch/arm64/docker"

# `up` only says that it was reached. `exec` succeeds too, because start ends with a query to the database,
# and reset.ps1 -Start exits with the code of that last call.
mkdir "$scratch/no-up"
cat >"$scratch/no-up/docker" <<STUB
#!/usr/bin/env bash
for arg in "\$@"; do
    case "\$arg" in
        up) echo "reached docker compose up"; exit 0 ;;
        exec) exit 0 ;;
    esac
done
exec "$real_docker" "\$@"
STUB
chmod +x "$scratch/no-up/docker"

failed=0
fail() {
    echo "FAIL: $*"
    failed=1
}

# create_volumes <project> -- an empty database volume for each engine, labelled as Compose labels them.
create_volumes() {
    local volume
    for volume in db-data mssql-data; do
        docker volume create --label "com.docker.compose.project=$1" \
            --label "com.docker.compose.volume=$volume" "$1_$volume" >/dev/null
    done
}

# create_container <project> <folder> [service] -- a container of <project> that Compose records as started
# from the compose.yml of the kit in <folder>. It is a small service from a second file, which Compose lists
# next to compose.yml, so no image of the kit is pulled. Another service name adds one to the project instead
# of replacing the first.
create_container() {
    sed "s/^  one:/  ${3:-one}:/" "$scratch/one-container.yml" >"$2/one-container.yml"
    (cd "$2" && docker compose -p "$1" --env-file .env.example -f compose.yml -f one-container.yml \
        create "${3:-one}" >/dev/null 2>&1)
    rm "$2/one-container.yml"
}

# create_helper <project> -- a container of <project> started from the kit folder, but not from compose.yml.
create_helper() {
    cp "$scratch/one-container.yml" helper.yml
    docker compose -p "$1" -f helper.yml create >/dev/null 2>&1
    rm helper.yml
}

# expect_container <project> -- the project must still have a container.
expect_container() {
    [ -n "$(containers "$1")" ] || fail "the container of project $1 was deleted."
}

# expect_kept <project> -- both of the project's volumes must still exist.
expect_kept() {
    [ "$(volumes "$1" | wc -l)" -eq 2 ] || fail "the data of project $1 was deleted."
}

# create_credentials -- a bootstrap and an integration credential file in both copies of the kit.
create_credentials() {
    local folder
    for folder in . "$scratch/other"; do
        mkdir -p "$folder/.runtime/credentials"
        echo kept >"$folder/.runtime/bootstrap-credentials.json"
        echo kept >"$folder/.runtime/credentials/sis.json"
    done
}

# expect_both_kept -- both projects' volumes and containers, and both copies' credential files, must still
# exist.
expect_both_kept() {
    local file
    expect_kept "$default"
    expect_kept "$second"
    expect_container "$default"
    expect_container "$second"
    for file in {.,"$scratch/other"}/.runtime/{bootstrap-credentials.json,credentials/sis.json}; do
        [ -f "$file" ] || fail "the credential file $file was deleted."
    done
}

# expect_reset <project> <command> [argument ...] -- the command must succeed and leave nothing of <project>.
expect_reset() {
    local project="$1" had_env=false
    shift
    [ ! -e .env ] || had_env=true
    run "$@"
    if [ "$status" -ne 0 ]; then
        fail "reset failed (exit $status): $*"
        printf '%s\n' "$output"
    elif [ -n "$(containers "$project")$(volumes "$project")" ]; then
        fail "reset left containers or volumes of project $project."
    elif [ "$had_env" = false ] && [ -e .env ]; then
        fail "reset created a .env; that is start's to do."
    else
        echo "OK: reset deleted project $project"
    fi
}

# run <command> [argument ...] -- runs it with no terminal, and sets $output and $status.
run() {
    status=0
    output=$("$@" 2>&1 </dev/null) || status=$?
}

# expect_refusal <text> <command> [argument ...] -- the command must fail with <text> in its output.
expect_refusal() {
    local text="$1"
    shift
    run "$@"
    if [ "$status" -ne 0 ] && grep -qF -- "$text" <<<"$output"; then
        echo "OK: refused with '$text'"
    else
        fail "expected a refusal with '$text' from: $*; got exit $status and:"
        printf '%s\n' "$output"
    fi
}

# expect_up <command> [argument ...] -- the command must succeed and reach `docker compose up`, a stub here.
expect_up() {
    PATH="$scratch/no-up:$PATH" run "$@"
    if [ "$status" -eq 0 ] && grep -qF "reached docker compose up" <<<"$output"; then
        echo "OK: start went on to docker compose up"
    else
        fail "expected to reach docker compose up from: $*; got exit $status and:"
        printf '%s\n' "$output"
    fi
}

# expect_nothing_deleted <command> [argument ...] -- the command must succeed, say that it deleted nothing
# instead of reporting a reset, and keep .runtime/.
expect_nothing_deleted() {
    mkdir -p .runtime
    echo kept >.runtime/bootstrap-credentials.json
    run "$@"
    if [ "$status" -ne 0 ] || ! grep -q '^Nothing was deleted: ' <<<"$output" ||
        grep -q 'Reset complete' <<<"$output"; then
        fail "expected success and 'Nothing was deleted' from: $*; got exit $status and:"
        printf '%s\n' "$output"
    elif [ ! -f .runtime/bootstrap-credentials.json ]; then
        fail "reset deleted .runtime although it found no data."
    else
        echo "OK: reset said that it deleted nothing"
    fi
    rm -f .runtime/bootstrap-credentials.json
}

# expect_repeat <text> <command-line> -- the command line must fail with <text> in its output, and the last
# line printed must say to repeat that same command line.
expect_repeat() {
    expect_refusal "$1" "${run_line[@]}" "$2"
    if [ "$(tail -n 1 <<<"$output" | sed 's/.* repeat them: //')" != "$2" ]; then
        fail "the last line doesn't say to repeat '$2':"
        printf '%s\n' "$output"
    fi
}

# hold_port <port> -- accepts connections on 127.0.0.1:<port> until release_port.
hold_port() {
    python3 -m http.server "$1" --bind 127.0.0.1 >/dev/null 2>&1 &
    listener=$!
    for _ in $(seq 1 50); do
        (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && return 0
        sleep 0.1
    done
    fail "could not listen on port $1."
}
release_port() {
    kill "$listener"
    wait "$listener" 2>/dev/null || true
    listener=""
}

# check_cases -- every case, with the commands in the arrays start, start_mssql, reset and reset_start. In
# start_options, a command line that run_line can run, both of start's options differ from a new .env's.
check_cases() {
    echo "- a .env from 8.1.0-beta1"
    # beta1 had the same settings under CMS_* names.
    sed 's/^CONFIGURATION_SERVICE_/CMS_/' .env.example >.env
    expect_refusal "This looks like a beta1 .env" "${start[@]}"
    expect_refusal "This looks like a beta1 .env" "${reset[@]}"

    echo "- a later .env that lacks a variable isn't taken for beta1's"
    grep -v '^CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY=' .env.example >.env
    expect_refusal "CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY must be set in .env." "${start[@]}"
    rm .env

    echo "- no .env, and this folder's kit has the default project"
    create_volumes "$default"
    create_container "$default" .
    expect_refusal ".env is missing, but this kit's Docker volumes already exist" "${start[@]}"
    expect_kept "$default"
    expect_reset "$default" "${reset[@]}"

    echo "- no .env, and another copy of the kit has the default project"
    create_volumes "$default"
    create_container "$default" "$scratch/other"
    expect_refusal "its containers were started from $scratch/other" "${reset[@]}"
    expect_kept "$default"
    create_volumes "$second"
    create_container "$second" .
    expect_refusal "would create a .env for Compose project '$default', not for '$second'" "${reset_start[@]}"
    expect_kept "$second"
    expect_reset "$second" "${reset[@]}"
    expect_kept "$default"

    echo "- no .env, and one project has containers from both folders"
    create_container "$default" . two
    expect_refusal "from this folder's compose.yml and others that were not" "${reset[@]}"
    expect_kept "$default"
    remove_projects

    echo "- no .env, and this folder has containers of two projects"
    create_volumes "$default"
    create_container "$default" .
    create_container "$second" .
    expect_refusal "belong to several Compose projects" "${reset[@]}"
    expect_kept "$default"
    remove_projects

    echo "- no .env, and no container to show whose the default project's data is"
    create_volumes "$default"
    expect_refusal "it has no containers that show where it came from" "${reset[@]}"
    expect_kept "$default"
    KIT_PROJECT_NAME="$default" expect_reset "$default" "${reset[@]}"

    echo "- no .env, and the kit's data is under a name that reset can't know"
    create_volumes "$second"
    expect_nothing_deleted "${reset[@]}"
    KIT_PROJECT_NAME="$default-mistyped" expect_nothing_deleted "${reset[@]}"
    expect_kept "$second"
    KIT_PROJECT_NAME="$second" expect_reset "$second" "${reset[@]}"

    echo "- no .env, and another Compose file was run from this folder"
    create_volumes "$helper"
    create_helper "$helper"
    expect_nothing_deleted "${reset[@]}"
    create_volumes "$default"
    expect_refusal "no container was started from this folder's compose.yml" "${reset[@]}"
    expect_kept "$default"
    create_container "$default" .
    expect_reset "$default" "${reset[@]}"
    expect_kept "$helper"
    expect_container "$helper"

    echo "- no .env, and another Compose file was run from this folder under the default project's name"
    create_helper "$default"
    expect_refusal "its containers were started from $scratch/kit/helper.yml" "${reset[@]}"
    expect_container "$default"
    remove_projects

    echo "- the project name in .env uses a variable that isn't set"
    local other_kit="which may belong to another copy of the kit, because its name isn't written out in full"
    create_volumes "$default"
    create_volumes "$second"
    # The password's variable differs from the name's only in letter case: neither may hide the other.
    # shellcheck disable=SC2016  # Compose expands these
    sed -e 's/^KIT_PROJECT_NAME=.*/&$PILOT_SUFFIX/' -e 's/^POSTGRES_PASSWORD=.*/&$pilot_suffix/' \
        .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    ! grep -qi pilot_suffix <<<"$output" || fail "reset printed the variable's name."
    PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${reset_start[@]}"
    DATABASE_ENGINE=mssql expect_refusal "$other_kit" "${reset[@]}"
    PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${start_mssql[@]}"
    # With a value in this shell, the name is complete, but the value can be left from another copy's session.
    PILOT_SUFFIX=-second expect_refusal "$other_kit" "${reset[@]}"
    expect_kept "$default"
    expect_kept "$second"
    # Naming the project in the shell settles it.
    KIT_PROJECT_NAME="$second" expect_reset "$second" "${reset[@]}"
    expect_kept "$default"
    KIT_PROJECT_NAME="$default" expect_reset "$default" "${reset[@]}"
    expect_up "${start[@]}"

    echo "- the project name in .env uses a variable that is empty"
    rm -f .env
    create_volumes "$default"
    create_container "$default" "$scratch/other"
    create_volumes "$second"
    create_container "$second" .
    create_credentials
    # shellcheck disable=SC2016  # Compose expands this
    sed 's/^KIT_PROJECT_NAME=.*/&$PILOT_SUFFIX/' .env.example >.env
    PILOT_SUFFIX="" expect_refusal "$other_kit" "${reset[@]}"
    PILOT_SUFFIX="" PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${reset_start[@]}"
    PILOT_SUFFIX="" PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${start_mssql[@]}"
    expect_both_kept
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/PILOT_SUFFIX=\n&$PILOT_SUFFIX/' .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept

    echo "- the project name is complete in .env, but exported empty"
    sed "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=$second/" .env.example >.env
    KIT_PROJECT_NAME="" expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept
    sed "s/^KIT_PROJECT_NAME=.*/&\nCOMPOSE_PROJECT_NAME=$second/" .env.example >.env
    COMPOSE_PROJECT_NAME="" expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept

    echo "- the project name in .env has an empty default for a variable that isn't set"
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/&${PILOT_SUFFIX:-}/' .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept

    echo "- the project name in .env uses a variable that is set below it"
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/&${PILOT_SUFFIX:-}\nPILOT_SUFFIX=-second/' .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${reset_start[@]}"
    PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${start_mssql[@]}"
    expect_both_kept
    # It is empty above the name.
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/PILOT_SUFFIX=\n&$PILOT_SUFFIX\nPILOT_SUFFIX=-second/' .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept
    # The name uses it through another variable. Without its part, the name left is the default project's.
    sed -e "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=\$PILOT_PART\nPILOT_SUFFIX=-second/" \
        -e "s/^KIT_PROJECT_NAME=/PILOT_PART=$default\${PILOT_SUFFIX:-}\n&/" .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept
    # Two variables, and neither changes the name without the other. Then the same, through a third one.
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/&${PILOT_ON:+$PILOT_SUFFIX}\nPILOT_ON=1\nPILOT_SUFFIX=-second/' \
        .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept
    sed -e "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=\$PILOT_PART\nPILOT_ON=1\nPILOT_SUFFIX=-second/" \
        -e "s/^KIT_PROJECT_NAME=/PILOT_PART=$default\${PILOT_ON:+\$PILOT_SUFFIX}\n&/" .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    PATH="$scratch/no-up:$PATH" expect_refusal "$other_kit" "${start_mssql[@]}"
    expect_both_kept

    echo "- the project name in .env is complete, but uses a variable"
    # shellcheck disable=SC2016
    sed 's/^KIT_PROJECT_NAME=.*/PILOT_SUFFIX=-second\n&$PILOT_SUFFIX/' .env.example >.env
    expect_refusal "$other_kit" "${reset[@]}"
    expect_both_kept

    echo "- the project name in .env is written out in full, with uppercase letters"
    sed "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=$default-SECOND/" .env.example >.env
    expect_reset "$second" "${reset[@]}"
    expect_kept "$default"
    expect_container "$default"
    create_volumes "$second"
    create_container "$second" .

    echo "- an empty variable that the project name doesn't use"
    sed "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=$second/" .env.example >.env
    PILOT_SUFFIX="" COMPOSE_PROJECT_NAME="" DOCKER_CONTEXT="" expect_reset "$second" "${reset[@]}"
    expect_kept "$default"
    expect_container "$default"
    rm -rf .env "$scratch/other/.runtime"
    remove_projects

    echo "- only a password in .env uses a variable that isn't set"
    create_volumes "$default"
    # shellcheck disable=SC2016  # Compose expands this
    sed 's/^POSTGRES_PASSWORD=.*/&$pilot_suffix/' .env.example >.env
    expect_reset "$default" "${reset[@]}"
    rm -f .env

    echo "- the copies of .env that those checks made"
    if compgen -G "$TMPDIR/kit-name*" >/dev/null; then
        fail "a copy of .env was left in the temporary folder."
    else
        echo "OK: none is left"
    fi

    echo "- a port changed while the database is running"
    docker compose -p "$default" -f "$scratch/running-db.yml" up -d >/dev/null 2>&1
    expect_up "${run_line[@]}" "$start_options $accept"
    hold_port 1436
    MSSQL_PORT=1436 PATH="$scratch/no-up:$PATH" \
        expect_refusal "already in use: MSSQL_PORT=1436" "${run_line[@]}" "$start_options $accept"
    HTTP_PORT=1436 PATH="$scratch/no-up:$PATH" \
        expect_refusal "already in use: HTTP_PORT=1436" "${run_line[@]}" "$start_options $accept"
    release_port
    # Compose can move a port from one of the kit's containers to the other.
    HTTP_PORT=1435 MSSQL_PORT=1437 expect_up "${run_line[@]}" "$start_options $accept"
    [ -n "$(docker ps -q --filter "label=com.docker.compose.project=$default")" ] ||
        fail "start stopped the running database."
    rm -f .env
    remove_projects

    echo "- port ranges"
    sed -e 's/^HTTP_PORT=.*/HTTP_PORT=8000-8010/' -e 's/^POSTGRES_PORT=.*/POSTGRES_PORT=5435-5440/' \
        -e 's/^HTTPS_PORT=.*/HTTPS_PORT=8443/' \
        -e 's|^PUBLIC_ORIGIN=.*|PUBLIC_ORIGIN=https://localhost:8443|' .env.example >.env
    create_volumes "$default"
    PATH="$scratch/no-up:$PATH" run "${reset_start[@]}"
    if [ "$status" -eq 0 ] && grep -qF "reached docker compose up" <<<"$output"; then
        echo "OK: reset deleted the data, and start went on to docker compose up"
    else
        fail "reset and start don't accept port ranges (exit $status):"
        printf '%s\n' "$output"
    fi
    rm -f .env
    remove_projects

    echo "- SQL Server on an arm64 host"
    create_volumes "$default"
    create_container "$default" .
    DATABASE_ENGINE=mssql PATH="$scratch/arm64:$PATH" \
        expect_refusal "SQL Server needs an amd64 host" "${reset_start[@]}"
    expect_kept "$default"
    remove_projects
    PATH="$scratch/arm64:$PATH" expect_refusal "SQL Server needs an amd64 host" "${start_mssql[@]}"
    rm -f .env

    echo "- start stops before it has saved its options"
    HTTPS_PORT=8443 expect_repeat "HTTPS_PORT is 8443 but PUBLIC_ORIGIN" "$start_options $accept"
    rm -f .env
    HTTP_PORT=443 expect_repeat "HTTPS_PORT and HTTP_PORT are both 443" "$start_options $accept"
    rm -f .env
    expect_repeat "No terminal to ask whether you accept" "$start_options"
    rm -f .env
    create_volumes "$default"
    cp .env.example .env
    expect_refusal "then $start_options. Nothing was changed." "${run_line[@]}" "$start_options"
    rm -f .env
    remove_projects

    echo "- a taken port, then the command that start says to repeat"
    hold_port 1435
    expect_repeat "already in use: MSSQL_PORT=1435" "$start_options $accept"
    release_port
    sed -i 's/^MSSQL_PORT=.*/MSSQL_PORT=1436/' .env
    PATH="$scratch/no-up:$PATH" run "${run_line[@]}" "$(tail -n 1 <<<"$output" | sed 's/.* repeat them: //')"
    if [ "$status" -eq 0 ] && grep -qF "reached docker compose up" <<<"$output" &&
        ! grep -qF "repeat them:" <<<"$output" &&
        grep -qx DATABASE_ENGINE=mssql .env && grep -qx DATABASE_TEMPLATE=populated .env; then
        echo "OK: start went on to docker compose up with SQL Server and the populated template"
    else
        fail "repeating the command didn't start SQL Server with the populated template (exit $status):"
        printf '%s\n' "$output"
    fi
    rm -f .env
}

echo "Bash"
start=(./start.sh)
start_mssql=(./start.sh --database-engine mssql)
reset=(./reset.sh --force)
reset_start=(./reset.sh --force --start)
run_line=(bash -c)
start_options="./start.sh --database-engine mssql --template populated"
accept=--accept-sql-server-eula
check_cases

echo "PowerShell"
start=(pwsh -NoProfile -File ./start.ps1)
start_mssql=(pwsh -NoProfile -File ./start.ps1 -DatabaseEngine mssql)
reset=(pwsh -NoProfile -File ./reset.ps1 -Force)
reset_start=(pwsh -NoProfile -File ./reset.ps1 -Force -Start)
run_line=(pwsh -NoProfile -Command)
start_options="./start.ps1 -DatabaseEngine mssql -Template populated"
accept=-AcceptSqlServerEula
check_cases

[ "$failed" -eq 0 ] || exit 1
echo "OK: every case behaves the same in both shells."
