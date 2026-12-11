#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# The PostgreSQL database adapter. lib.sh sources this file when DATABASE_ENGINE is postgresql (the
# default); db-mssql.sh defines the same kit_db_* functions for SQL Server, so the init scripts stay
# engine-neutral. POSIX sh, like lib.sh. Source it through lib.sh, don't execute it.
#
# Values reach SQL only as psql variables (-v name=value, referenced as :'name'), which psql quotes;
# SQL text is passed through -f, because :'name' interpolation is not available inside -c.

# kit_psql [psql args...]
# The one place that spells out the flags every psql call in this kit must use:
#   -v ON_ERROR_STOP=1  a failed statement stops the script instead of being silently skipped
#   -X                  ignore ~/.psqlrc; the container has none, but this keeps behavior host-independent
#   -q                  no "SET"/row-count chatter mixed into script output
#   -tA                  tuples-only, unaligned; a single-column SELECT prints just the value
# Connection parameters (PGHOST/PGUSER/PGDATABASE/PGPASSWORD) come from the caller's environment;
# kit_db_connect sets them.
kit_psql() {
    psql -v ON_ERROR_STOP=1 -X -q -tA "$@"
}

# kit_db_connect <step>
# Checks this engine's connection variables (dying, naming <step>, if one is missing) and points
# every later database call at the kit's database.
kit_db_connect() {
    require_env "$1" POSTGRES_DB_NAME POSTGRES_PASSWORD
    export PGHOST="${DB_HOST:-db}"
    export PGPORT="${DB_PORT:-5432}"
    export PGUSER=postgres
    export PGDATABASE="$POSTGRES_DB_NAME"
    export PGPASSWORD="$POSTGRES_PASSWORD"
}

# ------------------------------------------------------------------------------------------------
# CS identity (init/identity.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_cs_tables_present -> "t" if CS has created dmscs.OpenIddictApplication and
# dmscs.OpenIddictKey, "f" otherwise.
#
# Table existence and row existence must stay two separate queries. A single query that combines
# to_regclass(...) IS NOT NULL with EXISTS (SELECT ... FROM dmscs."OpenIddictKey") fails to *plan*,
# not just to match, when the table is absent -- the planner resolves every FROM-clause relation
# before evaluating AND short-circuiting, so it errors instead of returning false.
kit_db_cs_tables_present() {
    kit_psql -f - <<'SQL'
SELECT (to_regclass('dmscs."OpenIddictApplication"') IS NOT NULL
        AND to_regclass('dmscs."OpenIddictKey"') IS NOT NULL);
SQL
}

# kit_db_signing_key_active -> "t" if an active OpenIddict signing key exists, "f" otherwise.
kit_db_signing_key_active() {
    kit_psql -f - <<'SQL'
SELECT EXISTS (SELECT 1 FROM dmscs."OpenIddictKey" WHERE "IsActive" = TRUE);
SQL
}

# kit_db_insert_signing_key <key-id> <public-key-base64> <private-key-base64> <encryption-key>
# Inserts an active signing key: the SPKI public key decoded to bytes, and the base64 PKCS#8 private
# key encrypted with the identity encryption key (pgcrypto, which CS's PostgreSQL backend decrypts).
kit_db_insert_signing_key() {
    kit_psql -v kid="$1" -v pub="$2" -v priv="$3" -v enc="$4" -f - <<'SQL'
INSERT INTO dmscs."OpenIddictKey" ("KeyId", "PublicKey", "PrivateKey", "IsActive")
VALUES (:'kid', decode(:'pub', 'base64'), pgp_sym_encrypt(:'priv', :'enc'), TRUE);
SQL
}

# kit_db_client_secret <client-id> -> the client's stored ClientSecret hash, or nothing if the
# client doesn't exist.
kit_db_client_secret() {
    kit_psql -v cid="$1" -f - <<'SQL'
SELECT "ClientSecret" FROM dmscs."OpenIddictApplication" WHERE "ClientId" = :'cid';
SQL
}

