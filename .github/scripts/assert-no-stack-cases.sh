#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) of start and reset in situations the smoke jobs never reach, in Bash and in
# PowerShell (FR-LIFE-3):
#   - a .env from 8.1.0-beta1 is recognized, and the message points to the upgrade guide;
#   - reset works without a .env, as that guide has participants do, and deletes both engines' volumes;
#   - SQL Server is refused on a host that isn't amd64, by reset --start before it deletes anything.
#
# Starts no stack: the databases are empty volumes with the labels Compose would give them, and another
# architecture is a stub `docker` that answers only that question. Everything runs in a temporary copy of the
# kit, under a Compose project of its own, so a .env or a stack of the checkout is never touched.
#
# Usage: assert-no-stack-cases.sh <kit-dir>    on Linux, with pwsh installed.

set -euo pipefail

kit_dir=${1:?usage: assert-no-stack-cases.sh <kit-dir>}
real_docker=$(command -v docker)
unset DATABASE_ENGINE DATABASE_TEMPLATE COMPOSE_PROJECT_NAME
export KIT_PROJECT_NAME="kit-no-stack-$$"

volumes() { docker volume ls -q --filter "label=com.docker.compose.project=$KIT_PROJECT_NAME"; }

scratch=$(mktemp -d)
cleanup() {
    volumes | xargs -r docker volume rm >/dev/null
    rm -rf "$scratch"
}
trap cleanup EXIT

cp -R "$kit_dir" "$scratch/kit"
cd "$scratch/kit"
rm -f .env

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

# create_volumes -- an empty database volume for each engine, labelled as Compose labels them.
create_volumes() {
    local volume
    for volume in db-data mssql-data; do
        docker volume create --label "com.docker.compose.project=$KIT_PROJECT_NAME" \
            --label "com.docker.compose.volume=$volume" "${KIT_PROJECT_NAME}_$volume" >/dev/null
    done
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

    echo "- no .env, with a database of each engine"
    create_volumes
    expect_refusal ".env is missing, but this kit's Docker volumes already exist" "${start[@]}"
    [ "$(volumes | wc -l)" -eq 2 ] || fail "the refused start deleted a volume."
    run "${reset[@]}"
    if [ "$status" -ne 0 ]; then
        fail "reset failed without a .env (exit $status):"
        printf '%s\n' "$output"
    elif [ -n "$(volumes)" ]; then
        fail "reset without a .env left these volumes: $(volumes | xargs)"
    elif [ -e .env ]; then
        fail "reset created a .env; that is start's to do."
    else
        echo "OK: reset deleted both databases"
    fi

    echo "- SQL Server on an arm64 host"
    create_volumes
    DATABASE_ENGINE=mssql PATH="$scratch/arm64:$PATH" \
        expect_refusal "SQL Server needs an amd64 host" "${reset_start[@]}"
    [ "$(volumes | wc -l)" -eq 2 ] || fail "reset deleted a volume before it refused."
    volumes | xargs -r docker volume rm >/dev/null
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
