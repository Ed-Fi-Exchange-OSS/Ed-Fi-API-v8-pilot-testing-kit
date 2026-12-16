# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

<#
Shared PowerShell helpers for the lifecycle scripts (start.ps1, stop.ps1, reset.ps1,
bootstrap.ps1), available to any later host wrapper that wants them. Dot-source it, don't invoke it:
    . (Join-Path $PSScriptRoot 'scripts/lib.ps1')
This mirrors scripts/lib.sh function-for-function so the two shells produce the same observable
behavior (FR-LIFE-3). The kit requires PowerShell 7 (pwsh); Windows PowerShell 5.1 is not
supported. Each entry-point script declares #Requires -Version 7, so this file doesn't repeat it.

Public API (everything else here is a private helper, prefixed with an underscore):
    $KitDir                              absolute path of ed-fi-api-v8/, computed from this file's
                                          own location -- independent of the caller's working
                                          directory
    Write-KitLog / Write-KitWarn         plain / "WARNING: " prefixed, to the console
    Stop-KitWithError                    "ERROR: " prefixed to stderr, then exit 1
    Assert-KitDockerRunning              docker on PATH and the daemon reachable, else fatal
    Assert-KitComposeAvailable           Compose 2.22+ available, else fatal
    Invoke-KitCompose <args...>          runs `docker compose <args...>` from $KitDir, streaming
                                          output to the console, without Compose's warnings, which can
                                          name part of a password; sets $LASTEXITCODE
    Invoke-KitComposeStop                `docker compose stop`, printing neither those warnings nor
                                          Compose's message about an unreadable .env; fatal on the
                                          latter; sets $LASTEXITCODE. Also stops the project's
                                          containers that the current configuration doesn't include
    Get-KitComposeOutput <args...>       Invoke-KitCompose, but captures and returns stdout instead of
                                          streaming it (for `ps`/`exec` queries the caller needs to parse)
    Invoke-KitComposeTee <args...>       Invoke-KitCompose, but with Compose's warnings (streams
                                          stdout+stderr live, sets $LASTEXITCODE), and also returns the
                                          output lines
    Get-KitEnvValue -Name X [-Default Y] read a value from .env (or the default if unset/absent)
    Test-KitEnvHasKey -Name X            true if X= appears in .env
    Set-KitEnvValue -Name X -Value Y     replace or append X=Y in .env, only where that is
                                          unambiguous (Assert-KitEnvSettable), else fatal
    Assert-KitEnvSettable -Name X        fatal, changing nothing, unless Set-KitEnvValue could write X
    New-KitSecret -Length N [-Pool full|safe]
                                          a local secret of exactly N characters with at least one
                                          lowercase, one uppercase, one digit, and one special
                                          character. "safe" (default "full") drops ';' from the
                                          special-character pool -- see the comment below.
    New-KitBase64Key [-Bytes N]          base64 of N (default 32) cryptographically random bytes
    Get-KitComposeModel [-Values H]      read Compose's resolved model (with the per-call values in
                                          hashtable H) into an object with Project, Engine, Template,
                                          DbPort, DbImage, HttpsPort, HttpPort, NginxAddress,
                                          PublicOrigin, MssqlBaseImageSet, SqlcmdPinsSet,
                                          UnsetReference, MssqlDbName, MssqlSaPasswordSet,
                                          MssqlSaPasswordOk and MssqlSaPasswordStrong; fatal on an invalid
                                          field, or if Compose can't read the configuration (without
                                          Compose's own message, which can contain a secret)
    (The checks below that take -Model read every value they check from it, never from .env
    directly.)
    Assert-KitSessionOption -Engine E -Template T
                                          fatal on an exported empty DATABASE_ENGINE, or an option
                                          whose variable is exported with a different value
    Assert-KitProjectResolved -Model M [-Values H]
                                          fatal if the project name is empty or uses a variable that is
                                          empty, not set or set below it in .env, so it may be another
                                          kit's; H is the one given to Get-KitComposeModel
    Assert-KitEngineVolume -Project P -Engine E [-StartHint S]
                                          fatal if P holds the other engine's database volume
    Assert-KitSqlServerRequired -Model M fatal if Docker doesn't run on an amd64 host, or if M's
                                          MSSQL_BASE_IMAGE, SQLCMD_VERSION, SQLCMD_SHA256
                                          or MSSQL_SA_PASSWORD is empty, a .env value has an
                                          unescaped '$' before an unset name, MSSQL_SA_PASSWORD has a
                                          character the kit doesn't accept or doesn't meet SQL
                                          Server's rules, or MSSQL_DB_NAME isn't 1-123 letters,
                                          digits or underscores or is a name SQL Server reserves
    Confirm-KitSqlServerLicense [-Accepted]
                                          show the license link and ask; fatal unless accepted
    Find-KitProjectWithoutEnv            for reset when .env is missing: an object with Project, the project
                                          it may delete, and DefaultProject, the one a new .env would
                                          have; fatal if the project may not be this kit's
    Test-KitProject -Project P           true if P has a container (running or not) or a volume
    Remove-KitEngineVolume -Project P   remove any db-data, mssql-data or pgadmin-data volume of P
                                          left after `down -v`
    Assert-KitDatabaseVolume -Model M    error, changing nothing, if POSTGRES_IMAGE pins PostgreSQL
                                          before 18 or the db-data volume still holds a pre-18 cluster
    (Assert-KitEngineVolume, Remove-KitEngineVolume, Assert-KitDatabaseVolume and
    Initialize-KitEnvFile are also fatal if Docker can't list the project's volumes: none of them
    reads that as "none".)
    Initialize-KitEnvFile [-Values H]    create .env from .env.example with generated secrets if it
                                          doesn't exist (the values in H, such as start's
                                          DATABASE_ENGINE option, apply to the model read that
                                          guards existing volumes); otherwise
                                          warn (by name) about any variable in .env.example that .env
                                          is missing. Never modifies an existing .env value, and never
                                          prints a secret value or the template default of a secret.
                                          Refuses (error) to generate new secrets if .env is missing
                                          but this kit's Docker volumes still exist.
    Assert-KitPublicOrigin -Model M      error unless PUBLIC_ORIGIN's port matches HTTPS_PORT
    Assert-KitPortsDistinct -Model M     error, naming both variables, if two of HTTPS_PORT, HTTP_PORT
                                          and the database port are the same port on overlapping
                                          addresses
    Assert-KitPortsFree -Model M         error if HTTPS_PORT, HTTP_PORT, or the database port
                                          (POSTGRES_PORT or MSSQL_PORT) already accepts connections
                                          (unless the kit's own nginx or db holds that port); names the
                                          .env variables to change
    Initialize-KitCertificates           generate ssl/server.{crt,key} if either is missing
    Initialize-KitDirectories            create .runtime/ and ${LOG_DIR:-./logs}/nginx
    Get-KitComposeFailures [-UpOutput L] one object (Service, Reason) per failing service: those
                                          named in Compose's `up --wait` errors in the lines L
                                          first, then any unhealthy, exited(non-zero),
                                          never-started, or suspect one-shot init- container from
                                          `docker compose ps -a`
    Show-KitFailureLogs -Service X       last 20 lines of the service's logs, plus the full-log
                                          command
    Show-KitUpFailure -UpOutput L        the full startup-failure report: Compose's own error
                                          lines, each failing service with its recent logs, and the
                                          inspect commands
    Show-KitUrls -Model M                the kit's participant-facing URLs, from the launch model M
                                          (pgAdmin only on PostgreSQL)
    Get-KitActiveTemplate -Project P -Engine E -Fallback F
                                          the template marker row from the database, falling back to
                                          F if the query fails or returns nothing valid
    Test-KitStackRunning [-Service X] [-Project P]
                                          true if X (default "dms") is running
#>

Set-StrictMode -Version Latest

$script:KitDir = Split-Path -Parent $PSScriptRoot

function Write-KitLog {
    param([Parameter(Mandatory)][AllowEmptyString()][string] $Message)
    Write-Host $Message
}

function Write-KitWarn {
    param([Parameter(Mandatory)][string] $Message)
    [Console]::Error.WriteLine("WARNING: $Message")
}

function Stop-KitWithError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only writes to stderr and exits; the Stop- verb triggers this rule but no state is mutated.')]
    param([Parameter(Mandatory)][string] $Message)
    [Console]::Error.WriteLine("ERROR: $Message")
    exit 1
}

# ------------------------------------------------------------------------------------------------
# Docker / Compose
# ------------------------------------------------------------------------------------------------

function Assert-KitDockerRunning {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Stop-KitWithError ('Docker was not found on PATH. Install Docker Desktop: ' +
            'https://docs.docker.com/get-docker/')
    }
    & docker info *>$null
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ('Docker is installed but not responding (docker info failed). ' +
            'Start Docker Desktop and try again.')
    }
}

# Compose 2.22 or later: compose.yml uses top-level `include` (2.20), and lib.sh can't read the output of
# `docker compose config` before 2.22. This file could, but both shells support the same versions (FR-LIFE-3).
function Assert-KitComposeAvailable {
    $version = & docker compose version --short 2>$null
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ('Docker Compose v2 was not found (docker compose version failed). ' +
            'Update Docker Desktop, or install the compose plugin: ' +
            'https://docs.docker.com/compose/install/')
    }
    # --short prints e.g. 2.29.7, v2.22.0, or 2.40.3-desktop.1.
    $version = "$version".Trim()
    if ($version -notmatch '^v?(\d+)\.(\d+)') {
        Write-KitWarn ("Could not read the Docker Compose version ('$version'); " +
            'this kit needs 2.22 or later.')
        return
    }
    $major = [int]$Matches[1]
    $minor = [int]$Matches[2]
    if ($major -lt 2 -or ($major -eq 2 -and $minor -lt 22)) {
        Stop-KitWithError ("Docker Compose $version is too old; this kit needs 2.22 or later. " +
            'Update Docker Desktop, or install the compose plugin: ' +
            'https://docs.docker.com/compose/install/')
    }
}

# Invoke-KitCompose <args...> -- always from $KitDir, per compose.yml's header warning: the
# included files read ./.env, so this kit never passes --env-file, and every invocation must run
# from ed-fi-api-v8/. Streams output live (for `up`, `down`, `stop`, `run`). $LASTEXITCODE is a
# global automatic variable that PowerShell sets after any native command regardless of the calling
# function's scope, so it is already correct for the caller to check right after this returns --
# neither this function nor its `finally` block needs to (or should) reassign it.
# --log-level error: for a '$' in .env before a name that isn't set, Compose warns with that name, which can
# be part of a password (NFR-SEC-3). Docker's log level silences only warnings. Invoke-KitComposeTee, for
# start's `up`, keeps them: on SQL Server start has already refused such a value, and on PostgreSQL the
# warning is the only sign that a value was shortened.
# Deliberately a *simple* function (no param block): a param block with
# [Parameter(ValueFromRemainingArguments)] makes PowerShell treat this as an advanced function,
# which adds the common parameters (-Verbose, -Debug, ...) to its binding -- and then a bare `-v`
# (as in `docker compose down -v`) gets silently swallowed as an abbreviation of -Verbose instead of
# reaching docker. The automatic $args variable has no such collision.
function Invoke-KitCompose {
    Push-Location $script:KitDir
    try {
        & docker --log-level error compose @args
    }
    finally {
        Pop-Location
    }
}

