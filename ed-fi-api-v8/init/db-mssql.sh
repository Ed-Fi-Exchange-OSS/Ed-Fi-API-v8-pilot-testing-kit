#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# The SQL Server database adapter. lib.sh sources this file when DATABASE_ENGINE is mssql; it defines
# the same kit_db_* functions as db-postgresql.sh, so the init scripts stay engine-neutral. POSIX sh,
# like lib.sh. Source it through lib.sh, don't execute it.
#
# The T-SQL is ported from the SQL Server branches of DMS's eng/docker-compose/setup-openiddict.ps1
# and OpenIddict-Crypto.psm1, and matches what CS's SQL Server backend reads.
#
# How values reach SQL. sqlcmd has no bind parameters: $(NAME) in the script is replaced with the
# value of the scripting variable NAME as plain text, before SQL Server parses anything. So:
#   - every value is passed as an environment variable on the sqlcmd command (KIT_SQL_*=... kit_sqlcmd),
#     which sqlcmd exposes as a scripting variable. That keeps secrets out of argv.
#   - every value is checked against a closed character set before it is used (_kit_mssql_check):
#     base64, the fixed client ids, names and scopes, and the reload role, which identity.sh has
#     already validated. Each sits inside an N'...' or '...' literal, and none of these sets contains
#     a quote, so no value can end its literal. Anything else is rejected, naming what was wrong.
#   - kit_sqlcmd refuses a script whose $(NAME) references aren't all set: sqlcmd itself only warns
#     about an undefined variable and runs the statement with the literal text "$(NAME)" in it.
# sqlcmd substitutes only once, so a "$(...)" inside a value is not expanded again.

# kit_sqlcmd < script
# Runs the T-SQL script on stdin against the kit's database as sa, with SET NOCOUNT ON first, and
# prints the result's non-blank lines with trailing spaces removed (the way `psql -tA` output is
# used). The password reaches sqlcmd only through SQLCMDPASSWORD. On a T-SQL error (-b makes it a
# nonzero exit) or an unset scripting variable, prints sqlcmd's output to stderr and returns 1.
#   -C      trust the server certificate (the kit's SQL Server uses its self-signed one)
#   -b      exit nonzero on an error
#   -h -1   no column headers
#   -W      remove trailing spaces
kit_sqlcmd() {
    _ksq_script=$(mktemp "${TMPDIR:-/tmp}/kit-sql.XXXXXX")
    _ksq_output=$(mktemp "${TMPDIR:-/tmp}/kit-sql-out.XXXXXX")
    { printf 'SET NOCOUNT ON;\n'; cat; } >"$_ksq_script"

    # shellcheck disable=SC2016  # a literal "$(NAME)" pattern, not an expansion
    for _ksq_var in $(grep -o '\$([A-Za-z_][A-Za-z0-9_]*)' "$_ksq_script" | tr -d '$()' | sort -u); do
        eval "_ksq_value=\${${_ksq_var}:-}"
        # shellcheck disable=SC2154  # _ksq_value is assigned above via eval
        if [ -z "$_ksq_value" ]; then
            rm -f "$_ksq_script" "$_ksq_output"
            printf 'kit_sqlcmd: scripting variable %s is not set; refusing to run the script\n' \
                "$_ksq_var" >&2
            return 1
        fi
    done

    if ! SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" sqlcmd -S "${DB_HOST:-db}" -U sa -d "$MSSQL_DB_NAME" \
        -C -b -h -1 -W <"$_ksq_script" >"$_ksq_output" 2>&1; then
        cat "$_ksq_output" >&2
        rm -f "$_ksq_script" "$_ksq_output"
        return 1
    fi
    if grep -q 'scripting variable not defined' "$_ksq_output"; then
        cat "$_ksq_output" >&2
        rm -f "$_ksq_script" "$_ksq_output"
        return 1
    fi
    sed -e 's/[[:space:]]*$//' -e '/^$/d' "$_ksq_output"
    rm -f "$_ksq_script" "$_ksq_output"
}

# _kit_mssql_check <description> <value> <allowed-characters>
# Dies unless <value> is non-empty and made only of <allowed-characters> (a bracket-expression body,
# with any "-" last). <description> names the value in the error; the value itself is never logged.
_kit_mssql_check() {
    case "$2" in
        "" | *[!$3]*)
            die db-mssql "$1 is empty or contains characters that can't be passed to SQL Server safely" \
                "(allowed: $3)"
            ;;
    esac
}

_KIT_MSSQL_BASE64='A-Za-z0-9+/='
_KIT_MSSQL_NAME='A-Za-z0-9 _.-'
_KIT_MSSQL_SCOPE='A-Za-z0-9_./:-'

