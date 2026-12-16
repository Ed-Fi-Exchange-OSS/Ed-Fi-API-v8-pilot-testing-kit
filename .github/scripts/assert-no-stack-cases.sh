#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) of start and reset in situations the smoke jobs never reach, in Bash and in
# PowerShell (FR-LIFE-3):
#   - a .env from 8.1.0-beta1 is recognized, and the message points to the upgrade guide;
#   - reset works without a .env, as that guide has participants do, and deletes both engines' volumes, but
#     never those of another copy of the kit on the same host, which it can't always tell apart by name;
#   - SQL Server is refused on a host that isn't amd64, by reset --start before it deletes anything.
#
# Starts no stack: the databases are empty volumes with the labels Compose would give them, each kit's
# containers are one that Compose creates but never starts, and another architecture is a stub `docker` that
# answers only that question. Everything runs in temporary copies of the kit, whose .env.example names Compose
# projects of their own, so a .env or a stack of the checkout is never touched.
#
# Usage: assert-no-stack-cases.sh <kit-dir>    on Linux, with pwsh installed.

set -euo pipefail

kit_dir=${1:?usage: assert-no-stack-cases.sh <kit-dir>}
real_docker=$(command -v docker)
unset DATABASE_ENGINE DATABASE_TEMPLATE COMPOSE_PROJECT_NAME KIT_PROJECT_NAME

# The default project, in .env.example, and the one of a second copy of the kit that was given its own name.
default="kit-no-stack-$$"
second="$default-second"

containers() { docker ps -aq --filter "label=com.docker.compose.project=$1"; }
volumes() { docker volume ls -q --filter "label=com.docker.compose.project=$1"; }
remove_projects() {
    local project
    for project in "$default" "$second"; do
        containers "$project" | xargs -r docker rm -f >/dev/null
        volumes "$project" | xargs -r docker volume rm >/dev/null
        docker network ls -q --filter "label=com.docker.compose.project=$project" |
            xargs -r docker network rm >/dev/null
    done
}

scratch=$(mktemp -d)
cleanup() {
    remove_projects
    rm -rf "$scratch"
}
trap cleanup EXIT

# The kit under test, and a folder that stands for another copy of it.
cp -R "$kit_dir" "$scratch/kit"
mkdir "$scratch/other"
cd "$scratch/kit"
rm -f .env
sed -i "s/^KIT_PROJECT_NAME=.*/KIT_PROJECT_NAME=$default/" .env.example

cat >"$scratch/one-container.yml" <<'YAML'
services:
  one:
    image: bash:3.2@sha256:c96e207d53f6a1cd1758e53319fb534940b0715547f0db50b498e36db743015a
YAML

mkdir "$scratch/arm64"
cat >"$scratch/arm64/docker" <<STUB
#!/usr/bin/env bash
if [ "\$*" = "info --format {{.Architecture}}" ]; then echo aarch64; else exec "$real_docker" "\$@"; fi
STUB
chmod +x "$scratch/arm64/docker"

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
# from <folder>. Another service name adds one to the project instead of replacing the first.
create_container() {
    sed "s/^  one:/  ${3:-one}:/" "$scratch/one-container.yml" >"$2/one-container.yml"
    (cd "$2" && docker compose -p "$1" -f one-container.yml create >/dev/null 2>&1)
    rm "$2/one-container.yml"
}

# expect_kept <project> -- both of the project's volumes must still exist.
expect_kept() {
    [ "$(volumes "$1" | wc -l)" -eq 2 ] || fail "the data of project $1 was deleted."
}

# expect_reset <project> <command> [argument ...] -- the command must succeed and leave nothing of <project>.
expect_reset() {
    local project="$1"
    shift
    run "$@"
    if [ "$status" -ne 0 ]; then
        fail "reset failed (exit $status): $*"
        printf '%s\n' "$output"
    elif [ -n "$(containers "$project")$(volumes "$project")" ]; then
        fail "reset left containers or volumes of project $project."
    elif [ -e .env ]; then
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

# check_cases -- every case, with the commands in the arrays start, start_mssql, reset and reset_start.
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
    expect_refusal "has containers started from this folder and from another one" "${reset[@]}"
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

    echo "- SQL Server on an arm64 host"
    create_volumes "$default"
    create_container "$default" .
    DATABASE_ENGINE=mssql PATH="$scratch/arm64:$PATH" \
        expect_refusal "SQL Server needs an amd64 host" "${reset_start[@]}"
    expect_kept "$default"
    remove_projects
    PATH="$scratch/arm64:$PATH" expect_refusal "SQL Server needs an amd64 host" "${start_mssql[@]}"
    rm -f .env
}

echo "Bash"
start=(./start.sh)
start_mssql=(./start.sh --database-engine mssql)
reset=(./reset.sh --force)
reset_start=(./reset.sh --force --start)
check_cases

echo "PowerShell"
start=(pwsh -NoProfile -File ./start.ps1)
start_mssql=(pwsh -NoProfile -File ./start.ps1 -DatabaseEngine mssql)
reset=(pwsh -NoProfile -File ./reset.ps1 -Force)
reset_start=(pwsh -NoProfile -File ./reset.ps1 -Force -Start)
check_cases

[ "$failed" -eq 0 ] || exit 1
echo "OK: every case behaves the same in both shells."