# Invoke-KitComposeStop -- `docker compose stop` for stop.ps1. If .env can't be parsed, Compose's error
# quotes the line, password included, so when the configuration doesn't load, Compose's output is held back
# and a failure goes through Stop-KitComposeConfigError. `stop` is still tried then: with
# COMPOSE_PROJECT_NAME set, Compose can find the containers by label without the configuration.
# `docker compose stop` stops only the services in the current configuration, so after DATABASE_ENGINE
# changes from postgresql to mssql it leaves pgadmin running. Whatever is still running with the project's
# label is stopped afterwards, except `docker compose run` containers, which Compose's own `stop` leaves
# alone too. kit_compose_stop in lib.sh does the same. $LASTEXITCODE is Compose's if `stop` failed, else 0.
function Invoke-KitComposeStop {
    $ErrorActionPreference = 'Continue' # native stderr is merged below; see Invoke-KitComposeTee
    $json = @(Get-KitComposeOutput config --format json) -join "`n"
    if ($LASTEXITCODE -eq 0) {
        $project = ($json | ConvertFrom-Json -AsHashtable)['name']
        $json = $null
        Invoke-KitCompose stop
        if ($LASTEXITCODE -ne 0) { return }
        $left = @(& docker ps --filter "label=com.docker.compose.project=$project" `
                --filter 'label=com.docker.compose.oneoff=False' --format '{{.Names}}')
        if ($LASTEXITCODE -ne 0) {
            Stop-KitWithError "Could not list the running containers of Compose project '$project'."
        }
        foreach ($name in $left) {
            & docker stop $name | Out-Null
            if ($LASTEXITCODE -ne 0) { Stop-KitWithError "could not stop container $name" }
            Write-KitLog "Stopped $name, which the current configuration doesn't include"
        }
        return
    }
    $lines = @(Invoke-KitCompose stop 2>&1 | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0) { Stop-KitComposeConfigError -Lines $lines }
}

# Get-KitComposeOutput <args...> -- Invoke-KitCompose, but captures stdout (stderr discarded) and
# returns it as a string array, for callers that need to parse the result (`ps`, `exec ... psql`).
# Simple function for the same reason as Invoke-KitCompose above.
function Get-KitComposeOutput {
    # Defensive: 2>$null can still turn each stderr line into an ErrorRecord first, which must not
    # become terminating under a caller's 'Stop' (see Invoke-KitComposeTee below).
    $ErrorActionPreference = 'Continue'
    Push-Location $script:KitDir
    try {
        & docker compose @args 2>$null
    }
    finally {
        Pop-Location
    }
}

# Invoke-KitComposeTee <args...> -- Invoke-KitCompose, but with Compose's warnings, and with stdout and
# stderr (where Compose writes its progress and errors) both shown live and also returned as string
# lines, so a failed `up --wait` can be diagnosed from Compose's own messages afterwards. $LASTEXITCODE
# is Compose's, as for Invoke-KitCompose. Since the output is now a pipe rather than a terminal, Compose
# shows its plain (line-by-line) progress. Simple function for the same reason as Invoke-KitCompose above.
function Invoke-KitComposeTee {
    # With 2>&1, each stderr line arrives as an ErrorRecord. PowerShell 7.2 and later don't apply a
    # caller's $ErrorActionPreference = 'Stop' to native stderr, but older hosts made it terminating.
    # Compose writes all of its progress to stderr, so relax that defensively for this function's
    # scope only.
    $ErrorActionPreference = 'Continue'
    Push-Location $script:KitDir
    try {
        & docker compose @args 2>&1 | ForEach-Object {
            $line = "$_"
            Write-KitLog $line
            $line
        }
    }
    finally {
        Pop-Location
    }
}

# ------------------------------------------------------------------------------------------------
# .env access
# ------------------------------------------------------------------------------------------------

function Get-KitEnvFile { Join-Path $script:KitDir '.env' }

function Test-KitEnvHasKey {
    param([Parameter(Mandatory)][string] $Name)
    $file = Get-KitEnvFile
    if (-not (Test-Path -LiteralPath $file)) { return $false }
    $pattern = '^' + [regex]::Escape($Name) + '='
    return [bool](Select-String -LiteralPath $file -Pattern $pattern -Quiet)
}

function Get-KitEnvValue {
    param([Parameter(Mandatory)][string] $Name, [string] $Default = '')
    $file = Get-KitEnvFile
    if (-not (Test-Path -LiteralPath $file)) { return $Default }
    $pattern = '^' + [regex]::Escape($Name) + '='
    $envLines = Select-String -LiteralPath $file -Pattern $pattern
    if (-not $envLines) { return $Default }
    $line = ($envLines | Select-Object -Last 1).Line
    return $line.Substring($Name.Length + 1)
}

# Get-KitEnvProblem -Name X -- why Set-KitEnvValue can't write X into .env, or '' if it can. The
# rule (identical in lib.sh) refuses rather than interprets, because re-implementing Compose's
# dotenv parser is what this kit avoids (see Get-KitComposeModel):
#   - any assignment line whose value opens a " or ' without closing it on that line: the file has a
#     multiline value, and an X= line inside it is not an assignment, so nothing can be rewritten
#     safely;
#   - lines matching ^\s*(export\s+)?X\s*[=:]: zero means append; exactly one that starts X= means
#     rewrite it; anything else (an export line, an "X: value" line, or two lines, where Compose
#     takes the later one) is refused.
# The .env that .env.example produces always passes.
function Get-KitEnvProblem {
    param([Parameter(Mandatory)][string] $Name)
    $file = Get-KitEnvFile
    if (-not (Test-Path -LiteralPath $file)) { return "$file does not exist" }
    $lines = @(Get-Content -LiteralPath $file)
    foreach ($line in $lines) {
        if ($line -notmatch '^\s*(export\s+)?[A-Za-z_][A-Za-z0-9_.]*\s*[=:]') { continue }
        $value = ($line -replace '^[^=:]*[=:]\s*', '')
        if ($value.StartsWith('"')) {
            $rest = $value.Substring(1) -replace '\\.', ''
            if (-not $rest.Contains('"')) {
                return '.env has a multiline quoted value, so the line to change cannot be told apart safely'
            }
        }
        elseif ($value.StartsWith("'")) {
            if (-not $value.Substring(1).Contains("'")) {
                return '.env has a multiline quoted value, so the line to change cannot be told apart safely'
            }
        }
    }
    $pattern = '^\s*(export\s+)?' + [regex]::Escape($Name) + '\s*[=:]'
    $matching = @($lines | Where-Object { $_ -cmatch $pattern })
    if ($matching.Count -eq 0) { return '' }
    if ($matching.Count -eq 1 -and $matching[0].StartsWith("$Name=", [StringComparison]::Ordinal)) { return '' }
    return ".env sets $Name on $($matching.Count) line(s) not of the plain form $Name=value"
}

# Assert-KitEnvSettable -Name X -- see the public API comment above.
function Assert-KitEnvSettable {
    param([Parameter(Mandatory)][string] $Name)
    $problem = Get-KitEnvProblem -Name $Name
    if (-not $problem) { return }
    Stop-KitWithError ("Cannot set $Name in $(Get-KitEnvFile) automatically: $problem. Edit .env " +
        "by hand so it has a single plain '$Name=...' line, then run start again. Nothing was changed.")
}

# Set-KitEnvValue -Name X -Value Y -- rewrites the single X= line in place (preserving every other
# line untouched, including any '=' inside other values) or appends X=Y if absent; refuses (fatal,
# before writing) wherever Get-KitEnvProblem finds the line to change ambiguous.
function Set-KitEnvValue {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Always called unconditionally by the kit''s own non-interactive scripts, never interactively, so there is no caller that would want to preview or skip the .env write with -WhatIf/-Confirm.')]
    param([Parameter(Mandatory)][string] $Name, [Parameter(Mandatory)][string] $Value)
    Assert-KitEnvSettable -Name $Name
    $file = Get-KitEnvFile
    $lines = @(Get-Content -LiteralPath $file)
    $found = $false
    $newLines = foreach ($line in $lines) {
        if ($line.StartsWith("$Name=", [StringComparison]::Ordinal)) {
            $found = $true
            "$Name=$Value"
        }
        else {
            $line
        }
    }
    if (-not $found) {
        $newLines = @($newLines) + "$Name=$Value"
    }
    # LF endings, not Set-Content's platform default (CRLF on Windows): bash tools such as
    # QA-host-checks.sh read .env, and a trailing CR would end up inside every value.
    [System.IO.File]::WriteAllText($file, ((@($newLines) -join "`n") + "`n"))
}

# ------------------------------------------------------------------------------------------------
# Secret generation. LOCAL DEVELOPMENT ONLY -- see .env.example's header. Every generated value has
# at least one lowercase letter, one uppercase letter, one digit, and one special character, which
# satisfies both the 32-128 character client-secret rule and the exactly-32-character
# CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY rule (call with the exact length wanted). Uses .NET's RNG (no host
# .NET SDK is required -- RandomNumberGenerator ships in the PowerShell runtime itself).
# ------------------------------------------------------------------------------------------------

$script:KitLower = 'abcdefghijklmnopqrstuvwxyz'
$script:KitUpper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
$script:KitDigit = '0123456789'
# No '$' (in both the full and safe pools): Compose interpolates it in .env and env_file values (it would need
# writing as '$$'), which would corrupt the secret and make authentication fail with a 401. Keep lib.sh and lib.ps1 identical.
# No '&' or '=': CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET (and the other CONFIGURATION_SERVICE_*_CLIENT_SECRET values generated from
# this pool) is embedded unescaped into application/x-www-form-urlencoded request bodies built by
# naive string concatenation -- see http/claimset-test.http's
# "grant_type=client_credentials&client_id=...&client_secret={{CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET}}&scope=..."
# line, where the VS Code REST Client extension substitutes the placeholder as literal text without
# urlencoding it. A literal '&' in the secret would be read as a field separator, and a literal '='
# would make everything after it in that chunk part of the wrong field, corrupting the request.
# No '+' or '%' for the same reason: form decoding turns a literal '+' into a space and reads '%XX'
# as a percent-escape, so either one would silently change the secret the server compares against.
$script:KitSpecialFull = '!@#^*()-_[]{}:;,.?'
# Same set without ';'. POSTGRES_PASSWORD is embedded, unescaped, into semicolon-delimited
# ADO.NET/Npgsql-style connection strings elsewhere in the kit (compose.db-postgresql.env
# DatabaseSettings__DatabaseConnection and DATABASE_CONNECTION_STRING_ADMIN, and the connection
# string init/datastore.sh registers with CS); a literal ';' in the password would truncate or
# corrupt those. PGADMIN_DEFAULT_PASSWORD and CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY use the same safe pool
# out of caution, even though neither is known to need it today.
$script:KitSpecialSafe = '!@#^*()-_[]{}:,.?'

function Get-KitRandomChars {
    param([Parameter(Mandatory)][string] $Pool, [Parameter(Mandatory)][int] $Count)
    if ($Count -le 0) { return '' }
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $bytes = [byte[]]::new($Count)
        $rng.GetBytes($bytes)
        $chars = foreach ($b in $bytes) { $Pool[$b % $Pool.Length] }
        return -join $chars
    }
    finally {
        $rng.Dispose()
    }
}

function Invoke-KitShuffleString {
    param([Parameter(Mandatory)][string] $Value)
    $chars = $Value.ToCharArray()
    $n = $chars.Length
    if ($n -le 1) { return $Value }
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        for ($i = $n - 1; $i -gt 0; $i--) {
            $buf = [byte[]]::new(4)
            $rng.GetBytes($buf)
            $j = [BitConverter]::ToUInt32($buf, 0) % ($i + 1)
            $tmp = $chars[$i]
            $chars[$i] = $chars[$j]
            $chars[$j] = $tmp
        }
        return -join $chars
    }
    finally {
        $rng.Dispose()
    }
}

# Swaps the first and last character if $Value starts with '-'. Nothing in this kit passes a
# generated secret as a bare CLI argument today (every call site embeds it in a larger string:
# KEY=VALUE, "key:secret", "client_secret=value"), but a value that could be mistaken for a flag by
# some future consumer is a cheap footgun to remove at generation time.
function Remove-KitLeadingDash {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure string manipulation that returns a possibly-rearranged string; the Remove- verb triggers this rule but nothing is mutated.')]
    param([Parameter(Mandatory)][string] $Value)
    if ($Value.Length -gt 1 -and $Value[0] -eq '-') {
        $chars = $Value.ToCharArray()
        $last = $chars.Length - 1
        $first = $chars[0]
        $chars[0] = $chars[$last]
        $chars[$last] = $first
        return -join $chars
    }
    return $Value
}

function New-KitSecret {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure in-memory random-string generator with no side effects; the New- verb triggers this rule but nothing external changes.')]
    param(
        [Parameter(Mandatory)][int] $Length,
        [ValidateSet('full', 'safe')][string] $Pool = 'full'
    )
    $special = if ($Pool -eq 'safe') { $script:KitSpecialSafe } else { $script:KitSpecialFull }
    $all = $script:KitLower + $script:KitUpper + $script:KitDigit + $special
    $guaranteed = (Get-KitRandomChars $script:KitLower 1) + (Get-KitRandomChars $script:KitUpper 1) +
    (Get-KitRandomChars $script:KitDigit 1) + (Get-KitRandomChars $special 1)
    $rest = Get-KitRandomChars $all ($Length - 4)
    $result = Remove-KitLeadingDash (Invoke-KitShuffleString ($guaranteed + $rest))
    if ($result.Length -ne $Length) {
        Stop-KitWithError "secret generation produced $($result.Length) characters instead of $Length"
    }
    return $result
}

function New-KitBase64Key {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Pure in-memory generator of random bytes encoded as base64, with no side effects; same false positive as New-KitSecret.')]
    param([int] $Bytes = 32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $buf = [byte[]]::new($Bytes)
        $rng.GetBytes($buf)
        return [Convert]::ToBase64String($buf)
    }
    finally {
        $rng.Dispose()
    }
}

# ------------------------------------------------------------------------------------------------
# Compose's resolved model (DMS-1740 decision 9)
# ------------------------------------------------------------------------------------------------

# The project, the database engine, the published ports and addresses, PUBLIC_ORIGIN and the
# PostgreSQL image decide what reset deletes, which engine's checks run, which ports are probed and
# whether start goes ahead. They are read from Compose's own resolved model, never from
# .env directly: Compose's dotenv syntax (export, quotes, NAME: value, multiline quoted values,
# interpolation, and exported variables winning) is wider than any re-implementation here.

# Microsoft's page lists the terms of many products, so the prompt also names the entry to open there. It
# must match the SQL Server version and edition of MSSQL_BASE_IMAGE and MSSQL_PID. Same in lib.sh.
$script:KitSqlServerLicenseUrl = 'https://aka.ms/useterms'
$script:KitSqlServerLicenseEntry = 'SQL Server 2025 Developer, Express, Evaluation'

# Invoke-KitWithEnvironment -Values H -ScriptBlock B -- runs B with each NAME=value in hashtable H set
# in the process environment (a $null value removes NAME), restoring every previous value (or
# absence) in a finally. Internal plumbing for the per-call values of the model reads and `up`.
function Invoke-KitWithEnvironment {
    param([hashtable] $Values = @{}, [Parameter(Mandatory)][scriptblock] $ScriptBlock)
    # Not @{}, which ignores letter case: on Linux and macOS, x and X are two variables. All are saved before
    # any is set, because on Windows they are one.
    $saved = [hashtable]::new([StringComparer]::Ordinal)
    foreach ($name in $Values.Keys) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    foreach ($name in $Values.Keys) {
        if ($null -eq $Values[$name]) { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($name, [string]$Values[$name]) }
    }
    try {
        & $ScriptBlock
    }
    finally {
        # A variable that was absent must be removed, not set to $null: PowerShell passes $null to
        # a .NET string parameter as '', which would leave it defined but empty -- and Compose reads
        # an empty DATABASE_ENGINE as unset, falling back to postgresql.
        foreach ($name in $saved.Keys) {
            if ($null -eq $saved[$name]) { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
            else { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
    }
}

# Get-KitMapValue -Map M -Path a,b,c -- M.a.b.c from ConvertFrom-Json -AsHashtable output, or '' when
# any step is missing (Set-StrictMode makes a missing property an error on PSCustomObjects).
function Get-KitMapValue {
    param($Map, [string[]] $Path)
    $node = $Map
    foreach ($step in $Path) {
        if ($null -eq $node) { return '' }
        if ($step -match '^\d+$') {
            $items = @($node)
            $index = [int]$step
            if ($index -ge $items.Count) { return '' }
            $node = $items[$index]
        }
        elseif ($node -is [System.Collections.IDictionary]) {
            if (-not $node.Contains($step)) { return '' }
            $node = $node[$step]
        }
        else {
            return ''
        }
    }
    if ($null -eq $node) { return '' }
    return "$node"
}

# Get-KitModelPortField -Map M -Service S -Target T -Key K -- K (published, host_ip, ...) of the entry
# in S's ports list whose container port is T, from ConvertFrom-Json -AsHashtable output of
# `docker compose config`; '' if there is no such entry. lib.sh's _kit_model_port does the same.
function Get-KitModelPortField {
    param($Map, [string] $Service, [string] $Target, [string] $Key)
    for ($i = 0; ; $i++) {
        $entryTarget = Get-KitMapValue -Map $Map -Path @('services', $Service, 'ports', "$i", 'target')
        if ($entryTarget -eq '') { return '' }
        if ($entryTarget -eq $Target) {
            return Get-KitMapValue -Map $Map -Path @('services', $Service, 'ports', "$i", $Key)
        }
    }
}

# Stop-KitComposeConfigError -Lines L -- fatal: `docker compose config` failed, with stderr lines L.
# Compose's errors about .env quote the line they can't parse, and its warnings name the text after a
# '$', so either can print part of a password (NFR-SEC-3). Only what is known to be safe is shown,
# rebuilt from the recognized message, and everything else gets fixed text. The wording is the same as
# _kit_compose_config_failed in lib.sh.
function Stop-KitComposeConfigError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only writes to stderr and exits; the Stop- verb triggers this rule but no state is mutated.')]
    param([string[]] $Lines = @())
    $Lines = @($Lines | ForEach-Object { "$_" -split '\r?\n' })
    # The engine picks the included compose.db-<engine>.yml and its .env; Compose 2.22 and 2.23 name the
    # missing .env, later versions the .yml. The kit's own two exist, so an error that names one of those
    # is about something else.
    if (@($Lines | Where-Object {
                $_ -cnotmatch 'compose\.db-(postgresql|mssql)\.' -and
                $_ -cmatch 'compose\.db-.*\.(yml|env)'
            }).Count -gt 0) {
        Stop-KitWithError ('DATABASE_ENGINE must be postgresql or mssql (lowercase). Fix it in .env (or ' +
            'the environment) and run again.')
    }
    # Every ${NAME:?...} in the Compose files says "NAME must be set in .env".
    $required = '^(?:.* )?required variable ([A-Z0-9_]+) is missing a value: \1 must be set in \.env$'
    foreach ($line in $Lines) {
        if ($line -cmatch $required) {
            $missing = $Matches[1]
            # Only beta1's .env has CMS_* names. This only picks the wording; nothing is decided from .env.
            $envFile = Get-KitEnvFile
            if ((Test-Path -LiteralPath $envFile) -and
                (Select-String -LiteralPath $envFile -Pattern '^CMS_' -CaseSensitive -Quiet)) {
                Stop-KitWithError ("$missing is not set, and .env has beta1's CMS_* variable names. This " +
                    "looks like a beta1 .env, which also pins beta1 images, so don't add the missing " +
                    'variables to it. Note its KIT_PROJECT_NAME if you changed it, delete .env and run ' +
                    './reset.ps1 -Force, then see ' +
                    "'Upgrading from 8.1.0-beta1' in docs/troubleshooting.md. Nothing was changed.")
            }
            Stop-KitWithError "$missing must be set in .env."
        }
    }
    foreach ($line in $Lines) {
        if ($line -cmatch '^invalid hostPort: ([^ ]+)$') {
            Stop-KitWithError "A port in .env is not a valid port number: $($Matches[1])."
        }
    }
    Stop-KitWithError ("Compose could not read .env or a Compose file. Its message isn't shown here " +
        'because it can contain a value from .env, such as a password. Likely causes in .env: a quote ' +
        "that is never closed, a line with no '=', text after a closing quote, or '`${' in a value " +
        "(write '`$' as '`$`$'). To see the message, run 'docker compose config -q' in $script:KitDir, " +
        "and don't share its output.")
}

# Read-KitProjectFile -Lines L -Values H -- what Compose resolves from a Compose file given as lines L, from
# $KitDir and with the per-call values in H: Project, List (the command list of its service) and Warned (the
# variables that Compose says aren't set). Throws if Compose can't read it.
function Read-KitProjectFile {
    param([Parameter(Mandatory)][string[]] $Lines, [Parameter(Mandatory)][hashtable] $Values)
    $ErrorActionPreference = 'Continue'
    $output = Invoke-KitWithEnvironment -Values $Values -ScriptBlock {
        Push-Location $script:KitDir
        try { $Lines | & docker compose -f - config --format json 2>&1 }
        finally { Pop-Location }
    }
    if ($LASTEXITCODE -ne 0) { throw 'docker compose config failed.' }
    $json = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
    $map = $json | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    $warned = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
            ForEach-Object { "$_" -split '\r?\n' } |
            ForEach-Object {
                if ($_ -cmatch '"([A-Za-z_][A-Za-z0-9_]*)\\?" variable is not set\.') { $Matches[1] }
            })
    return [pscustomobject]@{
        Project = "$($map['name'])"
        List    = @($map['services']['names']['command'])
        Warned  = $warned
    }
}

# Test-KitProjectIncomplete -Project P [-Values H] -- true if the project name P that Compose resolved with
# the per-call values H isn't the full name: a variable it uses is empty, not set or set below it in .env, or
# .env's name wasn't used. If that can't be told, it is true too: reset must not delete on a guess.
# _kit_project_incomplete in lib.sh does the same and explains how. The names and values can be part of a
# password (NFR-SEC-3), so they are never printed or passed as a program's argument.
function Test-KitProjectIncomplete {
    param([Parameter(Mandatory)][string] $Project, [hashtable] $Values = @{})
    $base = [hashtable]::new([StringComparer]::Ordinal) # case-sensitive; see Invoke-KitWithEnvironment
    foreach ($name in $Values.Keys) { $base[$name] = $Values[$name] }
    $base['COMPOSE_DISABLE_ENV_FILE'] = $null
    $base['COMPOSE_ENV_FILES'] = $null
    if (-not $env:COMPOSE_PROJECT_NAME) { $base['COMPOSE_PROJECT_NAME'] = $null }
    $text = [System.IO.File]::ReadAllText((Get-KitEnvFile))
    $names = @([regex]::Matches($text, '\$\{?([A-Za-z_][A-Za-z0-9_]*)') |
            ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique -CaseSensitive)
    $file = @("name: `${KIT_PROJECT_NAME:-$Project}", 'services:', '  names:', '    image: none',
        '    command:', '      - "KIT_PROJECT_NAME=${KIT_PROJECT_NAME-set}"')
    foreach ($name in $names) { $file += "      - `"$name=`${$name-}`"" }
    try {
        $first = Read-KitProjectFile -Lines $file -Values $base
        if ($first.Project -cne $Project) { return $true }

        $pairs = [hashtable]::new([StringComparer]::Ordinal)
        if ($first.List[0] -ceq 'KIT_PROJECT_NAME=') { $pairs['KIT_PROJECT_NAME'] = '0' }
        $session = [hashtable]::new([Environment]::GetEnvironmentVariables(), [StringComparer]::Ordinal)
        for ($i = 0; $i -lt $names.Count; $i++) {
            $name = $names[$i]
            if ($session[$name]) { continue }
            # Windows can't hold two variables that differ only in letter case, and to Compose .env's is
            # another variable than the session's, so this one can't be told.
            if ($IsWindows -and -not $session.ContainsKey($name) -and @($session.Keys) -contains $name) {
                return $true
            }
            $value = $first.List[$i + 1].Substring($name.Length + 1)
            if ($value -cnotmatch '^[a-z0-9_-]+\z' -or $first.Warned -ccontains $name) { $value = '0' }
            $pairs[$name] = $value
        }

        $sets = @(foreach ($name in $pairs.Keys) { @{ $name = $pairs[$name] } })
        if ($pairs.Count -gt 1) { $sets += $pairs }
        foreach ($set in $sets) {
            $all = [hashtable]::new($base, [StringComparer]::Ordinal)
            foreach ($name in $set.Keys) { $all[$name] = $set[$name] }
            if ((Read-KitProjectFile -Lines $file -Values $all).Project -cne $Project) { return $true }
        }
        return $false
    }
    catch { return $true }
}

# Get-KitComposeModel [-Values H] -- reads Compose's resolved model, from $KitDir, in this process's
# environment plus the per-call values in hashtable H (which outrank .env, even inside .env
# interpolation; a $null value removes that variable for this read only), and returns an object
# with:
#   Project              the top-level name (the Compose project)
#   Engine               AppSettings__Datastore of the config service
#   Template             DATABASE_TEMPLATE of the init-template service
#   DbPort               the db service's published host port, or range (5435-5440)
#   DbImage              the db service's image (POSTGRES_IMAGE on PostgreSQL)
#   HttpsPort            nginx's published host port for 443 (HTTPS_PORT)
#   HttpPort             nginx's published host port for 80 (HTTP_PORT)
#   NginxAddress         the host address nginx publishes them on (BIND_ADDRESS)
#   PublicOrigin         PUBLIC_ORIGIN of the init-bootstrap service
#   DmsPathBase          DMS_PATH_BASE of the init-bootstrap service (the path base written into the
#                        bootstrap credential file)
#   CsPathBase           CONFIGURATION_SERVICE_PATH_BASE of the nginx service
#   MssqlBaseImageSet    db's MSSQL_BASE_IMAGE build arg is non-empty
#   SqlcmdPinsSet        init-identity's SQLCMD_VERSION and SQLCMD_SHA256 build args (the go-sqlcmd
#                        pins of a SQL Server tools build) are both non-empty
#   UnsetReference       Compose warned that a '$NAME' it read isn't set, so it dropped that part of a
#                        value. The warning's text is never kept: the name can be part of a password
#   MssqlDbName          MSSQL_DB_NAME of the db service (empty on PostgreSQL)
#   MssqlSaPasswordSet   db's MSSQL_SA_PASSWORD is non-empty
#   MssqlSaPasswordOk    db's MSSQL_SA_PASSWORD has only characters the kit accepts
#                        (Test-KitMssqlPasswordUsable)
#   MssqlSaPasswordStrong
#                        it meets SQL Server's sa password rule (Test-KitMssqlPasswordStrong); the
#                        value itself is never kept
# With no .env yet, it reads .env.example instead (--env-file is honored only when ./.env is
# missing). Every field is validated on every read; anything else is fatal, naming the setting. If
# Compose can't read the configuration, that is fatal too, without its message
# (Stop-KitComposeConfigError).
# The model holds secrets: it stays in a local variable, never logged or written to a file.
function Get-KitComposeModel {
    param([hashtable] $Values = @{})
    $ErrorActionPreference = 'Continue'
    $envArgs = @()
    if (-not (Test-Path -LiteralPath (Get-KitEnvFile))) { $envArgs = @('--env-file', '.env.example') }
    $output = Invoke-KitWithEnvironment -Values $Values -ScriptBlock {
        Push-Location $script:KitDir
        try {
            & docker compose @envArgs config --format json 2>&1
        }
        finally {
            Pop-Location
        }
    }
    $exitCode = $LASTEXITCODE
    $errors = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } |
        ForEach-Object { "$_" })
    $json = (@($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n")
    $output = $null
    $model = $null
    if ($exitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($json)) {
        try { $model = $json | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $model = $null }
    }
    $json = $null
    if ($null -eq $model) {
        Stop-KitComposeConfigError -Lines $errors
    }
    $unsetReference = @($errors | Where-Object {
            $_ -cmatch 'variable is not set\. Defaulting to a blank string'
        }).Count -gt 0
    $errors = $null

    $saPassword = Get-KitMapValue $model @('services', 'db', 'environment', 'MSSQL_SA_PASSWORD')
    $identityBuildArgs = @('services', 'init-identity', 'build', 'args')
    $bootstrapEnvironment = @('services', 'init-bootstrap', 'environment')
    $nginxEnvironment = @('services', 'nginx', 'environment')
    $sqlcmdPinsSet = [bool](Get-KitMapValue $model ($identityBuildArgs + 'SQLCMD_VERSION')) -and
        [bool](Get-KitMapValue $model ($identityBuildArgs + 'SQLCMD_SHA256'))
    $result = [pscustomobject]@{
        Project            = Get-KitMapValue $model @('name')
        Engine             = Get-KitMapValue $model @('services', 'config', 'environment', 'AppSettings__Datastore')
        Template           = Get-KitMapValue $model @('services', 'init-template', 'environment', 'DATABASE_TEMPLATE')
        DbPort             = Get-KitMapValue $model @('services', 'db', 'ports', '0', 'published')
        DbImage            = Get-KitMapValue $model @('services', 'db', 'image')
        HttpsPort          = Get-KitModelPortField -Map $model -Service 'nginx' -Target '443' -Key 'published'
        HttpPort           = Get-KitModelPortField -Map $model -Service 'nginx' -Target '80' -Key 'published'
        NginxAddress       = Get-KitModelPortField -Map $model -Service 'nginx' -Target '443' -Key 'host_ip'
        PublicOrigin       = Get-KitMapValue $model ($bootstrapEnvironment + 'PUBLIC_ORIGIN')
        DmsPathBase        = Get-KitMapValue $model ($bootstrapEnvironment + 'DMS_PATH_BASE')
        CsPathBase         = Get-KitMapValue $model ($nginxEnvironment + 'CONFIGURATION_SERVICE_PATH_BASE')
        MssqlBaseImageSet  = [bool](Get-KitMapValue $model @('services', 'db', 'build', 'args', 'MSSQL_BASE_IMAGE'))
        SqlcmdPinsSet      = $sqlcmdPinsSet
        UnsetReference     = $unsetReference
        MssqlDbName        = Get-KitMapValue $model @('services', 'db', 'environment', 'MSSQL_DB_NAME')
        MssqlSaPasswordSet = [bool]$saPassword
        MssqlSaPasswordOk  = Test-KitMssqlPasswordUsable -Value $saPassword
        MssqlSaPasswordStrong = Test-KitMssqlPasswordStrong -Value $saPassword
    }
    $saPassword = $null
    $model = $null

    if ($result.Project -cnotmatch '^[a-z0-9][a-z0-9_-]*$') {
        Stop-KitWithError ("Compose resolved the project name '$($result.Project)', which is not valid. " +
            'Check KIT_PROJECT_NAME (and COMPOSE_PROJECT_NAME, if set) in .env and the environment.')
    }
    if ($result.Engine -cnotin @('postgresql', 'mssql')) {
        Stop-KitWithError ('DATABASE_ENGINE must be postgresql or mssql (lowercase); Compose resolved ' +
            "'$($result.Engine)'. Fix it in .env (or the environment) and run again.")
    }
    if ($result.Template -cnotin @('minimal', 'populated')) {
        Stop-KitWithError ('DATABASE_TEMPLATE must be minimal or populated; Compose resolved ' +
            "'$($result.Template)'. Fix it in .env (or the environment) and run again.")
    }
    $portVar = if ($result.Engine -ceq 'mssql') { 'MSSQL_PORT' } else { 'POSTGRES_PORT' }
    if ($result.DbPort -notmatch '^[0-9]+(-[0-9]+)?$') {
        Stop-KitWithError "$portVar must be a port number; Compose resolved '$($result.DbPort)'."
    }
    return $result
}

# Assert-KitSessionOption -Engine E -Template T -- checks against the process environment, which
# is exact. An exported but empty DATABASE_ENGINE would make Compose fall back to postgresql
# silently. An option whose variable is also set in this session with a different value would
# reach `up` while every later wrapper and raw `docker compose` used the session value.
function Assert-KitSessionOption {
    param([string] $Engine, [string] $Template)
    $sessionEngine = [Environment]::GetEnvironmentVariable('DATABASE_ENGINE')
    $sessionTemplate = [Environment]::GetEnvironmentVariable('DATABASE_TEMPLATE')
    if ($null -ne $sessionEngine -and $sessionEngine -ceq '') {
        Stop-KitWithError ('DATABASE_ENGINE is set but empty in this session. Remove it ' +
            '(Remove-Item Env:DATABASE_ENGINE) or give it a value (postgresql or mssql).')
    }
    if ($Engine -and $null -ne $sessionEngine -and $sessionEngine -cne $Engine) {
        Stop-KitWithError ("-DatabaseEngine $Engine conflicts with DATABASE_ENGINE=$sessionEngine set " +
            'in this session, which later commands would use. Remove it or make them match.')
    }
    if ($Template -and $null -ne $sessionTemplate -and $sessionTemplate -cne $Template) {
        Stop-KitWithError ("-Template $Template conflicts with DATABASE_TEMPLATE='$sessionTemplate' set " +
            'in this session, which later commands would use. Remove it or make them match.')
    }
}

# Assert-KitProjectResolved -Model M [-Values H] -- with KIT_PROJECT_NAME=edfi-pilot$SUFFIX and SUFFIX empty,
# not set or set below that line, Compose resolves edfi-pilot, which can be another copy of the kit on this
# host. H is the one M was read with. reset always calls this, before it deletes anything. start calls it on
# SQL Server only: a PostgreSQL .env like that has always started, and must keep working. It isn't part of the
# model because it needs reads of its own. kit_check_project_resolved in lib.sh does the same.
function Assert-KitProjectResolved {
    param([Parameter(Mandatory)] $Model, [hashtable] $Values = @{})
    if (-not (Test-KitProjectIncomplete -Project $Model.Project -Values $Values)) { return }
    Stop-KitWithError ("Compose resolved project '$($Model.Project)', which may belong to another copy of " +
        "the kit: KIT_PROJECT_NAME (or COMPOSE_PROJECT_NAME) is empty, uses a variable that isn't set, is " +
        "empty or is set below it in .env, or isn't read from .env. Write the full name in .env, unset what " +
        'this shell exports for it, and run again. Nothing was changed.')
}

# Stop-KitVolumeListError -Project P [-Volume V] -- fatal: `docker volume ls` failed for P. An empty
# listing must mean "no such volume", never "couldn't look": every caller guards something (an engine
# switch, reset's cleanup, the PostgreSQL 18 check, a fresh .env over existing data). The wording is
# the same as _kit_volume_list_failed in lib.sh. It claims nothing about changes, because in reset it
# runs after `down -v`.
function Stop-KitVolumeListError {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Only writes to stderr and exits; the Stop- verb triggers this rule but no state is mutated.')]
    param([Parameter(Mandatory)][string] $Project, [string] $Volume)
    $what = "the Docker volumes of Compose project '$Project'"
    if ($Volume) { $what += " (looking for its $Volume volume)" }
    Stop-KitWithError "Could not list $what. Check that Docker is running, then try again."
}

# Get-KitProjectVolume -Project P -Volume V -- the name of P's V volume if it exists, matched by both
# Compose labels (the name alone could belong to another project); '' if it doesn't. A failed listing
# is fatal (Stop-KitVolumeListError).
function Get-KitProjectVolume {
    param([Parameter(Mandatory)][string] $Project, [Parameter(Mandatory)][string] $Volume)
    $names = & docker volume ls -q --filter "label=com.docker.compose.project=$Project" `
        --filter "label=com.docker.compose.volume=$Volume" 2>$null
    if ($LASTEXITCODE -ne 0) { Stop-KitVolumeListError -Project $Project -Volume $Volume }
    return "$(@($names | Where-Object { $_ }) | Select-Object -First 1)"
}

# Assert-KitEngineVolume -Project P -Engine E [-StartHint S] -- DMS-1740 decision 10: a database
# initialized with one engine can't be reused by the other, so stop (changing nothing) if P already
# holds the other engine's database volume. A restart on the matching volume proceeds.
function Assert-KitEngineVolume {
    param(
        [Parameter(Mandatory)][string] $Project,
        [Parameter(Mandatory)][string] $Engine,
        [string] $StartHint = './start.ps1'
    )
    if ($Engine -ceq 'mssql') { $other = 'db-data'; $otherLabel = 'PostgreSQL' }
    else { $other = 'mssql-data'; $otherLabel = 'SQL Server' }
    $found = Get-KitProjectVolume -Project $Project -Volume $other
    if (-not $found) { return }
    Stop-KitWithError ("DATABASE_ENGINE selects $Engine, but project '$Project' already holds a " +
        "$otherLabel database (volume $found). Switching engines needs a reset, which DELETES that " +
        "data: run ./reset.ps1, then $StartHint. Nothing was changed.")
}

# Assert-KitSqlServerRequired -Model M -- on a SQL Server model: Compose no longer requires these (so
# stop and reset still parse an older .env), so start does. UnsetReference is refused here, on SQL Server
# only: a PostgreSQL .env with an unescaped '$' has always started (with the shortened value), and must
# keep working. It comes before the password checks, which would otherwise report a password such as
# '$Name1' as empty. The host comes first: on another architecture no setting helps (FR-PLAT-4). Docker's
# own architecture is read, not this session's, because the images run there.
function Assert-KitSqlServerRequired {
    param([Parameter(Mandatory)] $Model)
    $arch = "$(& docker info --format '{{.Architecture}}' 2>$null)".Trim()
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ("Could not read Docker's architecture (docker info failed). Check that Docker " +
            'is running, then try again. Nothing was started.')
    }
    if ($arch -cnotin @('x86_64', 'amd64')) {
        Stop-KitWithError ('SQL Server needs an amd64 host, because Microsoft publishes its container ' +
            "image for amd64 only; Docker reports '$arch'. On this machine, use PostgreSQL " +
            '(DATABASE_ENGINE=postgresql). Nothing was started.')
    }
    if (-not $Model.MssqlBaseImageSet) {
        Stop-KitWithError ('MSSQL_BASE_IMAGE is empty. Copy it from .env.example into .env (it pins the ' +
            'SQL Server base image the kit builds its database image from). Nothing was started.')
    }
    if (-not $Model.SqlcmdPinsSet) {
        Stop-KitWithError ('SQLCMD_VERSION or SQLCMD_SHA256 is empty. Copy both lines from the "Pinned ' +
            'images and tools" section of .env.example into .env (they pin the go-sqlcmd release the ' +
            'SQL Server tools image adds). Nothing was started.')
    }
    if ($Model.UnsetReference) {
        Stop-KitWithError ("A value in .env has a '`$' followed by a name that isn't set, so Compose " +
            "dropped that part of it. Write a literal '`$' as '`$`$'; check MSSQL_SA_PASSWORD first. The " +
            "name isn't shown here because it can be part of a password. Nothing was started.")
    }
    if (-not $Model.MssqlSaPasswordSet) {
        Stop-KitWithError ('MSSQL_SA_PASSWORD is empty. Set it in .env (8 to 128 characters, from ' +
            'three of uppercase, lowercase, digits and symbols). Nothing was started.')
    }
    if (-not $Model.MssqlSaPasswordOk) {
        Stop-KitWithError ("MSSQL_SA_PASSWORD can't be used. This pilot kit accepts only plain ASCII " +
            "characters in it (no accented letters or emoji); that is the kit's own restriction, not SQL " +
            "Server's. It also must not contain a semicolon, a quote or a control character, start with " +
            "'=', or start or end with a space, because the kit puts it into SQL Server connection " +
            'strings. Choose another value in .env. If SQL Server has already initialized its database ' +
            "with the old value, also run ./reset.ps1, which deletes the kit's data. Nothing was started.")
    }
    if (-not $Model.MssqlSaPasswordStrong) {
        Stop-KitWithError ("MSSQL_SA_PASSWORD doesn't meet SQL Server's rules: it needs 8 to 128 " +
            'characters, from three of uppercase, lowercase, digits and symbols. Choose another value in ' +
            '.env. Nothing was started.')
    }
    # The rule sqlserver/entrypoint.sh enforces in the container; lib.sh's _kit_mssql_db_name_valid explains
    # the length and the reserved names. -cnotmatch and \z: -notmatch would also accept the Kelvin sign as a
    # K, and $ a trailing line break. The reserved names match in any letter case.
    $reserved = '^(master|model|msdb|tempdb|mssqlsystemresource|con|prn|aux|nul|com[1-9]|lpt[1-9])\z'
    if ($Model.MssqlDbName -cnotmatch '^[A-Za-z0-9_]{1,123}\z' -or $Model.MssqlDbName -match $reserved) {
        Stop-KitWithError ('MSSQL_DB_NAME must be 1-123 letters (A-Z, a-z), digits or underscores, and not ' +
            'a name SQL Server reserves, such as master or model; Compose resolved ' +
            "'$($Model.MssqlDbName)'. Set it in .env. Nothing was started.")
    }
}

