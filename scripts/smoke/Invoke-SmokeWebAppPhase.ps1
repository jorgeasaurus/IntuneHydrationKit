#Requires -Version 7.0

<#
.SYNOPSIS
    Runs one phase of one slice with the web app's smoke runner and collects its results.
.DESCRIPTION
    Runs, in -WebAppPath:
        npm run smoke -- --mode <mode> --slice <slice> --phase <phase> --out <OutDir>/webapp/<slice>/<phase>
                         --prefix "[smokeweb] " [--state <StatePath>]
    For dry-run and live it passes the token in SMOKE_GRAPH_TOKEN, and EXPECTED_TENANT_ID and
    SMOKE_CLIENT_ID, to the npm process only, and removes them afterwards. SMOKE_TOOL_SHA is the web app
    commit (GITHUB_SHA is the module commit).

    Then it copies the runner's smoke-results.json to <OutDir>/results/smoke-results.webapp.<slice>.<phase>.json,
    or writes an aborted file when the runner wrote none, and in the create phase copies created-ids.json to
    <OutDir>/created-ids.webapp.<slice>.json.

    Keep --state outside <OutDir>: the fake tenant file holds template content, some of it base64 that
    starts with 'eyJ', and must not be uploaded.

    The exit code is the runner's: 0 ran to the end, 1 harness error, 2 tenant guard failed, 3 the delete
    plan holds an object that is not smoke-named.
.PARAMETER WebAppPath
    Checkout of jorgeasaurus/IntuneHydrationKit-WebApp with its dependencies installed.
.PARAMETER AccessToken
    Graph token (SecureString). Required for dry-run and live.
.PARAMETER StatePath
    Offline only: the fake tenant file.
.PARAMETER ToolSha
    Commit of the web app under test.
.EXAMPLE
    ./scripts/smoke/Invoke-SmokeWebAppPhase.ps1 -Slice core -Phase create -Mode offline -OutDir ./smoke-out -WebAppPath ./webapp -StatePath "$env:RUNNER_TEMP/webapp-fake-tenant.json"
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('core', 'apps', 'cis')]
    [string]$Slice,

    [Parameter(Mandatory)]
    [ValidateSet('create', 'delete-plan', 'delete')]
    [string]$Phase,

    [Parameter(Mandatory)]
    [ValidateSet('offline', 'dry-run', 'live')]
    [string]$Mode,

    [Parameter(Mandatory)]
    [string]$OutDir,

    [Parameter(Mandatory)]
    [string]$WebAppPath,

    [Parameter()]
    [securestring]$AccessToken,

    [Parameter()]
    [string]$ExpectedTenantId,

    [Parameter()]
    [string]$ClientId,

    [Parameter()]
    [string]$StatePath,

    [Parameter()]
    [string]$ToolSha
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$prefix = '[smokeweb] '
$outRoot = [System.IO.Path]::GetFullPath($OutDir)
$phaseDir = Join-Path -Path $outRoot -ChildPath "webapp/$Slice/$Phase"
$resultsPath = Join-Path -Path $outRoot -ChildPath "results/smoke-results.webapp.$Slice.$Phase.json"
if ($Mode -ne 'offline' -and (-not $AccessToken -or -not $ExpectedTenantId -or -not $ClientId)) {
    throw "Mode $Mode needs -AccessToken, -ExpectedTenantId and -ClientId."
}

$arguments = @('run', 'smoke', '--', '--mode', $Mode, '--slice', $Slice, '--phase', $Phase, '--out', $phaseDir, '--prefix', $prefix)
if ($StatePath) {
    $arguments += '--state', [System.IO.Path]::GetFullPath($StatePath)
}

$environment = [ordered]@{ SMOKE_TOOL_SHA = $ToolSha }
if ($Mode -ne 'offline') {
    $environment['SMOKE_GRAPH_TOKEN'] = [System.Net.NetworkCredential]::new('', $AccessToken).Password
    $environment['EXPECTED_TENANT_ID'] = $ExpectedTenantId
    $environment['SMOKE_CLIENT_ID'] = $ClientId
}

Push-Location -LiteralPath $WebAppPath
try {
    foreach ($name in $environment.Keys) {
        if ($environment[$name]) {
            Set-Item -Path "env:$name" -Value $environment[$name]
        }
    }
    $global:LASTEXITCODE = 0
    & npm @arguments
    $exitCode = $LASTEXITCODE
} finally {
    foreach ($name in $environment.Keys) {
        Remove-Item -Path "env:$name" -ErrorAction SilentlyContinue
    }
    Pop-Location
}

$runnerResults = Join-Path -Path $phaseDir -ChildPath 'smoke-results.json'
if (Test-Path -LiteralPath $runnerResults -PathType Leaf) {
    $null = New-Item -Path (Split-Path -Path $resultsPath -Parent) -ItemType Directory -Force
    Copy-Item -LiteralPath $runnerResults -Destination $resultsPath -Force
} else {
    Write-SmokeJson -Path $resultsPath -InputObject ([ordered]@{
            schema       = 'smoke-results.v1'
            tool         = 'webapp'
            toolVersion  = $null
            toolSha      = if ($ToolSha) { $ToolSha } else { $null }
            catalogSha   = $null
            slice        = $Slice
            phase        = $Phase
            mode         = $Mode
            prefix       = $prefix
            aborted      = $true
            abortMessage = "npm run smoke exited $exitCode and wrote no smoke-results.json."
            items        = @()
        })
}

$runnerIds = Join-Path -Path $phaseDir -ChildPath 'created-ids.json'
if ($Phase -eq 'create' -and (Test-Path -LiteralPath $runnerIds -PathType Leaf)) {
    Copy-Item -LiteralPath $runnerIds -Destination (Join-Path -Path $outRoot -ChildPath "created-ids.webapp.$Slice.json") -Force
}

if ($exitCode -ne 0) {
    Write-Host "::error title=Web app $Slice $Phase::npm run smoke exited $exitCode."
}
exit $exitCode
