#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) that rerunning start or bootstrap against a running stack replaces none of its
# containers (FR-LIFE-4). `save` records every container of the stack, including the finished init-* ones,
# as "<service> <container id>" lines; `check` fails, showing the difference, if any was added, removed or
# recreated since. A restart keeps the id, so it isn't a difference.
#
# Usage: assert-containers-unchanged.sh save|check <kit-dir> <snapshot-file>    while the stack is up.

set -euo pipefail

usage='usage: assert-containers-unchanged.sh save|check <kit-dir> <snapshot-file>'
mode=${1:?$usage}
kit_dir=${2:?$usage}
snapshot=${3:?$usage}

containers=$(cd "$kit_dir" && docker compose ps -a --no-trunc --format '{{.Service}} {{.ID}}' | sort)
[ -n "$containers" ] || {
    echo "ERROR: the stack in $kit_dir has no containers." >&2
    exit 1
}

case "$mode" in
    save)
        printf '%s\n' "$containers" | tee "$snapshot"
        ;;
    check)
        if ! printf '%s\n' "$containers" | diff -u --label before --label after "$snapshot" -; then
            echo "FAIL: the rerun replaced containers of the running stack."
            exit 1
        fi
        echo "OK: all $(printf '%s\n' "$containers" | wc -l) containers are the same as before."
        ;;
    *)
        echo "ERROR: $usage" >&2
        exit 1
        ;;
esac