# Test-KitMssqlPasswordUsable -Value V -- true if V has only characters the kit accepts. It goes
# unquoted into the kit's SQL Server connection strings (compose.db-mssql.env, init/db-mssql.sh), and
# Microsoft.Data.SqlClient can't parse a value with ';' in it, a leading or trailing quote, a leading
# '=' (read as an escaped '=' in the key), or some control characters, and it trims leading and
# trailing spaces. So, identically in lib.sh's _kit_mssql_password_usable: only printable ASCII
# (0x20-0x7E), no semicolon, single or double quote anywhere, no leading '=', and no leading or trailing
# space. ASCII only is the kit's own restriction: SQL Server accepts other characters, but
# Get-KitComposeModel decodes Compose's UTF-8 output with the console code page (437 on a default
# Windows console), which changes how many of them there seem to be, and lib.sh counts bytes. Neither
# could tell whether SQL Server would take the value, and reset -Start would delete the data first.
# lib.sh checks the value as YAML without decoding it (a quote is refused anywhere so YAML's quoting
# can't matter).
function Test-KitMssqlPasswordUsable {
    param([AllowEmptyString()][string] $Value)
    if ($Value -cmatch '[^\x20-\x7E]|[;''"]') { return $false }
    $ordinal = [StringComparison]::Ordinal
    if ($Value.StartsWith('=', $ordinal) -or $Value.StartsWith(' ', $ordinal) -or
        $Value.EndsWith(' ', $ordinal)) {
        return $false
    }
    return $true
}

