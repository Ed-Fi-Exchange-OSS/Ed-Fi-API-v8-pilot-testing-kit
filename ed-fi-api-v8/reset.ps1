# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

#Requires -Version 7

<#
.SYNOPSIS
    DESTRUCTIVE: resets the Ed-Fi API v8 pilot kit to a clean state.

.DESCRIPTION
    The kit's explicit, clearly labelled destructive reset (FR-LIFE-6). Removes every persisted
    volume of the kit's Compose project -- the database of either engine (PostgreSQL's and SQL
    Server's), the ApiSchema volume, the Data Standard download cache, and pgAdmin's data -- and
    every file under .runtime/ except .runtime/.gitkeep: the bootstrap credentials and any
    provisioned integration credentials become invalid. Keeps .env and the TLS certificate
    (ssl/server.crt, ssl/server.key): only data, not configuration, is destroyed. This is also the
    way to switch DATABASE_ENGINE.

    If .env is missing, the project is the one whose containers were started from this folder's compose.yml,
    and the next start creates a new .env. If that doesn't settle it, reset changes nothing, even with
    -Force, and asks for the name in KIT_PROJECT_NAME: the default project may belong to another copy of
    the kit. If there is nothing to delete, it says so, changes nothing, and exits with 0.

    The project is the one Compose resolves from .env and session variables (KIT_PROJECT_NAME,
    COMPOSE_PROJECT_NAME). Runs: docker compose -p <project> down -v --remove-orphans, then
    docker volume rm for any database or pgAdmin volume of that project still left (the other
    engine's). The name must be written out in full in .env, or in this session. If it is empty or uses
    a variable, reset changes nothing, even with -Force: a shortened name can be another copy of the
    kit. To name the project for one run:
    $env:KIT_PROJECT_NAME = '<name>'; ./reset.ps1; Remove-Item Env:KIT_PROJECT_NAME

    Without -Force, this prompts for confirmation and shows exactly what will be removed. Answering
    anything other than "yes" -- or running without -Force with no terminal attached to ask --
    changes nothing and exits non-zero.

    With -Start, it first makes these checks, which start.ps1 would also make, and stops before
    anything is deleted if one fails:
      - DATABASE_ENGINE must not be set but empty in this session;
      - HTTPS_PORT and PUBLIC_ORIGIN, as Compose resolves them (.env plus session values), must
        agree: PUBLIC_ORIGIN carries HTTPS_PORT's port (none, or :443, for 443);
      - HTTPS_PORT, HTTP_PORT and the database port (POSTGRES_PORT or MSSQL_PORT) must not be the
        same port on the same address;
      - on SQL Server (DATABASE_ENGINE=mssql), Docker must run on an amd64 host;
        MSSQL_BASE_IMAGE, SQLCMD_VERSION, SQLCMD_SHA256 and MSSQL_SA_PASSWORD must be set,
        the password usable (plain ASCII) and within SQL Server's rules, and MSSQL_DB_NAME
        1-123 letters, digits or underscores and not a name SQL Server reserves; no .env value
        may have a '$' that should be written '$$'; and with input redirected (no one to ask about
        the SQL Server license), -AcceptSqlServerEula is needed.
    Without -Start, none of that applies.

.PARAMETER Force
    Skip the interactive confirmation (for scripts and CI).

.PARAMETER Start
    After resetting, run start.ps1.

.PARAMETER AcceptSqlServerEula
    With -Start only: passed on to start.ps1, which then accepts the SQL Server license terms
    without asking (needed on SQL Server when no terminal is attached). Not saved to any file.

.PARAMETER Help
    Show this help and exit.

.EXAMPLE
    ./reset.ps1

.EXAMPLE
    ./reset.ps1 -Force -Start

.EXAMPLE
    ./reset.ps1 -Force -Start -AcceptSqlServerEula
#>
[CmdletBinding()]
param(
    [switch] $Force,
    [switch] $Start,
    [switch] $AcceptSqlServerEula,
    [switch] $Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Help) {
    Get-Help -Full $PSCommandPath
    exit 0
}

. (Join-Path $PSScriptRoot 'scripts/lib.ps1')

# Start-KitIfAsked -- with -Start, runs start.ps1 and exits with its exit code.
function Start-KitIfAsked {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only runs start.ps1, when the user gave -Start.')]
    param()
    if (-not $Start) { return }
    Write-KitLog ''
    Write-KitLog 'Starting the stack again (-Start)...'
    & (Join-Path $KitDir 'start.ps1') -AcceptSqlServerEula:$AcceptSqlServerEula
    exit $LASTEXITCODE
}

# Acceptance belongs to a start; a reset alone never involves the license.
if ($AcceptSqlServerEula -and -not $Start) {
    Stop-KitWithError ('-AcceptSqlServerEula applies only with -Start (it is passed on to start.ps1). ' +
        'Nothing was changed.')
}

Assert-KitDockerRunning
Assert-KitComposeAvailable
# Compose needs every .env variable even to tear down. A missing .env (e.g. one just deleted to upgrade from
# beta1) isn't created here: Initialize-KitEnvFile refuses to while the volumes this script deletes exist.
# Instead .env.example stands in for it, as in Get-KitComposeModel (Compose honors --env-file only when
# ./.env is missing), and the next start creates .env. It stands in for the settings only: its project name
# can be another kit's on this host, so Find-KitProjectWithoutEnv decides the project, below.
$envArgs = @()
$kept = 'Kept: .env and the TLS certificate (ssl/server.crt, ssl/server.key).'
if (Test-Path -LiteralPath (Join-Path $KitDir '.env')) {
    Initialize-KitEnvFile
}
else {
    $envArgs = @('--env-file', '.env.example')
    $kept = 'Kept: the TLS certificate (ssl/server.crt, ssl/server.key).'
}

# With -Start, a DATABASE_ENGINE set but empty in this session makes Compose resolve postgresql
# whatever .env says, and the start.ps1 run below refuses it: so refuse it here, with start's own
# check, before anything is deleted.
if ($Start) {
    Assert-KitSessionOption
}

# The project, resolved once from Compose's model (DMS-1740 decision 9) and used for the
# confirmation, `down` and the volume removal alike, so the name shown is the project deleted. The
# engine from the same model is the one the -Start run of start.ps1 will resolve.
$model = Get-KitComposeModel
$project = $model.Project
if (-not (Test-Path -LiteralPath (Join-Path $KitDir '.env'))) {
    $target = Find-KitProjectWithoutEnv
    $project = $target.Project
    if ($Start -and $project -cne $target.DefaultProject) {
        Stop-KitWithError ("-Start would create a .env for Compose project '$($target.DefaultProject)', " +
            "not for '$project'. Run reset without -Start, then create .env from .env.example with " +
            "KIT_PROJECT_NAME=$project, and start. Nothing was changed.")
    }
}
else {
    Assert-KitProjectResolved -Model $model
}

# With -Start, what start would refuse on configuration alone is refused here, before anything is
# deleted, with start's own checks on this model: on SQL Server, the SQL Server settings and the
# license gate when no terminal can answer it (the same [Console]::IsInputRedirected test
# Confirm-KitSqlServerLicense makes; with a terminal, start asks); on either engine, HTTPS_PORT
# against PUBLIC_ORIGIN, and the kit's ports against each other.
if ($Start) {
    Write-KitLog '-Start: checking what start.ps1 needs before deleting anything.'
    if ($model.Engine -ceq 'mssql') {
        Assert-KitSqlServerRequired -Model $model
        if (-not $AcceptSqlServerEula -and [Console]::IsInputRedirected) {
            Stop-KitWithError ('-Start would run start.ps1 on SQL Server, which needs you to accept ' +
                'the SQL Server license terms, and there is no terminal to ask. Read them at ' +
                "$script:KitSqlServerLicenseUrl and re-run with -Start -AcceptSqlServerEula to " +
                'accept. Nothing was changed.')
        }
    }
    Assert-KitPublicOrigin -Model $model
    Assert-KitPortsDistinct -Model $model
}

# Without .env the project can be the wrong one, so an empty project isn't reported as a reset: the kit's data
# may still be there under another name. .runtime/ is kept too, as its credentials may belong to that data.
# Not an error, so that reset, then start, works in a fresh checkout.
if (-not (Test-Path -LiteralPath (Join-Path $KitDir '.env'))) {
    if (-not (Test-KitProject -Project $project)) {
        Write-KitLog "Nothing was deleted: there is no .env, and Compose project '$project' has no containers"
        Write-KitLog 'or volumes. If this kit had another KIT_PROJECT_NAME, its data is still there: find the'
        Write-KitLog "name with 'docker volume ls' (<name>_db-data or <name>_mssql-data), then run:"
        Write-KitLog "  `$env:KIT_PROJECT_NAME = '<name>'; ./reset.ps1; Remove-Item Env:KIT_PROJECT_NAME"
        Start-KitIfAsked
        exit 0
    }
    Write-KitLog "No .env found: resetting Compose project '$project'. ./start.ps1 creates a new .env."
}

if (-not $Force) {
    $isInteractive = [Environment]::UserInteractive -and -not ([Console]::IsInputRedirected)
    if (-not $isInteractive) {
        Stop-KitWithError 'no terminal attached to confirm. Re-run with -Force to reset non-interactively.'
    }
    Write-KitLog "This permanently deletes, for Compose project '$project':"
    Write-KitLog ("  - the database volume of either engine (PostgreSQL's db-data, SQL Server's " +
        'mssql-data): all Ed-Fi API v8 and CS data, including anything bootstrapped or written since ' +
        'the last reset')
    Write-KitLog '  - the ApiSchema volume'
    Write-KitLog '  - the Data Standard download cache'
    Write-KitLog "  - pgAdmin's data volume"
    Write-KitLog ("  - every file under $(Join-Path $KitDir '.runtime') except .gitkeep -- the " +
        'bootstrap credentials and any provisioned integration credentials in ' +
        '.runtime/credentials/ become invalid')
    Write-KitLog ''
    Write-KitLog $kept
    Write-KitLog ''
    Write-KitLog ("Runs: docker compose -p $project down -v --remove-orphans, then docker volume rm " +
        'for any database or pgAdmin volume of that project still left.')
    $confirm = Read-Host 'Type "yes" to continue'
    if ($confirm -ne 'yes') {
        Write-KitLog 'Not confirmed. Nothing was changed.'
        exit 1
    }
}

Invoke-KitCompose @envArgs -p $project down -v --remove-orphans
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
# `down -v` removes only volumes a selected service mounts, so the other engine's are removed here.
Remove-KitEngineVolume -Project $project

$runtimeDir = Join-Path $KitDir '.runtime'
if (Test-Path -LiteralPath $runtimeDir) {
    Get-ChildItem -LiteralPath $runtimeDir -Force | Where-Object { $_.Name -ne '.gitkeep' } |
        Remove-Item -Recurse -Force
}

Write-KitLog ''
Write-KitLog "Reset complete. $kept"

Start-KitIfAsked
