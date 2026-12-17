#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) that start refuses to switch database engines while the other engine's database
# exists, and leaves .env as it was. Runs the given start command, which must select the other engine, from
# the kit folder. It fails if the command succeeds, or fails for any other reason. The workflow checks
# separately that no container was replaced (assert-containers-unchanged.sh).
#
# One script for both shells: start.ps1 writes its errors to the process's stderr, which only a separate
# process (pwsh -File) lets the caller capture.
#
# Usage: assert-engine-switch-refused.sh <kit-dir> <start-command> [argument ...]    while the stack is up.

set -euo pipefail

usage='usage: assert-engine-switch-refused.sh <kit-dir> <start-command> [argument ...]'
kit_dir=${1:?$usage}
shift
[ $# -gt 0 ] || {
    echo "ERROR: $usage" >&2
    exit 1
}

cd "$kit_dir"
before=$(sha256sum .env)

status=0
output=$("$@" 2>&1 </dev/null) || status=$?
printf '%s\n' "$output"

if [ "$status" -eq 0 ]; then
    echo "FAIL: start switched engines on an existing database."
    exit 1
fi
if ! grep -q 'Switching engines needs a reset' <<<"$output"; then
    echo "FAIL: start failed (exit $status), but not because of the existing database."
    exit 1
fi
if [ "$(sha256sum .env)" != "$before" ]; then
    echo "FAIL: start refused to switch engines, but changed .env."
    exit 1
fi
echo "OK: start refused to switch engines and left .env as it was."