# Test-KitMssqlPasswordStrong -Value V -- true if V, accepted by Test-KitMssqlPasswordUsable, meets SQL
# Server's sa password rule: 8 to 128 characters, from three of uppercase, lowercase, digits and
# symbols. Compose writes each '$' of a value as '$$', which counts as one character here. lib.sh's
# _kit_mssql_password_strong follows the same rule.
function Test-KitMssqlPasswordStrong {
    param([AllowEmptyString()][string] $Value)
    $plain = $Value.Replace('$$', '$')
    $classes = @('[A-Z]', '[a-z]', '[0-9]', '[^A-Za-z0-9]' | Where-Object { $plain -cmatch $_ }).Count
    return ($plain.Length -ge 8 -and $plain.Length -le 128 -and $classes -ge 3)
}

# Confirm-KitSqlServerLicense [-Accepted] -- DMS-1740 decision 11: every SQL Server start asks; the
# answer is never stored in a file, and any MSSQL_ACCEPT_EULA already set is ignored. Returns only
# if the license was accepted (-Accepted, from -AcceptSqlServerEula, counts as acceptance).
function Confirm-KitSqlServerLicense {
    param([switch] $Accepted)
    Write-KitLog 'SQL Server is Microsoft software. This kit runs SQL Server Developer edition, licensed for'
    Write-KitLog "development and test only. License terms: $script:KitSqlServerLicenseUrl"
    Write-KitLog "(open the entry `"$script:KitSqlServerLicenseEntry`")"
    if ($Accepted) {
        Write-KitLog 'License accepted with -AcceptSqlServerEula.'
        return
    }
    if ([Console]::IsInputRedirected) {
        Stop-KitWithError ('No terminal to ask whether you accept the SQL Server license terms. Read them ' +
            "at $script:KitSqlServerLicenseUrl and, to accept, add -AcceptSqlServerEula to your command.")
    }
    $answer = Read-Host 'Do you accept the SQL Server license terms? [y/N]'
    if ("$answer".Trim() -in @('y', 'yes')) { return }
    Stop-KitWithError 'The SQL Server license terms were not accepted. Nothing was started.'
}

# Find-KitProjectWithoutEnv -- for reset when .env is missing. Only .env says which project this folder's kit
# uses, and the default name in .env.example can belong to another copy of the kit on this host, whose data
# reset must never delete. So returns as Project, in this order:
#   - the project named by KIT_PROJECT_NAME or COMPOSE_PROJECT_NAME set in this session: the user chose it;
#   - the one project with containers started from this folder's compose.yml. Compose records the folder and
#     the Compose files on each container. The folder alone proves nothing: a participant can run another
#     Compose file from it, which is a project of its own;
#   - the default project, if it has no container and no volume, so that there is nothing to delete.
# Anything else is fatal, -Force or not: this compose.yml's containers in several projects, a project that
# also has containers from anywhere else, or a default project that isn't empty and that nothing shows to be
# this kit's. A folder that can't be matched (moved, or reached through a link) ends there too, never in a
# deletion.
# DefaultProject is the project of the .env that start would create. kit_find_project_without_env in lib.sh
# does the same.
function Find-KitProjectWithoutEnv {
    $default = Get-KitComposeModel -Values @{ KIT_PROJECT_NAME = $null; COMPOSE_PROJECT_NAME = $null }
    $result = [pscustomobject]@{ Project = (Get-KitComposeModel).Project; DefaultProject = $default.Project }
    if ($env:KIT_PROJECT_NAME -or $env:COMPOSE_PROJECT_NAME) { return $result }

    # Backquotes inside the template, because PowerShell before 7.3 drops double quotes on the way to docker.
    $format = '{{.Label `com.docker.compose.project`}}\t' +
        '{{.Label `com.docker.compose.project.working_dir`}}\t' +
        '{{.Label `com.docker.compose.project.config_files`}}'
    $lines = & docker ps -a --filter 'label=com.docker.compose.project.working_dir' --format $format 2>$null
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ('Could not list the Docker containers. Check that Docker is running, then try ' +
            'again. Nothing was changed.')
    }
    $composeFile = Join-Path $script:KitDir 'compose.yml'
    # Windows ignores the letter case of a path; elsewhere it counts.
    $comparison = [StringComparison]::Ordinal
    if ($IsWindows) { $comparison = [StringComparison]::OrdinalIgnoreCase }
    $containers = @($lines | Where-Object { $_ } | ForEach-Object {
            $name, $folder, $files = "$_" -split "`t", 3
            # The files are a comma-separated list: a compose.override.yml, for example, adds an entry.
            $isOurs = [string]::Equals($folder, $script:KitDir, $comparison) -and
                ",$files,".Contains(",$composeFile,", $comparison)
            $source = if ($files) { $files } else { $folder }
            [pscustomobject]@{ Project = $name; Source = $source; IsOurs = $isOurs }
        })
    $found = @($containers | Where-Object { $_.IsOurs } | ForEach-Object { $_.Project } |
            Select-Object -Unique)
    $candidate = if ($found.Count -gt 0) { $found[0] } else { $result.Project }
    $others = @($containers | Where-Object { $_.Project -ceq $candidate -and -not $_.IsOurs })
    $elsewhere = @($others | ForEach-Object { $_.Source } | Select-Object -Unique) -join ', '
    $rerun = "`$env:KIT_PROJECT_NAME = '$candidate'; ./reset.ps1; Remove-Item Env:KIT_PROJECT_NAME"

    if ($found.Count -gt 1) {
        Stop-KitWithError ("There is no .env, and the containers started from this folder's compose.yml " +
            "belong to several Compose projects: $($found -join ' '). Nothing was changed. Name the one to " +
            "delete and run again, for example: $rerun")
    }
    if ($found.Count -eq 1) {
        if ($others.Count -gt 0) {
            Stop-KitWithError ("There is no .env, and Compose project '$candidate' has containers started " +
                "from this folder's compose.yml and others that were not ($elsewhere), so its data may " +
                "not be only this kit's. Nothing was changed. To delete it anyway, name the project and " +
                "run again: $rerun")
        }
        $result.Project = $candidate
        return $result
    }
    $volumes = @(Get-KitExistingVolumes -Project $candidate)
    if ($others.Count -eq 0 -and $volumes.Count -eq 0) { return $result }
    $origin = if ($others.Count -gt 0) { "its containers were started from $elsewhere" }
    else { 'it has no containers that show where it came from' }
    Stop-KitWithError ('There is no .env to say which Compose project this kit uses, and no container was ' +
        "started from this folder's compose.yml ($script:KitDir). The default project, '$candidate', " +
        "isn't empty, and it may not be this kit's: $origin. Nothing was changed. If this kit had another " +
        "KIT_PROJECT_NAME, use that name below. To delete the data of '$candidate' anyway, name it and run " +
        "again: $rerun")
}

