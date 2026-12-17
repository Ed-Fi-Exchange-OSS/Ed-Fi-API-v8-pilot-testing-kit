#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) that the kit's Bash library works on the oldest Docker Compose the kit accepts.
# The Compose on a runner is always recent, and the library reads the text of `docker compose config`,
# whose layout has changed between versions.
#
# For each engine, it runs the library's own kit_require_compose and kit_compose_model with the minimum
# Compose and with the runner's, and fails unless both read the same values. It also fails if the library
# accepts an older Compose than the one tested here, so the two can't drift apart. Starts no stack.
#
# Compose's messages have changed too: for an unknown DATABASE_ENGINE, the oldest versions name another
# missing file than later ones. So it also checks, with both, that the Bash and the PowerShell library
# recognize that message and name the setting.
#
# Both libraries also have Compose read a copy of .env, to tell whether the project name is written out in
# full, with options and syntax that the kit doesn't use elsewhere. So it checks, with both versions, that they
# accept a name in full, and refuse an empty one and one that uses a variable, whatever its value.
#
# Usage: assert-minimum-compose.sh <kit-dir>    in a checkout without a .env, so .env.example is read.

set -euo pipefail

unset PILOT_SUFFIX KIT_PROJECT_NAME COMPOSE_PROJECT_NAME

# The minimum in kit_require_compose (scripts/lib.sh) and Assert-KitComposeAvailable (scripts/lib.ps1).
minimum=2.22.0
image="docker/compose-bin:v$minimum@sha256:c7f140df9d9a066ecf91f671aa1ec7be59e55f06cf096d4bb7e0d7d4045e6516"

kit_dir=${1:?usage: assert-minimum-compose.sh <kit-dir>}
lib="$kit_dir/scripts/lib.sh"
[ -f "$lib" ] || {
    echo "ERROR: $lib not found." >&2
    exit 1
}

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# A Docker config folder of its own, with the minimum Compose as its plugin. Docker looks there before the
# system-wide plugin folders.
mkdir -p "$scratch/config/cli-plugins"
container=$(docker create "$image" /docker-compose)
docker cp "$container:/docker-compose" "$scratch/config/cli-plugins/docker-compose"
docker rm "$container" >/dev/null

actual=$(DOCKER_CONFIG="$scratch/config" docker compose version --short)
[ "${actual#v}" = "$minimum" ] || {
    echo "ERROR: expected to run Compose $minimum, but Docker ran $actual." >&2
    exit 1
}

# read_model <engine> -- every KIT_MODEL_* value the library reads (it keeps no secret in them).
read_model() (
    # shellcheck source=/dev/null
    . "$lib"
    kit_require_compose
    kit_compose_model "DATABASE_ENGINE=$1"
    set | grep '^KIT_MODEL_'
)

failed=0
for engine in postgresql mssql; do
    echo "$engine: Compose $minimum and $(docker compose version --short)"
    if ! DOCKER_CONFIG="$scratch/config" read_model "$engine" >"$scratch/minimum" ||
        ! read_model "$engine" >"$scratch/current"; then
        echo "FAIL: the library could not read the $engine configuration."
        failed=1
    elif ! diff -u --label "Compose $minimum" --label "this runner's Compose" \
        "$scratch/minimum" "$scratch/current"; then
        echo "FAIL: the library reads different $engine values with Compose $minimum."
        failed=1
    fi
done

# unknown_engine bash|pwsh -- what that shell's library prints when DATABASE_ENGINE is mistyped.
unknown_engine() {
    # shellcheck disable=SC2016  # the inner shells expand these
    case "$1" in
        bash) bash -c '. "$1"; kit_compose_model DATABASE_ENGINE=mysql' - "$lib" ;;
        pwsh) KIT_LIB="${lib%.sh}.ps1" pwsh -NoProfile -Command \
            '. (Resolve-Path $env:KIT_LIB); Get-KitComposeModel -Values @{ DATABASE_ENGINE = "mysql" }' ;;
    esac 2>&1 || true
}