# kit_db_upsert_client <client-id> <display-name> <secret-hash> <scope>
# One transaction per client. The initial INSERT is skipped (ON CONFLICT ... DO NOTHING) when the
# client already exists; the UPDATEs after it then apply to every client on every run, which is what
# makes an already-existing client converge to the same roles/scope/permissions/mapper a brand-new
# one gets, without a second code path for "existing" versus "new".
kit_db_upsert_client() {
    kit_psql -v cid="$1" -v name="$2" -v hash="$3" -v scope="$4" -f - <<'SQL'
BEGIN;

INSERT INTO dmscs."OpenIddictApplication"
    ("Id", "ClientId", "ClientSecret", "DisplayName", "Type", "Permissions", "ProtocolMappers")
VALUES (
    gen_random_uuid(), :'cid', :'hash', :'name', 'confidential', ARRAY[:'scope']::varchar[],
    jsonb_build_array(jsonb_build_object(
        'claim.name', 'namespacePrefixes', 'claim.value', 'http://ed-fi.org', 'jsonType.label', 'String'))
)
ON CONFLICT ON CONSTRAINT "UX_OpenIddictApplication_ClientId" DO NOTHING;

UPDATE dmscs."OpenIddictApplication"
SET "ClientSecret" = :'hash'
WHERE "ClientId" = :'cid';

UPDATE dmscs."OpenIddictApplication"
SET "Permissions" = ARRAY[:'scope']::varchar[]
WHERE "ClientId" = :'cid';

UPDATE dmscs."OpenIddictApplication"
SET "ProtocolMappers" = COALESCE("ProtocolMappers", '[]'::jsonb) ||
    jsonb_build_array(jsonb_build_object(
        'claim.name', 'namespacePrefixes', 'claim.value', 'http://ed-fi.org', 'jsonType.label', 'String'))
WHERE "ClientId" = :'cid'
  AND NOT (COALESCE("ProtocolMappers", '[]'::jsonb) @> jsonb_build_array(jsonb_build_object(
        'claim.name', 'namespacePrefixes', 'claim.value', 'http://ed-fi.org', 'jsonType.label', 'String')));

INSERT INTO dmscs."OpenIddictRole" ("Id", "Name")
VALUES (gen_random_uuid(), 'dms-client'), (gen_random_uuid(), 'cms-client')
ON CONFLICT ON CONSTRAINT "UX_OpenIddictRole_Name" DO NOTHING;

INSERT INTO dmscs."OpenIddictClientRole" ("ClientId", "RoleId")
SELECT a."Id", r."Id" FROM dmscs."OpenIddictApplication" a, dmscs."OpenIddictRole" r
WHERE a."ClientId" = :'cid' AND r."Name" IN ('dms-client', 'cms-client')
ON CONFLICT ON CONSTRAINT "PK_OpenIddictClientRole" DO NOTHING;

INSERT INTO dmscs."OpenIddictScope" ("Id", "Name", "Description")
VALUES (gen_random_uuid(), :'scope', :'scope')
ON CONFLICT ON CONSTRAINT "UX_OpenIddictScope_Name" DO NOTHING;

INSERT INTO dmscs."OpenIddictApplicationScope" ("ApplicationId", "ScopeId")
SELECT a."Id", s."Id" FROM dmscs."OpenIddictApplication" a, dmscs."OpenIddictScope" s
WHERE a."ClientId" = :'cid' AND s."Name" = :'scope'
ON CONFLICT ON CONSTRAINT "PK_OpenIddictApplicationScope" DO NOTHING;

COMMIT;
SQL
}

# kit_db_grant_role <client-id> <role>
# Creates <role> if missing and grants it to <client-id>. Idempotent, the same ON CONFLICT pattern
# as the dms-client/cms-client grant in kit_db_upsert_client.
kit_db_grant_role() {
    kit_psql -v cid="$1" -v role="$2" -f - <<'SQL'
BEGIN;

INSERT INTO dmscs."OpenIddictRole" ("Id", "Name")
VALUES (gen_random_uuid(), :'role')
ON CONFLICT ON CONSTRAINT "UX_OpenIddictRole_Name" DO NOTHING;

INSERT INTO dmscs."OpenIddictClientRole" ("ClientId", "RoleId")
SELECT a."Id", r."Id" FROM dmscs."OpenIddictApplication" a, dmscs."OpenIddictRole" r
WHERE a."ClientId" = :'cid' AND r."Name" = :'role'
ON CONFLICT ON CONSTRAINT "PK_OpenIddictClientRole" DO NOTHING;

COMMIT;
SQL
}