# Test-KitProject -Project P -- true if P has a container, running or not, or a volume. A failed listing
# is fatal: it must never read as "nothing there".
function Test-KitProject {
    param([Parameter(Mandatory)][string] $Project)
    $containers = @(& docker ps -aq --filter "label=com.docker.compose.project=$Project" 2>$null)
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ("Could not list the containers of Compose project '$Project'. Check that Docker " +
            'is running, then try again. Nothing was changed.')
    }
    $volumes = @(Get-KitExistingVolumes -Project $Project)
    return ($containers.Count + $volumes.Count) -gt 0
}

# Remove-KitEngineVolume -Project P -- DMS-1740 decision 7: `down -v` removes only volumes a selected
# service mounts, so after it remove whatever is left of either engine's database volume and
# pgAdmin's, matched by both labels.
function Remove-KitEngineVolume {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Called only by reset.ps1 after its own confirmation (or -Force).')]
    param([Parameter(Mandatory)][string] $Project)
    foreach ($volume in @('db-data', 'mssql-data', 'pgadmin-data')) {
        $found = Get-KitProjectVolume -Project $Project -Volume $volume
        if (-not $found) { continue }
        & docker volume rm $found *>$null
        if ($LASTEXITCODE -ne 0) { Stop-KitWithError "could not remove volume $found" }
        Write-KitLog "Removed volume $found"
    }
}