for shell in bash pwsh; do
    echo "Mistyped DATABASE_ENGINE, $shell"
    for config in "$scratch/config" "${DOCKER_CONFIG:-$HOME/.docker}"; do
        output=$(DOCKER_CONFIG="$config" unknown_engine "$shell")
        if ! grep -q 'DATABASE_ENGINE must be postgresql or mssql' <<<"$output"; then
            echo "FAIL: with Compose $(DOCKER_CONFIG="$config" docker compose version --short), it says:"
            printf '%s\n' "$output"
            failed=1
        fi
    done
done

cp -R "$kit_dir" "$scratch/kit"
# write_env <lines> -- the .env of a copy of the kit, with these lines (\n between them) for its project name.
write_env() { sed "s/^KIT_PROJECT_NAME=.*/$1/" "$kit_dir/.env.example" >"$scratch/kit/.env"; }
# project_name bash|pwsh -- what that shell's library says about the project name in that copy.
project_name() {
    # shellcheck disable=SC2016  # the inner shells expand these
    case "$1" in
        bash) bash -c '. "$1"; kit_compose_model; kit_check_project_resolved
            echo "project: $KIT_MODEL_PROJECT"' - "$scratch/kit/scripts/lib.sh" ;;
        pwsh) KIT_LIB="$scratch/kit/scripts/lib.ps1" pwsh -NoProfile -Command '. $env:KIT_LIB
            $model = Get-KitComposeModel; Assert-KitProjectResolved -Model $model
            "project: $($model.Project)"' ;;
    esac 2>&1 || true
}

for shell in bash pwsh; do
    echo "The project name, $shell"
    for config in "$scratch/config" "${DOCKER_CONFIG:-$HOME/.docker}"; do
        # shellcheck disable=SC2016  # Compose expands these
        {
            write_env 'PILOT_PRICE=$PILOT_SUFFIX\nKIT_PROJECT_NAME="kit-name-second" # not $PILOT_SUFFIX'
            full=$(DOCKER_CONFIG="$config" project_name "$shell")
            write_env 'KIT_PROJECT_NAME='
            empty=$(DOCKER_CONFIG="$config" project_name "$shell")
            write_env 'KIT_PROJECT_NAME=kit-name${PILOT_SUFFIX:-}\nPILOT_SUFFIX=-second'
            below=$(DOCKER_CONFIG="$config" project_name "$shell")
            write_env 'PILOT_SUFFIX=-second\nKIT_PROJECT_NAME=kit-name$PILOT_SUFFIX'
            above=$(DOCKER_CONFIG="$config" project_name "$shell")
            named=$(KIT_PROJECT_NAME=kit-name-third DOCKER_CONFIG="$config" project_name "$shell")
        }
        if ! grep -qx 'project: kit-name-second' <<<"$full" ||
            ! grep -qx 'project: kit-name-third' <<<"$named" ||
            ! grep -q "its name isn't written out in full" <<<"$empty" ||
            ! grep -q "its name isn't written out in full" <<<"$below" ||
            ! grep -q "its name isn't written out in full" <<<"$above"; then
            echo "FAIL: with Compose $(DOCKER_CONFIG="$config" docker compose version --short), it says:"
            printf '%s\n' "$full" "$named" "$empty" "$below" "$above"
            failed=1
        fi
    done
done

# accepts <version> -- succeeds if the library accepts <version>, which a stub reports. The stub's variable
# needs a name that kit_require_compose doesn't declare, or it would read that function's local instead.
accepts() (
    # shellcheck source=/dev/null
    . "$lib"
    stub_version=$1
    # shellcheck disable=SC2317,SC2329  # called by kit_require_compose
    docker() { echo "$stub_version"; }
    kit_require_compose
) 2>/dev/null

minor=${minimum#*.}
older="${minimum%%.*}.$((${minor%%.*} - 1)).0"
if ! accepts "$minimum"; then
    echo "FAIL: the library refuses Compose $minimum."
    failed=1
elif accepts "$older"; then
    echo "FAIL: the library accepts Compose $older, which is older than the $minimum tested here."
    failed=1
fi

[ "$failed" -eq 0 ] || exit 1
echo "OK: the library works on Compose $minimum and refuses $older."