# kit_db_connect <step>
# Checks this engine's connection variables (dying, naming <step>, if one is missing or invalid) and
# that this tools image has sqlcmd.
kit_db_connect() {
    require_env "$1" MSSQL_DB_NAME MSSQL_SA_PASSWORD
    case "$MSSQL_DB_NAME" in
        *[!A-Za-z0-9_]*) die "$1" "MSSQL_DB_NAME may contain only letters, digits and underscores" ;;
    esac
    command -v sqlcmd >/dev/null 2>&1 || die "$1" \
        "sqlcmd is missing: this tools image was built for PostgreSQL." \
        "Rebuild it for SQL Server with docker compose build (./start.sh does this)."
}

# ------------------------------------------------------------------------------------------------
# CS identity (init/identity.sh)
# ------------------------------------------------------------------------------------------------

# kit_db_cs_tables_present -> "t" if CS has created dmscs.OpenIddictApplication and
# dmscs.OpenIddictKey, "f" otherwise.
kit_db_cs_tables_present() {
    kit_sqlcmd <<'SQL'
SELECT CASE WHEN OBJECT_ID(N'dmscs.OpenIddictApplication', N'U') IS NOT NULL
             AND OBJECT_ID(N'dmscs.OpenIddictKey', N'U') IS NOT NULL
            THEN 't' ELSE 'f' END;
SQL
}

# kit_db_signing_key_active -> "t" if an active OpenIddict signing key exists, "f" otherwise.
kit_db_signing_key_active() {
    kit_sqlcmd <<'SQL'
SELECT CASE WHEN EXISTS (SELECT 1 FROM dmscs.OpenIddictKey WHERE IsActive = 1) THEN 't' ELSE 'f' END;
SQL
}

# kit_db_insert_signing_key <key-id> <public-key-base64> <private-key-base64> <encryption-key>
# Inserts an active signing key: the SPKI public key decoded to bytes (BASE64_DECODE, SQL Server
# 2025), and the base64 PKCS#8 private key encrypted with ENCRYPTBYPASSPHRASE. The passphrase must be
# nvarchar and the payload varchar: CS decrypts with an nvarchar parameter and casts the result to
# VARCHAR(8000), so any other pairing decrypts to NULL and every token request fails.
kit_db_insert_signing_key() {
    _kit_mssql_check "the signing key id" "$1" "$_KIT_MSSQL_BASE64"
    _kit_mssql_check "the signing public key" "$2" "$_KIT_MSSQL_BASE64"
    _kit_mssql_check "the signing private key" "$3" "$_KIT_MSSQL_BASE64"
    _kit_mssql_check "CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY (base64 on SQL Server)" "$4" \
        "$_KIT_MSSQL_BASE64"
    KIT_SQL_KID="$1" KIT_SQL_PUB="$2" KIT_SQL_PRIV="$3" KIT_SQL_ENC="$4" kit_sqlcmd <<'SQL'
INSERT INTO dmscs.OpenIddictKey (KeyId, PublicKey, PrivateKey, IsActive)
VALUES (N'$(KIT_SQL_KID)', BASE64_DECODE('$(KIT_SQL_PUB)'),
        ENCRYPTBYPASSPHRASE(N'$(KIT_SQL_ENC)', '$(KIT_SQL_PRIV)'), 1);
SQL
}

# kit_db_client_secret <client-id> -> the client's stored ClientSecret hash, or nothing if the
# client doesn't exist.
kit_db_client_secret() {
    _kit_mssql_check "the client id" "$1" "$_KIT_MSSQL_NAME"
    KIT_SQL_CID="$1" kit_sqlcmd <<'SQL'
SELECT ClientSecret FROM dmscs.OpenIddictApplication WHERE ClientId = N'$(KIT_SQL_CID)';
SQL
}

# kit_db_upsert_client <client-id> <display-name> <secret-hash> <scope>
# One transaction per client (XACT_ABORT, so any error rolls all of it back). The INSERT runs only
# when the client is missing; the UPDATEs after it apply on every run, so an existing client converges
# to the same secret, permissions, mapper, roles and scope a new one gets. Permissions is a JSON
# array string, and the namespacePrefixes mapper is appended to ProtocolMappers only if no element
# already matches it, so a rerun never appends it twice.
kit_db_upsert_client() {
    _kit_mssql_check "the client id" "$1" "$_KIT_MSSQL_NAME"
    _kit_mssql_check "the client display name" "$2" "$_KIT_MSSQL_NAME"
    _kit_mssql_check "the client secret hash" "$3" "$_KIT_MSSQL_BASE64"
    _kit_mssql_check "the client scope" "$4" "$_KIT_MSSQL_SCOPE"
    KIT_SQL_CID="$1" KIT_SQL_NAME="$2" KIT_SQL_HASH="$3" KIT_SQL_SCOPE="$4" kit_sqlcmd <<'SQL'
SET XACT_ABORT ON;
BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictApplication WHERE ClientId = N'$(KIT_SQL_CID)')
    INSERT INTO dmscs.OpenIddictApplication
        (Id, ClientId, ClientSecret, DisplayName, Type, Permissions, ProtocolMappers)
    VALUES (NEWID(), N'$(KIT_SQL_CID)', N'$(KIT_SQL_HASH)', N'$(KIT_SQL_NAME)', N'confidential',
            N'["$(KIT_SQL_SCOPE)"]', N'[]');