# ------------------------------------------------------------------------------------------------
# start.ps1 building blocks (reusable by any future wrapper)
# ------------------------------------------------------------------------------------------------

# Get-KitExistingVolumes -Project P -- names of P's Docker volumes, found by the Compose project
# label (the same set reset.ps1 deletes); none if it has none. A failed listing is fatal
# (Stop-KitVolumeListError).
function Get-KitExistingVolumes {
    param([Parameter(Mandatory)][string] $Project)
    $names = & docker volume ls -q --filter "label=com.docker.compose.project=$Project" 2>$null
    if ($LASTEXITCODE -ne 0) { Stop-KitVolumeListError -Project $Project }
    return @($names | Where-Object { $_ })
}

# Assert-KitDatabaseVolume -- PostgreSQL 18 images keep the cluster in /var/lib/postgresql/<major>/docker
# and compose.db-postgresql.yml mounts db-data at /var/lib/postgresql; pre-18 images keep it in
# /var/lib/postgresql/data. Changing the image does not migrate anything: an 18 container on a
# volume holding a pre-18 cluster (PG_VERSION at the volume root) would silently initialize a second,
# empty cluster, and a pre-18 image on the new mount would not persist its data in db-data. So stop
# here, before `up` can recreate the db container. Nothing is changed or deleted. -Model is a
# PostgreSQL model from Get-KitComposeModel: the project and image are its own.
function Assert-KitDatabaseVolume {
    param([Parameter(Mandatory)] $Model)
    $Project = $Model.Project
    $image = $Model.DbImage
    if (-not $image) { return } # Compose reports the missing variable itself
    if ($image -match '^(\S*/)?postgres:(\d+)' -and [int]$Matches[2] -lt 18) {
        Stop-KitWithError ("POSTGRES_IMAGE pins PostgreSQL $($Matches[2]) ($image), " +
            'but this kit mounts the database volume for PostgreSQL 18 and later, so the data would ' +
            'not be kept. This looks like a beta1 .env, which also pins a beta1 DMS_IMAGE. Note its ' +
            'KIT_PROJECT_NAME if you changed it, delete .env and run ./reset.ps1 -Force, then see ' +
            "'Upgrading from 8.1.0-beta1' in docs/troubleshooting.md. Nothing was changed.")
    }
    $volume = Get-KitProjectVolume -Project $Project -Volume 'db-data'
    if (-not $volume) { return }
    $found = & docker run --rm --entrypoint sh -v "${volume}:/pgdata:ro" $image `
        -c 'cat /pgdata/PG_VERSION 2>/dev/null; exit 0' 2>$null
    if ($LASTEXITCODE -ne 0) {
        Stop-KitWithError ("Could not inspect the Docker volume $volume with $image to check its " +
            'PostgreSQL version (is the image available and the network up?). Nothing was changed.')
    }
    $pgVersion = (($found -join '') -replace '[\r\n\s]', '')
    if ([string]::IsNullOrEmpty($pgVersion)) { return }
    Stop-KitWithError ("The Docker volume $volume holds a PostgreSQL $pgVersion database in the layout " +
        'used before PostgreSQL 18. The PostgreSQL 18 image in this kit cannot use it and would start ' +
        'an empty database next to it. Nothing was changed or deleted. To discard it, run ' +
        './reset.ps1 -Force. If this .env came from beta1, see ' +
        "'Upgrading from 8.1.0-beta1' in docs/troubleshooting.md first.")
}

# Get-KitSecretKeys -Path P -- the variable names in .env.example's secrets: everything under a
# section whose header mentions "secrets", plus any name that looks like a password, secret, or
# encryption key.
function Get-KitSecretKeys {
    param([Parameter(Mandatory)][string] $Path)
    $inHeader = $false
    $section = ''
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -match '^# ----------') {
            $inHeader = -not $inHeader
            if ($inHeader) { $section = '' }
            continue
        }
        if ($inHeader) { $section += " $line"; continue }
        if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
        $key = ($line -split '=', 2)[0]
        if ($section -match 'secret' -or $key -match 'PASSWORD|SECRET|ENCRYPTION_KEY') { $key }
    }
}

# Initialize-KitEnvFile [-Values H] -- see the public API comment above. H goes to the
# Get-KitComposeModel call of a missing .env only, so that start's options decide which engine's
# settings Compose requires there (a SQL Server start never needs PostgreSQL's).
function Initialize-KitEnvFile {
    param([hashtable] $Values = @{})
    $envFile = Get-KitEnvFile
    $exampleFile = Join-Path $script:KitDir '.env.example'
    if (-not (Test-Path -LiteralPath $exampleFile)) {
        Stop-KitWithError ".env.example not found in $script:KitDir"
    }

    if (-not (Test-Path -LiteralPath $envFile)) {
        # New secrets would not match an existing database or the CS state encrypted with the old
        # keys, so refuse rather than generate them. Nothing is deleted here. With .env missing,
        # Get-KitComposeModel reads .env.example under this session's environment, so Compose applies
        # its own precedence and normalization (KIT_PROJECT_NAME=PilotA is project pilota).
        $model = Get-KitComposeModel -Values $Values
        $volumes = @(Get-KitExistingVolumes -Project $model.Project)
        if ($volumes.Count -gt 0) {
            Stop-KitWithError (".env is missing, but this kit's Docker volumes already exist: " +
                ($volumes -join ', ') + '. Freshly generated secrets would not match the existing ' +
                "database and encrypted CS state. Restore the original .env into $script:KitDir, " +
                'or run ./reset.ps1 to DELETE that data and start fresh.')
        }
        Write-KitLog 'No .env found. Creating one from .env.example with freshly generated local secrets.'

        # Generate every secret before touching .env, so a failure can't leave a half-written file.
        $secrets = [ordered]@{
            POSTGRES_PASSWORD           = New-KitSecret -Length 32 -Pool safe
            CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET   = New-KitSecret -Length 48 -Pool full
            CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET  = New-KitSecret -Length 48 -Pool full
            CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET     = New-KitSecret -Length 48 -Pool full
            CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY = New-KitSecret -Length 32 -Pool safe
            CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY = New-KitBase64Key -Bytes 32
            PGADMIN_DEFAULT_PASSWORD    = New-KitSecret -Length 32 -Pool safe
            # The safe pool already meets SQL Server's sa password rule (three of four character classes).
            MSSQL_SA_PASSWORD           = New-KitSecret -Length 32 -Pool safe
        }

        # Owner-only (0600) before any secret is written; Copy-Item would keep the template's mode.
        # Windows has no Unix mode bits, so skip it there.
        [System.IO.File]::WriteAllBytes($envFile, [byte[]]::new(0))
        if (-not $IsWindows) {
            [System.IO.File]::SetUnixFileMode($envFile,
                [System.IO.UnixFileMode]::UserRead -bor [System.IO.UnixFileMode]::UserWrite)
        }
        [System.IO.File]::WriteAllBytes($envFile, [System.IO.File]::ReadAllBytes($exampleFile))

        foreach ($name in $secrets.Keys) {
            Set-KitEnvValue -Name $name -Value $secrets[$name]
        }

        Write-KitLog 'Generated local secrets for POSTGRES_PASSWORD, CONFIGURATION_SERVICE_SERVICE_CLIENT_SECRET,'
        Write-KitLog 'CONFIGURATION_SERVICE_READONLY_CLIENT_SECRET, CONFIGURATION_SERVICE_ADMIN_CLIENT_SECRET, CONFIGURATION_SERVICE_DATABASE_ENCRYPTION_KEY,'
        Write-KitLog 'CONFIGURATION_SERVICE_IDENTITY_ENCRYPTION_KEY, PGADMIN_DEFAULT_PASSWORD, and MSSQL_SA_PASSWORD.'
        Write-KitLog "Values are never printed; see $envFile if you need one of them."
        return
    }

    $missing = @()
    foreach ($line in Get-Content -LiteralPath $exampleFile) {
        if ($line -match '^\s*#' -or $line -match '^\s*$') { continue }
        $key = ($line -split '=', 2)[0]
        if ([string]::IsNullOrEmpty($key)) { continue }
        if (-not (Test-KitEnvHasKey -Name $key)) { $missing += $key }
    }

    if ($missing.Count -gt 0) {
        Write-KitWarn (".env exists but is missing variables present in .env.example: " +
            ($missing -join ', '))
        Write-KitWarn "Add them to $envFile (existing values in .env are never changed automatically)."
        Write-KitWarn 'Defaults from .env.example (secret defaults are not shown; set your own values):'
        $secretKeys = @(Get-KitSecretKeys -Path $exampleFile)
        foreach ($key in $missing) {
            if ($secretKeys -contains $key) {
                Write-KitWarn "  $key=<secret: set your own value>"
                continue
            }
            $pattern = '^' + [regex]::Escape($key) + '='
            $defaultLine = (Select-String -LiteralPath $exampleFile -Pattern $pattern |
                Select-Object -First 1).Line
            Write-KitWarn "  $defaultLine"
        }
    }
}

# Assert-KitPublicOrigin -- PUBLIC_ORIGIN must carry the same port as HTTPS_PORT (none, or :443, for
# 443). Otherwise the printed URLs, the saved credential files, and the CORS origins all point at
# the wrong port. Both values come from -Model (Get-KitComposeModel), as Compose resolves them (quotes,
# inline comments, defaults and session values included).
function Assert-KitPublicOrigin {
    param([Parameter(Mandatory)] $Model)
    $port = "$($Model.HttpsPort)"
    $origin = "$($Model.PublicOrigin)"
    $trimmed = $origin.TrimEnd('/')
    $base = $trimmed
    $effective = '443'
    if ($trimmed -match '^(.*):([0-9]+)$') {
        $base = $Matches[1]
        $effective = $Matches[2]
    }
    if ($effective -eq $port) { return }
    $expected = if ($port -eq '443') { $base } else { "${base}:$port" }
    Stop-KitWithError ("HTTPS_PORT is $port but PUBLIC_ORIGIN is $origin, which implies port " +
        "$effective. Set PUBLIC_ORIGIN=$expected in $(Get-KitEnvFile) (or change HTTPS_PORT to match).")
}

# Assert-KitPortsDistinct -Model M -- two of the kit's own ports set to the same number:
# Assert-KitPortsFree can't see that, because neither is in use yet, and Docker refuses the second one only
# during `up`. NGINX publishes HTTPS_PORT and HTTP_PORT on one address, so those two always collide. The
# database port is on 127.0.0.1, so it collides with them only when NGINX is there too or on 0.0.0.0; Docker
# accepts the same port on 127.0.0.2, :: or ::1. Port 0 and a range (8000-8010) never collide: Docker picks a
# free port for each.
function Assert-KitPortsDistinct {
    param([Parameter(Mandatory)] $Model)
    $https = @{ Name = 'HTTPS_PORT'; Port = "$($Model.HttpsPort)" }
    $http = @{ Name = 'HTTP_PORT'; Port = "$($Model.HttpPort)" }
    $dbVar = if ($Model.Engine -ceq 'mssql') { 'MSSQL_PORT' } else { 'POSTGRES_PORT' }
    $db = @{ Name = $dbVar; Port = "$($Model.DbPort)" }
    $pairs = @(@{ A = $https; B = $http })
    if ("$($Model.NginxAddress)" -in @('127.0.0.1', '0.0.0.0', '')) {
        $pairs += @{ A = $https; B = $db }
        $pairs += @{ A = $http; B = $db }
    }
    foreach ($pair in $pairs) {
        $port = $pair.A.Port
        if ($port -ceq $pair.B.Port -and $port -cne '0' -and $port -notmatch '-') {
            Stop-KitWithError ("$($pair.A.Name) and $($pair.B.Name) are both $port, but each needs its own " +
                "port. Change one of them in $(Get-KitEnvFile) (or the environment). Nothing was started.")
        }
    }
}

# Test-KitPortInUse -- true if something already accepts TCP connections at Address:Port. A
# connect-and-close probe: it binds nothing and changes nothing; capped at 2 seconds.
function Test-KitPortInUse {
    param(
        [Parameter(Mandatory)][string] $Address,
        [Parameter(Mandatory)][int] $Port
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $connect = $client.ConnectAsync($Address, $Port)
        return ($connect.Wait(2000) -and $client.Connected)
    }
    catch {
        return $false
    }
    finally {
        $client.Dispose()
    }
}

# Get-KitHeldPort -Project P -- the host ports that P's running nginx and db containers publish, each as
# "address port". If Docker can't list them, that is fatal: read as "none", it would report the kit's own
# ports as taken. _kit_held_ports in lib.sh does the same.
function Get-KitHeldPort {
    param([Parameter(Mandatory)][string] $Project)
    $format = '{{range .NetworkSettings.Ports}}{{range .}}{{println .HostIp .HostPort}}{{end}}{{end}}'
    foreach ($service in @('nginx', 'db')) {
        $ids = @(& docker ps -q --filter "label=com.docker.compose.project=$Project" `
                --filter "label=com.docker.compose.service=$service" 2>$null | Where-Object { $_ })
        if ($LASTEXITCODE -eq 0 -and $ids.Count -gt 0) {
            & docker inspect --format $format @ids 2>$null | Where-Object { $_ }
        }
        if ($LASTEXITCODE -ne 0) {
            Stop-KitWithError ('Could not read the ports of the running containers of Compose project ' +
                "'$Project'. " + 'Check that Docker is running, then try again. Nothing was started.')
        }
    }
}

