#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# init-schema: provisions the DS 5.2 schema (tables, indexes, and the dms.EffectiveSchema marker
# row) into the kit's database (PostgreSQL or SQL Server, by DATABASE_ENGINE) from the staged
# ApiSchema files, using EdFi.Api.SchemaTools (tools image; see tools/README.md for the exact CLI).
# The dialect, connection string and hash query come from the database adapter lib.sh sources.
# Runs after db and config are both healthy -- after CS has already deployed its own schema, to
# avoid concurrent DDL against the same database -- and after init-api-schema has staged the volume
# this mounts read-only.
#
# Idempotent: skips when dms.EffectiveSchema already holds the hash `api-schema-tools hash`
# computes fresh from the staged schema; dies, naming both hashes, when it holds a different one,
# since that state needs a reset (`docker compose down -v`) rather than a re-run.

set -eu

# shellcheck disable=SC1007  # CDPATH= intentionally empty: stops `cd` resolving against CDPATH
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=./lib.sh
. "$SCRIPT_DIR/lib.sh"

STEP_ENV=validate-env
STEP_HASH=compute-hash
STEP_CHECK=check-existing
STEP_PROVISION=provision
STEP_VERIFY=verify

kit_db_connect "$STEP_ENV"

# DB_HOST/DB_PORT (read by the adapter) and API_SCHEMA_PATH default to the compose values but are
# overridable, so this script can be run against a local database and a local staged schema without
# a container.
API_SCHEMA_PATH="${API_SCHEMA_PATH:-/app/ApiSchema}"
SCHEMA_FILE="$API_SCHEMA_PATH/Packages/EdFi.DataStandard52.ApiSchema/ApiSchema.json"

[ -f "$SCHEMA_FILE" ] || die "$STEP_ENV" "staged ApiSchema.json not found at $SCHEMA_FILE"

# ------------------------------------------------------------------------------------------------
# Step a: the expected effective hash, computed fresh from the staged schema on every run.
# `api-schema-tools hash` writes its progress to stdout alongside the "Effective schema hash: ..."
# line (and Serilog lines to stderr; tools/README.md), so the line is picked out by prefix rather
# than assuming the digest is the only thing on stdout.
# ------------------------------------------------------------------------------------------------

HASH_OUTPUT=$(api-schema-tools hash "$SCHEMA_FILE") \
    || die "$STEP_HASH" "api-schema-tools hash failed on $SCHEMA_FILE"
EXPECTED_HASH=""
while IFS= read -r _hash_line; do
    case "$_hash_line" in
        "Effective schema hash: "*)
            EXPECTED_HASH=${_hash_line#"Effective schema hash: "}
            ;;
    esac
done <<EOF
$HASH_OUTPUT
EOF
[ -n "$EXPECTED_HASH" ] || die "$STEP_HASH" "api-schema-tools hash produced no 'Effective schema hash:' line"
log "$STEP_HASH" "expected effective schema hash: $EXPECTED_HASH"

# ------------------------------------------------------------------------------------------------
# Step b: already provisioned? The adapter prints the stored hash, or nothing when
# dms.EffectiveSchema doesn't exist yet.
# ------------------------------------------------------------------------------------------------

STORED_HASH=$(kit_db_effective_schema_hash)

if [ -n "$STORED_HASH" ]; then
    if [ "$STORED_HASH" = "$EXPECTED_HASH" ]; then
        log "$STEP_CHECK" "dms.EffectiveSchema already holds the expected hash, skipping"
        exit 0
    fi
    die "$STEP_CHECK" \
        "dms.EffectiveSchema holds hash $STORED_HASH, expected $EXPECTED_HASH." \
        "The staged ApiSchema no longer matches what was provisioned into this database." \
        "Reset with 'docker compose down -v' and start again."
fi

log "$STEP_CHECK" "dms.EffectiveSchema not present, provisioning"

# ------------------------------------------------------------------------------------------------
# Step c: provision. The connection string carries the database password. It is passed only as
# api-schema-tools' --connection-string argument, the kit's one accepted exception to "no secrets
# in argv": SchemaTools has no other way to take it, and it stays inside this one-shot container.
# It is never echoed or logged.
#
# --timeout is the limit for each SQL command, in seconds. SchemaTools' default is 300, and on SQL Server
# one batch creates nearly every table, constraint and index, so a slow host could exceed it. The DDL is
# one transaction, so every retry would start over and fail the same way.
# ------------------------------------------------------------------------------------------------

DIALECT=$(kit_db_provision_dialect)
CONNECTION_STRING=$(kit_db_provision_connection_string)

api-schema-tools ddl provision \
    --schema "$SCHEMA_FILE" \
    --connection-string "$CONNECTION_STRING" \
    --dialect "$DIALECT" \
    --create-database \
    --timeout 1800 \
    || die "$STEP_PROVISION" "api-schema-tools ddl provision failed"

log "$STEP_PROVISION" "provisioning complete (dialect $DIALECT)"

# ------------------------------------------------------------------------------------------------
# Step d: verify the stored hash matches what was expected.
# ------------------------------------------------------------------------------------------------

STORED_HASH=$(kit_db_effective_schema_hash)
if [ "$STORED_HASH" != "$EXPECTED_HASH" ]; then
    die "$STEP_VERIFY" \
        "after provisioning, dms.EffectiveSchema holds hash '$STORED_HASH', expected $EXPECTED_HASH"
fi
log "$STEP_VERIFY" "dms.EffectiveSchema hash verified: $EXPECTED_HASH"
