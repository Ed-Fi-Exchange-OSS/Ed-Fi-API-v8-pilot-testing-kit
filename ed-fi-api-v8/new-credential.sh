#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# Host wrapper (the start/stop/reset/bootstrap scripts are its siblings, but this script
# depends on none of them and is self-contained). Validates arguments locally for fast feedback, then
# hands them, unmodified, to init/new-credential.sh inside the tools container:
#   docker compose run --rm --no-deps --user 0:0 tools sh /init/new-credential.sh ...
# --no-deps so a stopped stack fails with "run start first" instead of being started; --user 0:0 so
# the container can write .runtime/credentials/ (see init/bootstrap.sh for the ownership handling
# init/new-credential.sh reuses). This script's own exit code is whatever that container exits with.

set -euo pipefail

# Git Bash on Windows otherwise rewrites container paths such as /init/... into Windows paths.
export MSYS_NO_PATHCONV=1

# shellcheck disable=SC1007  # CDPATH= intentionally empty: stops `cd` resolving against CDPATH
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

usage() {
    cat <<'EOF'
Usage: ./new-credential.sh --shape sis|assessment|warehouse --name <name>
                            [--claim-set <name>] [--edorg-ids 1,2,3]
                            [--namespace-prefix <prefix>[,<prefix>...]]

  --shape       Required. sis -> SISVendorEdOrgWrite (a kit addition: SISVendor plus write access
                to stateEducationAgency, localEducationAgency, and school), assessment -> AssessmentVendor,
                warehouse -> DataWarehouse.
  --name        Required. Unique. Letters, digits, '.', '_', '-' only; 1-64 characters.
  --claim-set   Optional override of the claim set implied by --shape. Must already exist in CS.
  --edorg-ids   Optional comma-separated education organization ids. Defaults depend on --shape and
                the loaded template: the bootstrapped SEA on minimal, the sample LEA on populated, or
                none for warehouse credentials.
  --namespace-prefix
                Optional comma-separated namespace prefixes (for example uri://acme.example.org),
                added to the defaults (uri://ed-fi.org, plus uri://gbisd.edu on the populated
                template) so this credential can write data under its own namespace. Each must start
                with a scheme and '://', with no spaces; up to 255 characters in total.
EOF
}

SHAPE=""
NAME=""
CLAIM_SET=""
EDORG_IDS=""
NAMESPACE_PREFIX=""

while [ $# -gt 0 ]; do
    case "$1" in
        --shape)
            [ $# -ge 2 ] || { echo "--shape requires a value" >&2; exit 1; }
            SHAPE="$2"
            shift 2
            ;;
        --shape=*) SHAPE="${1#*=}"; shift ;;
        --name)
            [ $# -ge 2 ] || { echo "--name requires a value" >&2; exit 1; }
            NAME="$2"
            shift 2
            ;;
        --name=*) NAME="${1#*=}"; shift ;;
        --claim-set)
            [ $# -ge 2 ] || { echo "--claim-set requires a value" >&2; exit 1; }
            CLAIM_SET="$2"
            shift 2
            ;;
        --claim-set=*) CLAIM_SET="${1#*=}"; shift ;;
        --edorg-ids)
            [ $# -ge 2 ] || { echo "--edorg-ids requires a value" >&2; exit 1; }
            EDORG_IDS="$2"
            shift 2
            ;;
        --edorg-ids=*) EDORG_IDS="${1#*=}"; shift ;;
        --namespace-prefix)
            [ $# -ge 2 ] || { echo "--namespace-prefix requires a value" >&2; exit 1; }
            NAMESPACE_PREFIX="$2"
            shift 2
            ;;
        --namespace-prefix=*) NAMESPACE_PREFIX="${1#*=}"; shift ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1 (see --help)" >&2
            exit 1
            ;;
    esac
done

case "$SHAPE" in
    sis | assessment | warehouse) ;;
    "")
        echo "--shape is required: sis, assessment, or warehouse" >&2
        exit 1
        ;;
    *)
        echo "--shape must be sis, assessment, or warehouse (got '$SHAPE')" >&2
        exit 1
        ;;
esac

if [ -z "$NAME" ]; then
    echo "--name is required" >&2
    exit 1