# Assert-KitPortsFree -- fail before `docker compose up` if a host port the kit publishes is taken,
# instead of leaving the user with Compose's bind error after images have been pulled and built. A
# port the kit's own running nginx or db holds is skipped, so re-running start against a running stack
# still exits 0. Either one's: Compose stops every container it replaces before it starts the new ones, so
# the two can exchange ports. A changed port is probed even while its service runs, because Compose would
# remove the working container before it found the new port taken. Each port is probed at the address it is
# published on: NGINX's at BIND_ADDRESS (127.0.0.1 when that is 0.0.0.0, :: or empty), and the database port
# at 127.0.0.1, where compose.db-*.yml always publish it, whatever BIND_ADDRESS is. A listener bound only to
# some other interface is not detected; Compose then reports it. A range (HTTP_PORT=8000-8010) isn't probed:
# Docker picks a free port from it.
#
# The project, the ports and the NGINX address come from -Model (Get-KitComposeModel), as Compose
# resolved them (session and interpolated values included), so what is probed is what `up` binds. The
# database port's variable is POSTGRES_PORT or MSSQL_PORT by engine.
function Assert-KitPortsFree {
    param([Parameter(Mandatory)] $Model)
    $nginxHost = "$($Model.NginxAddress)"
    if ($nginxHost -in @('', '0.0.0.0', '::')) { $nginxHost = '127.0.0.1' }
    $dbVar = if ($Model.Engine -ceq 'mssql') { 'MSSQL_PORT' } else { 'POSTGRES_PORT' }
    $checks = @(
        @{ Name = 'HTTPS_PORT'; Port = "$($Model.HttpsPort)"; Address = $nginxHost },
        @{ Name = 'HTTP_PORT'; Port = "$($Model.HttpPort)"; Address = $nginxHost },
        @{ Name = $dbVar; Port = "$($Model.DbPort)"; Address = '127.0.0.1' }
    )
    $held = @(Get-KitHeldPort -Project $Model.Project)
    $conflicts = @()
    foreach ($check in $checks) {
        $port = $check.Port
        if ($port -match '^[0-9]+-[0-9]+$') { continue }
        if ($port -notmatch '^[0-9]+$') {
            Stop-KitWithError "$($check.Name) must be a port number; Compose resolved '$port'."
        }
        # Held on that address, or on all of them.
        $ours = @($check.Address, '0.0.0.0', '::' | Where-Object { $held -ccontains "$_ $port" })
        if ($ours.Count -gt 0) { continue }
        $portNumber = [int]$port
        if (Test-KitPortInUse -Address $check.Address -Port $portNumber) {
            $conflicts += "$($check.Name)=$port (on $($check.Address))"
        }
    }
    if ($conflicts.Count -eq 0) { return }
    Write-KitWarn "These host ports are already in use: $($conflicts -join ' ')"
    Write-KitWarn "Pick free ports by setting the variable(s) above in $(Get-KitEnvFile), then run start again."
    Write-KitWarn 'Example: HTTPS_PORT=8443, HTTP_PORT=8080, PUBLIC_ORIGIN=https://localhost:8443'
    Write-KitWarn 'PUBLIC_ORIGIN must carry the same port as HTTPS_PORT (omit the port only for 443).'
    Stop-KitWithError 'port conflict; nothing was started.'
}

function Initialize-KitCertificates {
    $crt = Join-Path $script:KitDir 'ssl/server.crt'
    $key = Join-Path $script:KitDir 'ssl/server.key'
    if (-not (Test-Path -LiteralPath $crt) -or -not (Test-Path -LiteralPath $key)) {
        Write-KitLog 'TLS certificate missing; generating a local self-signed certificate.'
        & (Join-Path $script:KitDir 'ssl/generate-certificate.ps1')
        if ($LASTEXITCODE -ne 0) {
            Stop-KitWithError 'certificate generation failed; see ssl/generate-certificate.ps1 -Help'
        }
    }
}

function Initialize-KitDirectories {
    $logDir = Get-KitEnvValue -Name 'LOG_DIR' -Default './logs'
    if (-not [System.IO.Path]::IsPathRooted($logDir)) {
        $logDir = Join-Path $script:KitDir $logDir
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $script:KitDir '.runtime') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $logDir 'nginx') | Out-Null
}

# ------------------------------------------------------------------------------------------------
# Failure diagnosis, used by start.ps1 (FR-LIFE-9)
# ------------------------------------------------------------------------------------------------

# `docker compose ps --format json` has printed either one JSON object per line, or a single JSON
# array, depending on the Compose version. ConvertFrom-Json handles a single well-formed document;
# for line-delimited objects (which aren't one valid document), each line is converted on its own.
# The `ForEach-Object { $_ }` defensively unrolls the array shape, so a JSON array always yields one
# object per element whatever the host's ConvertFrom-Json does with it.
function Get-KitComposeContainers {
    $raw = Get-KitComposeOutput ps -a --format json
    $text = ($raw -join "`n").Trim()
    if ([string]::IsNullOrWhiteSpace($text)) { return @() }
    try {
        return @($text | ConvertFrom-Json -ErrorAction Stop | ForEach-Object { $_ })
    }
    catch {
        $items = foreach ($line in $raw) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $line | ConvertFrom-Json
            }
        }
        return @($items)
    }
}

# Get-KitJsonProperty -Object O -Name X -- O.X as a string, or '' if O has no X (Set-StrictMode
# makes reading a missing property an error).
function Get-KitJsonProperty {
    param($Object, [string] $Name)
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) {
        return "$($Object.$Name)"
    }
    return ''
}

# The failure messages `docker compose up --wait` itself prints, in Compose's wording:
#   container <name> has no healthcheck configured
#   container <name> exited (<code>)
#   container <name> is unhealthy
#   service "<service>" didn't complete successfully: exit <code>
# often behind a prefix such as `dependency failed to start: `. Matched case-insensitively (-match's
# default), and loosely enough to survive small wording changes between Compose versions.
$script:KitWaitErrorPattern = 'container [^ ]+ (has no healthcheck configured|exited \(-?[0-9]+\)' +
'|is unhealthy)|service "?[^" ]+"? didn.?t complete successfully'

# Image pull/download failures in `up` output. Compose's raw text for these is a wall of signed CDN
# URLs, so Show-KitUpFailure replaces it with one plain message. The timeout wordings only count
# when the same line also mentions a registry/URL/pull, so a service's own timeout isn't mistaken
# for one. Matched case-insensitively (-match's default).
$script:KitPullErrorPattern = 'failed to copy|pull access denied|error pulling' +
'|failed to resolve reference' +
'|(TLS handshake timeout|i/o timeout).*(pull|registry|https?://|resolve)' +
'|(pull|registry|https?://|resolve).*(TLS handshake timeout|i/o timeout)'

# ConvertTo-KitPlainLines -Lines L -- L without carriage returns or ANSI color/cursor sequences.
function ConvertTo-KitPlainLines {
    param([string[]] $Lines = @())
    foreach ($line in $Lines) {
        ("$line" -replace "`r", '') -replace '\x1b\[[0-9;?]*[A-Za-z]', ''
    }
}

