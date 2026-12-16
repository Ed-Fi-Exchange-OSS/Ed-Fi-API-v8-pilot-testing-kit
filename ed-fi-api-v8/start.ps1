# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

#Requires -Version 7

<#
.SYNOPSIS
    Starts the Ed-Fi API v8 pilot kit.

.DESCRIPTION
    A thin wrapper around `docker compose up`; the actual initialization work happens in the
    one-shot containers under init/ (compose.init.yml). Same parameters and observable behavior as
    start.sh (FR-LIFE-2/3).

    1. Checks that Docker is running and Compose 2.22 or later is available.
    2. Creates .env from .env.example with freshly generated local secrets, if .env doesn't exist
       yet (an existing .env is never modified except by the parameters below; missing variables
       are only reported).
    3. Reads the configuration the way Compose resolves it (.env plus session variables), and stops,
       changing nothing, if the selected database engine doesn't match an existing database:
       switching between PostgreSQL and SQL Server needs reset.ps1 first.
    4. On SQL Server: stops if the project name is empty or uses a variable that is empty, not set or
       set below it in .env. Then checks that Docker runs on an amd64 host, then MSSQL_BASE_IMAGE,
       SQLCMD_VERSION, SQLCMD_SHA256, MSSQL_SA_PASSWORD and MSSQL_DB_NAME, and that no .env value has a
       '$' that should be written '$$'. Then asks you to accept the SQL Server license terms.
       It asks on every SQL Server start; the answer is never saved to a file.
    5. Stops, naming the .env variables to change, if HTTPS_PORT, HTTP_PORT, or the database port
       (POSTGRES_PORT or MSSQL_PORT) is already in use on this host, or if two of them are the
       same port on the same address (PUBLIC_ORIGIN must carry the same port as HTTPS_PORT).
    6. Generates a local, self-signed TLS certificate under ssl/, if one doesn't exist yet.
    7. Creates .runtime/ and the NGINX log directory, if needed.
    8. Runs `docker compose up -d --build --wait`. On SQL Server this builds the database image on
       this machine from sqlserver/Dockerfile; it is never published.

    Session variables such as $env:DATABASE_ENGINE override .env, as they do for docker compose
    itself. Accepting the SQL Server license sets $env:MSSQL_ACCEPT_EULA='Y' in this PowerShell
    window until it is closed; the next start still asks.

    On success, prints the kit's URLs, the database engine, the template actually in use, and the
    bootstrap credentials file path. On failure, shows Compose's own error, names the service(s)
    that failed, shows their recent logs, prints the exact `docker compose logs <service>` command,
    and exits non-zero. Running this again against an already-running stack exits 0 and makes no
    changes.

.PARAMETER DatabaseEngine
    Set DATABASE_ENGINE in .env before starting: 'postgresql' or 'mssql'. Switching engines on an
    existing database requires reset.ps1 first (start refuses otherwise).

.PARAMETER Template
    Set DATABASE_TEMPLATE in .env before starting: 'minimal' or 'populated'. Only takes effect on a
    database that has not been initialized yet -- changing it on an existing database requires
    reset.ps1 (see reset.ps1 -Help).

.PARAMETER AcceptSqlServerEula
    Accept the SQL Server license terms without being asked (needed when no terminal is attached,
    for example in CI). Not saved to any file.

.PARAMETER Help
    Show this help and exit.

.EXAMPLE
    ./start.ps1

.EXAMPLE
    ./start.ps1 -Template populated

.EXAMPLE
    ./start.ps1 -DatabaseEngine mssql