fi
case "$NAME" in
    *[!A-Za-z0-9._-]*)
        echo "--name may contain only letters, digits, '.', '_', and '-' (got '$NAME')" >&2
        exit 1
        ;;
esac
NAME_LEN=${#NAME}
if [ "$NAME_LEN" -lt 1 ] || [ "$NAME_LEN" -gt 64 ]; then
    echo "--name must be 1-64 characters (got $NAME_LEN)" >&2
    exit 1
fi

if [ -n "$EDORG_IDS" ]; then
    case "$EDORG_IDS" in
        *[!0-9,]* | ,* | *, | *,,*)
            echo "--edorg-ids must be a comma-separated list of numbers (got '$EDORG_IDS')" >&2
            exit 1
            ;;
    esac
fi

if [ -n "$NAMESPACE_PREFIX" ]; then
    # Same rules as init/new-credential.sh: comma-separated, each entry a scheme + '://' + more, no
    # whitespace, at most 255 characters in total.
    if [[ "$NAMESPACE_PREFIX" =~ [[:space:]] ]]; then
        echo "--namespace-prefix must not contain whitespace (got '$NAMESPACE_PREFIX')" >&2
        exit 1
    fi
    if [ "${#NAMESPACE_PREFIX}" -gt 255 ]; then
        echo "--namespace-prefix must be at most 255 characters (got ${#NAMESPACE_PREFIX})" >&2
        exit 1
    fi
    case "$NAMESPACE_PREFIX" in
        ,* | *, | *,,*)
            echo "--namespace-prefix must be a comma-separated list of non-empty prefixes (got '$NAMESPACE_PREFIX')" >&2
            exit 1
            ;;
    esac
    IFS=, read -r -a _prefixes <<<"$NAMESPACE_PREFIX"
    for _p in "${_prefixes[@]}"; do
        if [[ ! "$_p" =~ ^[A-Za-z][A-Za-z0-9+.-]*://[A-Za-z0-9+.:/_~%@-]+$ ]]; then
            echo "--namespace-prefix entries must start with a scheme and '://', such as uri://acme.example.org (got '$_p')" >&2
            exit 1
        fi
    done
fi

if ! docker info >/dev/null 2>&1; then
    echo "Docker does not appear to be running. Start Docker Desktop and try again." >&2
    exit 1
fi

if [ ! -f "$SCRIPT_DIR/.env" ]; then
    echo ".env not found in $SCRIPT_DIR. Copy .env.example to .env first, then run start." >&2
    exit 1
fi

# The tools image tag depends on DATABASE_ENGINE, so take the one Compose resolves for the tools
# service. The resolved configuration holds secrets: it is only piped through sed, never kept. The
# read is the `if` condition so that a failed one reaches the message below: as a plain assignment,
# set -e would end the script there without a word.
if ! TOOLS_IMAGE=$(docker compose --profile tools config tools 2>/dev/null |
    sed -n 's/^    image: //p' | head -n1) || [ -z "$TOOLS_IMAGE" ]; then
    echo "Could not resolve the kit configuration (docker compose config failed); check .env." >&2
    exit 1
fi
if ! docker image inspect "$TOOLS_IMAGE" >/dev/null 2>&1; then
    echo "The tools image ($TOOLS_IMAGE) has not been built yet: run start first." >&2
    exit 1
fi

args=(--shape "$SHAPE" --name "$NAME")
if [ -n "$CLAIM_SET" ]; then
    args+=(--claim-set "$CLAIM_SET")
fi
if [ -n "$EDORG_IDS" ]; then
    args+=(--edorg-ids "$EDORG_IDS")
fi
if [ -n "$NAMESPACE_PREFIX" ]; then
    args+=(--namespace-prefix "$NAMESPACE_PREFIX")
fi

# Pass the kit folder's host path so the container can print an absolute "Saved to:" path (`pwd -W`
# gives the Windows form under Git Bash; plain `pwd` elsewhere).
KIT_HOST_DIR="$(pwd -W 2>/dev/null || pwd)"

# --log-level error: without it, Compose names the text after an unescaped '$' in .env, which can be part
# of a password.
exec docker --log-level error compose run --rm --no-deps --user 0:0 -e "KIT_HOST_DIR=$KIT_HOST_DIR" \
    tools sh /init/new-credential.sh "${args[@]}"