# Get-KitComposeWaitErrors -Lines L -- the distinct --wait error lines in captured `up` output,
# trimmed, in the order Compose printed them.
function Get-KitComposeWaitErrors {
    param([string[]] $Lines = @())
    $seen = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($line in (ConvertTo-KitPlainLines -Lines $Lines)) {
        if ($line -match $script:KitWaitErrorPattern) {
            $trimmed = $line.Trim()
            if ($seen.Add($trimmed)) { $trimmed }
        }
    }
}

# Get-KitLastOutputLines -Lines L -Count N -- the last N non-blank lines of L, trimmed.
function Get-KitLastOutputLines {
    param([string[]] $Lines = @(), [int] $Count)
    $nonBlank = @(ConvertTo-KitPlainLines -Lines $Lines |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.Trim() })
    if ($nonBlank.Count -eq 0) { return }
    $nonBlank | Select-Object -Last $Count
}

# Get-KitCompletionDependencies -- the services some other service depends on with
# `condition: service_completed_successfully`, from `docker compose config --format json` (which is
# held in memory only: it contains the interpolated .env secrets). Returns $null if the
# configuration couldn't be read, so the caller can tell "none" (an empty array) from "unknown".
function Get-KitCompletionDependencies {
    $raw = Get-KitComposeOutput config --format json
    if ($LASTEXITCODE -ne 0) { return $null }
    $text = ($raw -join "`n").Trim()
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    try {
        $config = $text | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return $null
    }
    $services = if ($config.PSObject.Properties['services']) { $config.services } else { $null }
    $deps = @()
    if ($null -ne $services) {
        foreach ($service in $services.PSObject.Properties) {
            if (-not $service.Value.PSObject.Properties['depends_on']) { continue }
            foreach ($dep in $service.Value.depends_on.PSObject.Properties) {
                $condition = Get-KitJsonProperty $dep.Value 'condition'
                if ($condition -eq 'service_completed_successfully') { $deps += $dep.Name }
            }
        }
    }
    # The leading comma keeps an empty result an (empty) array instead of collapsing to $null.
    return , @($deps | Sort-Object -Unique)
}

# Get-KitContainerProblem -- the reason a container looks like a startup failure, or '' if it looks
# fine. -Named: Compose's own --wait error named it. -CompletionDependencies:
# Get-KitCompletionDependencies' result ($null if unknown).
function Get-KitContainerProblem {
    param($Container, [bool] $Named, $CompletionDependencies)
    $service = Get-KitJsonProperty $Container 'Service'
    $state = Get-KitJsonProperty $Container 'State'
    $health = Get-KitJsonProperty $Container 'Health'
    $exitCode = Get-KitJsonProperty $Container 'ExitCode'
    $depsKnown = $null -ne $CompletionDependencies
    if ($health -eq 'unhealthy') {
        return 'unhealthy'
    }
    if ($state -eq 'exited' -and $exitCode -ne '' -and $exitCode -ne '0') {
        return "exited with code $exitCode"
    }
    if ($state -eq 'created') {
        return 'never started (a dependency likely failed or was not satisfied)'
    }
    if ($service -like 'init-*' -and ($state -eq 'exited' -or $state -eq 'running') -and
        (($depsKnown -and $CompletionDependencies -notcontains $service) -or
        (-not $depsKnown -and $Named))) {
        # A one-shot init step that finished (or is still going) is only a problem if `--wait` was
        # waiting for it to be *healthy* -- which is what Compose does for any service that nothing
        # else waits on with service_completed_successfully.
        $what = if ($state -eq 'exited') { 'exited with code 0' } else { 'still running' }
        return ("$what; Compose --wait may have checked this one-shot service as a long-running " +
            'one, because no other service depends on it with ' +
            'condition: service_completed_successfully')
    }
    if ($Named) {
        return "named in Compose's error above (state: $state)"
    }
    return ''
}

# Get-KitComposeFailures [-UpOutput L] -- one object (Service, Reason) per failing service, each
# service at most once: first the services Compose's own --wait errors in the captured `up` output L
# name (container names map back to services through `docker compose ps -a`, never by trimming the
# name), then any other container that is unhealthy, exited non-zero, never started, or is a
# one-shot init- service --wait likely treated as long-running. Returns an empty array if nothing
# can be identified.
function Get-KitComposeFailures {
    param([string[]] $UpOutput = @())
    $namedContainers = @()
    $namedServices = @()
    foreach ($line in (Get-KitComposeWaitErrors -Lines $UpOutput)) {
        if ($line -match 'container /?([^ ]+) (has no|exited|is unhealthy)') {
            $namedContainers += $Matches[1]
        }
        if ($line -match 'service "?([^" ]+)"? didn.?t') {
            $namedServices += $Matches[1]
        }
    }
    $containers = @(Get-KitComposeContainers)
    $deps = Get-KitCompletionDependencies

    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $failures = [System.Collections.Generic.List[object]]::new()
    # Two passes over the same containers, so the services Compose named are reported first.
    foreach ($pass in 'named', 'other') {
        foreach ($c in $containers) {
            $service = Get-KitJsonProperty $c 'Service'
            if ([string]::IsNullOrEmpty($service)) { continue }
            $named = ($namedContainers -contains (Get-KitJsonProperty $c 'Name')) -or
            ($namedServices -contains $service)
            if (($pass -eq 'named') -ne $named) { continue }
            if ($seen.Contains($service)) { continue }
            $reason = Get-KitContainerProblem -Container $c -Named $named `
                -CompletionDependencies $deps
            if ([string]::IsNullOrEmpty($reason)) { continue }
            $failures.Add([PSCustomObject]@{ Service = $service; Reason = $reason })
            [void]$seen.Add($service)
        }
    }

    # A service Compose named by service name that `ps -a` doesn't list at all.
    foreach ($service in $namedServices) {
        if ($seen.Add($service)) {
            $failures.Add([PSCustomObject]@{
                    Service = $service
                    Reason  = "named in Compose's error above (no container found)"
                })
        }
    }
    return @($failures)
}

function Show-KitFailureLogs {
    param([Parameter(Mandatory)][string] $Service)
    Write-KitLog ''
    Write-KitLog "----- last 20 lines of '$Service' -----"
    $logLines = Get-KitComposeOutput logs --no-color --tail=20 $Service
    foreach ($line in $logLines) { Write-KitLog "  $line" }
    Write-KitLog "Full logs: (cd `"$script:KitDir`"; docker compose logs $Service)"
}

# Show-KitUpFailure -UpOutput L -- what start.ps1 prints after `up --wait` fails, given that
# command's captured output L: Compose's own --wait error lines (or, if none is recognized, its last
# few output lines), then each failing service with its recent logs, then the inspect commands.
function Show-KitUpFailure {
    param([string[]] $UpOutput = @())
    Write-KitLog ''
    Write-KitLog 'Startup did not complete.'
    $plain = @(ConvertTo-KitPlainLines -Lines $UpOutput)
    if (@($plain | Where-Object { $_ -match $script:KitPullErrorPattern }).Count -gt 0) {
        Write-KitLog ("Docker couldn't download one or more images. Check your network/proxy (try " +
            '`docker pull hello-world`), then re-run start; it is safe to retry.')
        return
    }
    $errors = @(Get-KitComposeWaitErrors -Lines $UpOutput)
    if ($errors.Count -gt 0) {
        Write-KitLog 'Compose reported:'
        foreach ($line in $errors) { Write-KitLog "  $line" }
    }
    else {
        $last = @(Get-KitLastOutputLines -Lines $UpOutput -Count 5)
        if ($last.Count -gt 0) {
            Write-KitLog ('Compose did not report a recognized --wait error. ' +
                'Its last output lines were:')
            foreach ($line in $last) { Write-KitLog "  $line" }
        }
        else {
            Write-KitLog 'Compose printed no output.'
        }
    }
    Write-KitLog ''
    Write-KitLog 'Checking service status...'
    $failures = @(Get-KitComposeFailures -UpOutput $UpOutput)
    if ($failures.Count -gt 0) {
        foreach ($f in $failures) {
            Write-KitLog "FAILED: $($f.Service) ($($f.Reason))"
            Show-KitFailureLogs -Service $f.Service
        }
    }
    else {
        Write-KitLog ("Could not identify a failing service from Compose's output or its service " +
            'status.')
    }
    Write-KitLog ''
    Write-KitLog 'Inspect further with:'
    Write-KitLog "  cd `"$script:KitDir`"; docker compose ps -a"
    Write-KitLog "  cd `"$script:KitDir`"; docker compose logs"
}

# ------------------------------------------------------------------------------------------------
# Success output
# ------------------------------------------------------------------------------------------------

# Show-KitUrls -Model M -- the participant-facing URLs, from the launch model M
# (Get-KitComposeModel): as Compose resolves PublicOrigin, DmsPathBase and CsPathBase, they are what
# the stack serves and what the bootstrap credential file holds (raw .env text can be quoted,
# commented or overridden).
function Show-KitUrls {
    param([Parameter(Mandatory)] $Model)
    $origin = "$($Model.PublicOrigin)"
    $dmsBase = "$($Model.DmsPathBase)"
    $cmsBase = "$($Model.CsPathBase)"
    $Engine = "$($Model.Engine)"
    Write-KitLog "  API / Discovery:  $origin/$dmsBase"
    Write-KitLog "  Token endpoint:   $origin/$dmsBase/oauth/token"
    Write-KitLog "  CS config:       $origin/$cmsBase"
    Write-KitLog "  Swagger UI:       $origin/swagger"
    if ($Engine -ceq 'postgresql') { Write-KitLog "  PGAdmin:          $origin/pgadmin" }
}

# Get-KitActiveTemplate -Project P -Engine E -Fallback F -- the most recent
# kit.initialization.template row, read live from the database so a stale DATABASE_TEMPLATE can't
# misreport what's actually loaded; F (the model's template) if the query fails, returns no row yet,
# or returns anything but minimal/populated. The exit status is checked, not just the output: a
# failed `exec` can print its error on stdout. On SQL Server sqlcmd reads the password from the db
# container's own environment.
function Get-KitActiveTemplate {
    param(
        [Parameter(Mandatory)][string] $Project,
        [Parameter(Mandatory)][string] $Engine,
        [Parameter(Mandatory)][string] $Fallback
    )
    if ($Engine -ceq 'mssql') {
        $query = 'SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd -C -S 127.0.0.1 -U sa ' +
            '-d "$MSSQL_DB_NAME" -b -h -1 -W -Q "SET NOCOUNT ON; ' +
            "IF OBJECT_ID(N'kit.initialization', N'U') IS NOT NULL " +
            'SELECT TOP 1 template FROM kit.initialization ORDER BY completed_at DESC"'
    }
    else {
        $query = 'psql -U postgres -d "$POSTGRES_DB" -X -tAc "SELECT template FROM kit.initialization ' +
            'ORDER BY completed_at DESC LIMIT 1"'
    }
    $result = Get-KitComposeOutput -p $Project exec -T db sh -c $query
    $value = ''
    if ($LASTEXITCODE -eq 0) { $value = (($result -join '') -replace '[\r\n\s]', '') }
    if ($value -cnotin @('minimal', 'populated')) { $value = $Fallback }
    return $value
}

# Test-KitStackRunning [-Service X] -- true if X (default "dms") is currently running. Used to fail
# fast with "run start first" (bootstrap.ps1), because `docker compose run --no-deps` starts nothing
# else.
# An optional -Project pins the Compose project (start.ps1 passes the one it checked).
function Test-KitStackRunning {
    param([string] $Service = 'dms', [string] $Project = '')
    $projectArgs = @()
    if ($Project) { $projectArgs = @('-p', $Project) }
    $running = @(Get-KitComposeOutput @projectArgs ps --status running --services)
    return $running -contains $Service
}
