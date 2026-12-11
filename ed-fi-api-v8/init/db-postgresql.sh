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
