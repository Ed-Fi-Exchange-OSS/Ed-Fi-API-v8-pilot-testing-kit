#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml) that the running API and Configuration Service containers use exactly the
# images pinned in the committed ed-fi-api-v8/.env.example: DMS_IMAGE for `dms` and
# CONFIGURATION_SERVICE_IMAGE for `config`, each a <repository>:<tag>@sha256:<digest> reference.
#
# For each service it prints the container's image reference, its image id and that image's
# RepoDigests, then fails unless the reference equals the pin exactly (tag and digest) and RepoDigests
# contains <repository>@sha256:<digest>.
#
# Usage: assert-image-pins.sh <kit-dir>    run while the stack started from <kit-dir> is up.

set -euo pipefail

kit_dir=${1:?usage: assert-image-pins.sh <kit-dir>}
cd "$kit_dir"
[ -f .env.example ] || {
    echo "ERROR: $kit_dir/.env.example not found." >&2
    exit 1
}

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# The expected pin, as Compose resolves it from .env.example alone: a one-service project in a scratch
# folder, so neither the kit's .env nor an exported value can change what is expected.
expected_pin() {
    local var=$1
    # shellcheck disable=SC2016  # ${VAR:-} is for Compose to resolve, not this shell
    printf 'services:\n  pin:\n    image: ${%s:-}\n' "$var" >"$scratch/compose.yml"
    env -u "$var" docker compose -p kit-ac4-pins --project-directory "$scratch" \
        -f "$scratch/compose.yml" --env-file "$PWD/.env.example" config --images
}

failed=0
fail() {
    echo "FAIL: $*"
    failed=1
}

check_service() {
    local service=$1 var=$2 pin name_tag repository digest cid config_image image_id repo_digests

    pin=$(expected_pin "$var")
    echo "$service: expected $var=$pin"
    if ! [[ "$pin" =~ ^[^@[:space:]]+:[^/:@[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
        fail "$var in .env.example is not a <repository>:<tag>@sha256:<digest> pin."
        return
    fi
    name_tag=${pin%@*}
    repository=${name_tag%:*}
    digest=${pin#*@}

    cid=$(docker compose ps -q "$service")
    if [ -z "$cid" ] || [ "$(printf '%s\n' "$cid" | wc -l)" -ne 1 ]; then
        fail "expected one running '$service' container, found: ${cid:-none}."
        return
    fi
    read -r config_image image_id < <(docker inspect --format '{{.Config.Image}} {{.Image}}' "$cid")
    repo_digests=$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_id")
    echo "$service: container image $config_image"
    echo "$service: image id        $image_id"
    printf '%s\n' "$repo_digests" | sed "s/^/$service: RepoDigests     /"

    [ "$config_image" = "$pin" ] ||
        fail "the '$service' container runs '$config_image', not the pinned '$pin'."
    grep -Fqx -- "$repository@$digest" <<<"$repo_digests" ||
        fail "the '$service' image's RepoDigests do not contain '$repository@$digest'."
}

check_service dms DMS_IMAGE
check_service config CONFIGURATION_SERVICE_IMAGE

if [ "$failed" -ne 0 ]; then
    echo "The running images do not match the .env.example pins."
    exit 1
fi
echo "PASS: dms and config run the images pinned in .env.example."