UPDATE dmscs.OpenIddictApplication
SET ClientSecret = N'$(KIT_SQL_HASH)'
WHERE ClientId = N'$(KIT_SQL_CID)';

UPDATE dmscs.OpenIddictApplication
SET Permissions = N'["$(KIT_SQL_SCOPE)"]'
WHERE ClientId = N'$(KIT_SQL_CID)';

UPDATE dmscs.OpenIddictApplication
SET ProtocolMappers = JSON_MODIFY(COALESCE(ProtocolMappers, N'[]'), 'append $', JSON_QUERY(
    N'{"claim.name":"namespacePrefixes","claim.value":"http://ed-fi.org","jsonType.label":"String"}'))
WHERE ClientId = N'$(KIT_SQL_CID)'
  AND NOT EXISTS (
      SELECT 1
      FROM OPENJSON(COALESCE(ProtocolMappers, N'[]'))
          WITH (ClaimName NVARCHAR(200) '$."claim.name"',
                ClaimValue NVARCHAR(400) '$."claim.value"',
                JsonTypeLabel NVARCHAR(50) '$."jsonType.label"') AS m
      WHERE m.ClaimName = N'namespacePrefixes' AND m.ClaimValue = N'http://ed-fi.org'
        AND m.JsonTypeLabel = N'String');

IF NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictRole WHERE Name = N'dms-client')
    INSERT INTO dmscs.OpenIddictRole (Id, Name) VALUES (NEWID(), N'dms-client');
IF NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictRole WHERE Name = N'cms-client')
    INSERT INTO dmscs.OpenIddictRole (Id, Name) VALUES (NEWID(), N'cms-client');

INSERT INTO dmscs.OpenIddictClientRole (ClientId, RoleId)
SELECT a.Id, r.Id FROM dmscs.OpenIddictApplication a CROSS JOIN dmscs.OpenIddictRole r
WHERE a.ClientId = N'$(KIT_SQL_CID)' AND r.Name IN (N'dms-client', N'cms-client')
  AND NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictClientRole cr
                  WHERE cr.ClientId = a.Id AND cr.RoleId = r.Id);

IF NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictScope WHERE Name = N'$(KIT_SQL_SCOPE)')
    INSERT INTO dmscs.OpenIddictScope (Id, Name, Description)
    VALUES (NEWID(), N'$(KIT_SQL_SCOPE)', N'$(KIT_SQL_SCOPE)');

INSERT INTO dmscs.OpenIddictApplicationScope (ApplicationId, ScopeId)
SELECT a.Id, s.Id FROM dmscs.OpenIddictApplication a CROSS JOIN dmscs.OpenIddictScope s
WHERE a.ClientId = N'$(KIT_SQL_CID)' AND s.Name = N'$(KIT_SQL_SCOPE)'
  AND NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictApplicationScope x
                  WHERE x.ApplicationId = a.Id AND x.ScopeId = s.Id);

COMMIT TRANSACTION;
SQL
}

# kit_db_grant_role <client-id> <role>
# Creates <role> if missing and grants it to <client-id>, in one transaction. identity.sh has already
# validated the role (no quotes, among others); this also rejects control characters and "$(", so the
# value can't end its literal or reach sqlcmd as anything but text.
kit_db_grant_role() {
    _kit_mssql_check "the client id" "$1" "$_KIT_MSSQL_NAME"
    # shellcheck disable=SC2016  # a literal "$(", not an expansion
    case "$2" in
        "" | *"'"* | *'$('* | *[![:print:]]*)
            die db-mssql "DMS_CLAIMSET_RELOAD_ROLE can't contain quotes, \"\$(\" or control characters" \
                "on SQL Server"
            ;;
    esac
    KIT_SQL_CID="$1" KIT_SQL_ROLE="$2" kit_sqlcmd <<'SQL'
SET XACT_ABORT ON;
BEGIN TRANSACTION;

IF NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictRole WHERE Name = N'$(KIT_SQL_ROLE)')
    INSERT INTO dmscs.OpenIddictRole (Id, Name) VALUES (NEWID(), N'$(KIT_SQL_ROLE)');

INSERT INTO dmscs.OpenIddictClientRole (ClientId, RoleId)
SELECT a.Id, r.Id FROM dmscs.OpenIddictApplication a CROSS JOIN dmscs.OpenIddictRole r
WHERE a.ClientId = N'$(KIT_SQL_CID)' AND r.Name = N'$(KIT_SQL_ROLE)'
  AND NOT EXISTS (SELECT 1 FROM dmscs.OpenIddictClientRole cr
                  WHERE cr.ClientId = a.Id AND cr.RoleId = r.Id);

COMMIT TRANSACTION;
SQL
}