# ------------------------------------------------------------------------------------------------
# Schema provisioning (init/provision-schema.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_effective_schema_hash -> the hash stored in dms."EffectiveSchema", or nothing if the table
# doesn't exist yet. Table existence and row existence stay two separate queries, as in
# kit_db_cs_tables_present: a query combining to_regclass(...) with a SELECT FROM the same absent
# table fails to *plan*, not just to not-match.
kit_db_effective_schema_hash() {
    _kesh_exists=$(kit_psql -f - <<'SQL'
SELECT (to_regclass('dms."EffectiveSchema"') IS NOT NULL);
SQL
) || return 1
    [ "$_kesh_exists" = "t" ] || return 0
    kit_psql -f - <<'SQL'
SELECT "EffectiveSchemaHash" FROM dms."EffectiveSchema" LIMIT 1;
SQL
}

# kit_db_provision_dialect -> the api-schema-tools --dialect for this engine.
kit_db_provision_dialect() {
    printf 'pgsql'
}

# kit_db_provision_connection_string -> the connection string api-schema-tools ddl provision uses.
# It carries the password: callers pass it only as that one argument, never log it.
kit_db_provision_connection_string() {
    printf 'Host=%s;Port=%s;Database=%s;Username=postgres;Password=%s' \
        "${DB_HOST:-db}" "${DB_PORT:-5432}" "$POSTGRES_DB_NAME" "$POSTGRES_PASSWORD"
}

# ------------------------------------------------------------------------------------------------
# Data store registration (init/datastore.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_datastore_provider -> CS's provider value for this engine (lowercase; CS rejects
# "PostgreSQL").
kit_db_datastore_provider() {
    printf 'postgresql'
}

# kit_db_datastore_connection_string -> the connection string Ed-Fi API v8 uses for its data, as
# registered in CS. DMS_DB_MAX_POOL_SIZE feeds Npgsql's "Maximum Pool Size", not CS's pool. It
# carries the password: callers put it only in the request body, never in a log line.
kit_db_datastore_connection_string() {
    printf 'host=db;port=5432;username=postgres;password=%s;database=%s;Maximum Pool Size=%s;' \
        "$POSTGRES_PASSWORD" "$POSTGRES_DB_NAME" "$DMS_DB_MAX_POOL_SIZE"
}

# ------------------------------------------------------------------------------------------------
# The initialization marker (init/template.sh, read by smoke-test.sh and new-credential.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_marker_ensure: creates the kit-owned marker table (schema kit, table initialization) if
# it doesn't exist.
kit_db_marker_ensure() {
    kit_psql -f - <<'SQL'
CREATE SCHEMA IF NOT EXISTS kit;
CREATE TABLE IF NOT EXISTS kit.initialization (
    template TEXT NOT NULL,
    data_standard_version TEXT NOT NULL,
    content_sha256 TEXT NOT NULL,
    completed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
SQL
}

# kit_db_marker_read -> "<template>|<data standard version>|<content sha256>" from the newest
# marker row, or nothing if there is none.
kit_db_marker_read() {
    kit_psql -f - <<'SQL'
SELECT template || '|' || data_standard_version || '|' || content_sha256
FROM kit.initialization
ORDER BY completed_at DESC
LIMIT 1;
SQL
}

# kit_db_marker_write <template> <data standard version> <content sha256>
kit_db_marker_write() {
    kit_psql -v template="$1" -v ds_version="$2" -v pin="$3" -f - <<'SQL'
INSERT INTO kit.initialization (template, data_standard_version, content_sha256, completed_at)
VALUES (:'template', :'ds_version', :'pin', now());
SQL
}

# kit_db_current_template -> the template in the newest marker row. Fails (nonzero, an error on
# stderr) if the marker table doesn't exist; callers fall back to DATABASE_TEMPLATE.
kit_db_current_template() {
    kit_psql -f - <<'SQL'
SELECT template FROM kit.initialization ORDER BY completed_at DESC LIMIT 1;
SQL
}

# ------------------------------------------------------------------------------------------------
# Verification counts (init/template.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_row_count <descriptor|student|school|school-year-type> -> the table's row count. Only this
# closed list of tables, generated from the DS 5.2 ApiSchema (names confirmed with
# `api-schema-tools ddl emit`); anything else dies.
kit_db_row_count() {
    case "$1" in
        descriptor) kit_psql -c 'SELECT count(*) FROM dms."Descriptor";' ;;
        student) kit_psql -c 'SELECT count(*) FROM edfi."Student";' ;;
        school) kit_psql -c 'SELECT count(*) FROM edfi."School";' ;;
        school-year-type) kit_psql -c 'SELECT count(*) FROM edfi."SchoolYearType";' ;;
        *) die db-postgresql "kit_db_row_count: unknown table key '$1'" ;;
    esac
}
