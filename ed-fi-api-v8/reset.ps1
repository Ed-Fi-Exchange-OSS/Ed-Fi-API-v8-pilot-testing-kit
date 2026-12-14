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

    The project is the one Compose resolves from .env and session variables (KIT_PROJECT_NAME,
    COMPOSE_PROJECT_NAME). Runs: docker compose -p <project> down -v --remove-orphans, then
    docker volume rm for any database or pgAdmin volume of that project still left (the other
    engine's).

    Without -Force, this prompts for confirmation and shows exactly what will be removed. Answering
    anything other than "yes" -- or running without -Force with no terminal attached to ask --
    changes nothing and exits non-zero.

    With -Start, it first makes these checks, which start.ps1 would also make, and stops before
    anything is deleted if one fails, so a reset never leaves a start it can already tell would fail:
      - DATABASE_ENGINE must not be set but empty in this session;
      - on SQL Server (DATABASE_ENGINE=mssql), MSSQL_BASE_IMAGE, SQLCMD_VERSION, SQLCMD_SHA256 and
        MSSQL_SA_PASSWORD must be set and the password usable, and with input redirected (no one to
        ask about the SQL Server license), -AcceptSqlServerEula is needed.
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

# Acceptance belongs to a start; a reset alone never involves the license.
if ($AcceptSqlServerEula -and -not $Start) {
    Stop-KitWithError ('-AcceptSqlServerEula applies only with -Start (it is passed on to start.ps1). ' +
        'Nothing was changed.')
}

Assert-KitDockerRunning
Assert-KitComposeAvailable
# Compose needs every .env variable even to tear down, so create a missing .env (e.g. one just deleted
# to upgrade from beta1) before `down`.
Initialize-KitEnvFile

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

# With -Start on SQL Server, what start would refuse is refused here, before anything is deleted:
# start's own checks of the SQL Server settings, and its license gate when no terminal can answer it
# (the same [Console]::IsInputRedirected test Confirm-KitSqlServerLicense makes). With a terminal,
# start asks.
if ($Start -and $model.Engine -ceq 'mssql') {
    Write-KitLog '-Start on SQL Server: checking what start.ps1 needs before deleting anything.'
    Assert-KitSqlServerRequired -Model $model
    if (-not $AcceptSqlServerEula -and [Console]::IsInputRedirected) {
        Stop-KitWithError ('-Start would run start.ps1 on SQL Server, which needs you to accept the SQL ' +
            'Server license terms, and there is no terminal to ask. Read them at ' +
            "$script:KitSqlServerLicenseUrl and re-run with -Start -AcceptSqlServerEula to accept. " +
            'Nothing was changed.')
    }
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
    Write-KitLog '.env and the TLS certificate (ssl/server.crt, ssl/server.key) are kept.'
    Write-KitLog ''
    Write-KitLog ("Runs: docker compose -p $project down -v --remove-orphans, then docker volume rm " +
        'for any database or pgAdmin volume of that project still left.')
    $confirm = Read-Host 'Type "yes" to continue'
    if ($confirm -ne 'yes') {
        Write-KitLog 'Not confirmed. Nothing was changed.'
        exit 1
    }
}

Invoke-KitCompose -p $project down -v --remove-orphans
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
Write-KitLog 'Reset complete. .env and the TLS certificate were kept.'

if ($Start) {
    Write-KitLog ''
    Write-KitLog 'Starting the stack again (-Start)...'
    & (Join-Path $KitDir 'start.ps1') -AcceptSqlServerEula:$AcceptSqlServerEula
    exit $LASTEXITCODE
}