#>
[CmdletBinding()]
param(
    # Template stays first: PowerShell binds an unnamed argument by declaration order, and before
    # -DatabaseEngine existed `./start.ps1 populated` selected the template.
    [ValidateSet('minimal', 'populated', IgnoreCase = $false)]
    [string] $Template,

    [ValidateSet('postgresql', 'mssql', IgnoreCase = $false)]
    [string] $DatabaseEngine,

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

Assert-KitDockerRunning
Assert-KitComposeAvailable

# DMS-1740 decision 9: everything below is checked against the model Compose resolves under the
# exact environment `up` will get, and `up` is then pinned to it.

# 1. Checks on the process environment, which is exact, before anything reads a model or writes.
Assert-KitSessionOption -Engine $DatabaseEngine -Template $Template

$optionValues = @{}
if ($DatabaseEngine) { $optionValues['DATABASE_ENGINE'] = $DatabaseEngine }
if ($Template) { $optionValues['DATABASE_TEMPLATE'] = $Template }

# The options reach .env only in step 6, so that a refused start never changes an existing .env. If anything
# stops this script before then, a plain ./start.ps1 would use .env's engine and template instead (on a fresh
# .env, PostgreSQL and minimal), so the last line printed is the command to repeat. `finally` runs on the
# helpers' `exit` too.
$startHint = './start.ps1'
if ($DatabaseEngine) { $startHint += " -DatabaseEngine $DatabaseEngine" }
if ($Template) { $startHint += " -Template $Template" }
if ($AcceptSqlServerEula) { $startHint += ' -AcceptSqlServerEula' }
$optionsPending = $optionValues.Count -gt 0
try {
    # 2. A fresh checkout gets its .env. Its guard against existing volumes reads the model with the
    #    options, so a SQL Server first start needs only SQL Server's settings. Then check that each
    #    option can be written, so nothing is asked before a write that would be refused.
    Initialize-KitEnvFile -Values $optionValues
    if ($DatabaseEngine) { Assert-KitEnvSettable -Name 'DATABASE_ENGINE' }
    if ($Template) { Assert-KitEnvSettable -Name 'DATABASE_TEMPLATE' }

    # 3. The candidate model (the options, nothing else added) says whether this is a SQL Server start.
    #    A switch of an initialized stack is sent to reset before anything is asked.
    $candidate = Get-KitComposeModel -Values $optionValues
    if ($candidate.Engine -ceq 'mssql') { Assert-KitProjectResolved -Model $candidate -Values $optionValues }
    Assert-KitEngineVolume -Project $candidate.Project -Engine $candidate.Engine -StartHint $startHint

    # 4. SQL Server: required values, then the license (DMS-1740 decision 11). The acceptance goes into
    #    the launch values; it is set in this session only just before `up` (step 7).
    $launchValues = $optionValues.Clone()
    $accepted = $false
    if ($candidate.Engine -ceq 'mssql') {
        Assert-KitSqlServerRequired -Model $candidate
        Confirm-KitSqlServerLicense -Accepted:$AcceptSqlServerEula
        $accepted = $true
        $launchValues['MSSQL_ACCEPT_EULA'] = 'Y'
    }

    # 5. The launch model: exactly what `up` will resolve.
    $launch = Get-KitComposeModel -Values $launchValues
    if ($launch.Engine -cne $candidate.Engine) {
        Stop-KitWithError ('The database engine depends on accepting the SQL Server license: Compose ' +
            "resolves $($candidate.Engine) without it and $($launch.Engine) with it. Check DATABASE_ENGINE " +
            'in .env (it should not use MSSQL_ACCEPT_EULA). Nothing was started.')
    }
    Assert-KitEngineVolume -Project $launch.Project -Engine $launch.Engine -StartHint $startHint
    if ($launch.Engine -ceq 'mssql') {
        Assert-KitSqlServerRequired -Model $launch
    }
    else {
        Assert-KitDatabaseVolume -Model $launch
    }
    Assert-KitPublicOrigin -Model $launch
    Assert-KitPortsDistinct -Model $launch
    Assert-KitPortsFree -Model $launch

    # 6. Write the options, then re-read the model with no per-call values and without any
    #    MSSQL_ACCEPT_EULA (even one an earlier start left in this session): what the other wrappers and
    #    raw `docker compose` will resolve, in any shell, must be what `up` gets, so the license
    #    acceptance can't change the project, engine or template.
    if ($DatabaseEngine) {
        $previous = Get-KitEnvValue -Name 'DATABASE_ENGINE' -Default 'postgresql'
        Set-KitEnvValue -Name 'DATABASE_ENGINE' -Value $DatabaseEngine
        if ($previous -cne $DatabaseEngine) {
            Write-KitLog "DATABASE_ENGINE set to '$DatabaseEngine' in .env."
        }
    }
    if ($Template) {
        $previous = Get-KitEnvValue -Name 'DATABASE_TEMPLATE' -Default 'minimal'
        Set-KitEnvValue -Name 'DATABASE_TEMPLATE' -Value $Template
        if ($previous -cne $Template) {
            Write-KitLog "DATABASE_TEMPLATE set to '$Template' in .env."
            Write-KitLog 'This only affects a database that has not been initialized yet: if one already'
            Write-KitLog 'exists with a different template, init-template will warn and skip instead of'
            Write-KitLog "reloading. Run './reset.ps1 -Start' to switch templates on existing data."
        }
    }
    $optionsPending = $false
}
finally {
    if ($optionsPending) {
        Write-KitWarn "start stopped before saving your options in .env. To use them, repeat them: $startHint"
    }
}
$reread = Get-KitComposeModel -Values @{ MSSQL_ACCEPT_EULA = $null }
if ($reread.Project -cne $launch.Project -or $reread.Engine -cne $launch.Engine -or
    $reread.Template -cne $launch.Template) {
    Stop-KitWithError ("Without this start's own values, Compose resolves project '$($reread.Project)', " +
        "engine '$($reread.Engine)', template '$($reread.Template)'; this start would use project " +
        "'$($launch.Project)', engine '$($launch.Engine)', template '$($launch.Template)'. Later " +
        'commands (stop, reset, smoke-test, docker compose) would act on a different stack. Check .env ' +
        'for a later line or a session variable overriding them, or a value that depends on ' +
        'MSSQL_ACCEPT_EULA. Nothing was started.')
}

Initialize-KitCertificates
Initialize-KitDirectories

Write-KitLog 'Starting the stack (docker compose up -d --build --wait).'
Write-KitLog 'This can take a few minutes on first run: image pulls, the tools image build, schema'
Write-KitLog 'provisioning, and the template load all happen before this command returns.'
if ($launch.Engine -ceq 'mssql') {
    Write-KitLog 'The SQL Server database image is built on this machine from sqlserver/Dockerfile; it is'
    Write-KitLog "never published. Don't push it to any registry."
}
if ($launch.Template -ceq 'populated') {
    Write-KitLog 'To watch the sample data load, run this from the kit folder in another terminal:'
    Write-KitLog '  docker compose logs -f init-template'
}

# Compose's own `--wait` error (for example "container ... has no healthcheck configured") is often
# the only statement of what went wrong, so its output is captured, as well as streamed, for the
# failure report.
# 7. `up`, pinned to the checked project, with exactly the launch model's per-call values. On
#    acceptance MSSQL_ACCEPT_EULA=Y also stays in this session (deliberately not restored: a session
#    value is neither shareable nor reused, and the next start asks again).
if ($accepted) { $env:MSSQL_ACCEPT_EULA = 'Y' }
$upProject = $launch.Project
# BUILDX_NO_DEFAULT_ATTESTATIONS: by default every build, even a fully cached one, attaches a new attestation
# to the image, which changes its id. Some Compose versions (2.22 and 5.1.3, for example) then recreate the
# containers of every locally built image on each rerun, including the running SQL Server database
# (FR-LIFE-4).
$upValues = $launchValues + @{ BUILDX_NO_DEFAULT_ATTESTATIONS = '1' }
$upOutput = @(Invoke-KitWithEnvironment -Values $upValues -ScriptBlock {
        Invoke-KitComposeTee -p $upProject up -d --build --wait
    })
if ($LASTEXITCODE -ne 0) {
    Show-KitUpFailure -UpOutput $upOutput
    exit 1
}

Write-KitLog ''
Write-KitLog 'Ed-Fi API v8 pilot kit is up.'
Write-KitLog ''
Show-KitUrls -Model $launch
Write-KitLog ''
Write-KitLog "Database engine: $($launch.Engine)"
Write-KitLog "Template in use: $(Get-KitActiveTemplate -Project $launch.Project -Engine $launch.Engine -Fallback $launch.Template)"
Write-KitLog ''
Write-KitLog "Bootstrap (admin) credentials: $(Join-Path $KitDir '.runtime/bootstrap-credentials.json')"
Write-KitLog ('This is an administrative credential for local testing only -- it is not ' +
    'representative of a production integration client.')
Write-KitLog ''
Write-KitLog 'Next steps:'
Write-KitLog '  - Create a scoped credential: ./new-credential.ps1 -Shape sis -Name <your-name>'
Write-KitLog '  - Run the smoke test:         ./smoke-test.ps1'
