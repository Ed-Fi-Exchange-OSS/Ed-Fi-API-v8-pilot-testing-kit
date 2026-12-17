#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) of what stop and reset leave behind. `stopped` fails if a container of the kit's
# Compose project is still running, or if none exists (then nothing was stopped). `removed` fails if any
# container or volume of the project is left. Both look by the project label, not through the current
# configuration, which leaves out what only the other database engine uses.
#
# Usage: assert-stack-down.sh stopped|removed <kit-dir>

set -euo pipefail

usage='usage: assert-stack-down.sh stopped|removed <kit-dir>'
mode=${1:?$usage}
kit_dir=${2:?$usage}

project=$(cd "$kit_dir" && docker compose config --format json | jq -er .name)
filter="label=com.docker.compose.project=$project"
containers=$(docker ps -a --filter "$filter" --format '{{.Names}}: {{.Status}}')

case "$mode" in
    stopped)
        [ -n "$containers" ] || {
            echo "FAIL: project $project has no containers, so there was nothing to stop."
            exit 1
        }
        running=$(docker ps --filter "$filter" --format '{{.Names}}: {{.Status}}')
        if [ -n "$running" ]; then
            printf 'FAIL: still running after stop:\n%s\n' "$running"
            exit 1
        fi
        echo "OK: no container of project $project is running."
        ;;
    removed)
        volumes=$(docker volume ls -q --filter "$filter")
        if [ -n "$containers$volumes" ]; then
            printf 'FAIL: left after reset:\n%s\n%s\n' "$containers" "$volumes"
            exit 1
        fi
        echo "OK: no container or volume of project $project is left."
        ;;
    *)
        echo "ERROR: $usage" >&2
        exit 1
        ;;
esac
