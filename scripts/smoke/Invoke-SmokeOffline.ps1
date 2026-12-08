#Requires -Version 7.0

<#
.SYNOPSIS
    The module's offline smoke run: the whole pipeline of a tenant job against an in-memory fake Graph.
.DESCRIPTION
    Needs no credential and makes no network call. The module sends every Graph request through
    Invoke-MgGraphRequest, so the run happens under Pester (SmokeOffline.Pester.ps1): Pester mocks
    Invoke-MgGraphRequest in the module and Invoke-RestMethod in the harness (SmokeTenant.psm1) and routes
    both to one fake tenant (SmokeFakeTenant.ps1). Connect-MgGraph is mocked, the Azure Storage upload of
    app content is answered, and any other web request throws. The module's working files go to a
    temporary folder.

    The fake tenant holds Microsoft 365 E3 (Intune, Entra ID P1, Windows Enterprise E3, no P2), the
    'Intune Provisioning Client' service principal, and a hostile set of objects: kit objects '[IHD] X',
    bare-named objects with and without the marker, a disabled bare-named Conditional Access policy, an
    unprefixed WinGet remediation, look-alikes of the smoke names ('[SMOKE-PS] X', '[Smoke-Web] X', a
    leading space) and one leftover of each tag from an earlier run. A Conditional Access policy that
    targets agents gets Graph's 400 / 1267 answer.

    The steps are those of a tenant job, each with the real script:
    guard (Assert-SmokeTenant.ps1, unsigned offline token) -> inventory before -> sweep of both tags ->
    for each slice: create (each recorded objectType holds its id), delete-plan + Assert-SmokeDeletePlan.ps1,
    delete, sweep of '[smoke-ps]' with -ExpectEmpty -> inventory after -> Compare-SmokeInventory.ps1 -> no
    write named a pre-existing object -> the fake answered every request.

    Writes, under -OutDir, what a tenant job writes: results/smoke-results.module.<slice>.<phase>.json,
    module/<slice>/<phase>/Hydration-Summary.*, created-ids.module.<slice>.json, sweep.offline-*.json and
    inventory-diff.offline.json. The inventory files themselves stay in a temporary folder.

    Exit 0 when every step passed. Item outcomes are not steps: Get-SmokeClassification.ps1 judges them.
.PARAMETER OutDir
    Output folder.
.PARAMETER Slice
    Slices to run. All three by default.
.PARAMETER Category
    Optional import keys, for a small run.
.PARAMETER ToolSha
    Commit of the module under test.
.EXAMPLE
    ./scripts/smoke/Invoke-SmokeOffline.ps1 -OutDir ./smoke-out -Slice core
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$OutDir,

    [Parameter()]
    [ValidateSet('core', 'apps', 'cis')]
    [string[]]$Slice = @('core', 'apps', 'cis'),

    [Parameter()]
    [string[]]$Category,

    [Parameter()]
    [string]$ToolSha
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module Pester -MinimumVersion 5.4.0

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path -Path $PSScriptRoot -ChildPath '../..'))
$outRoot = [System.IO.Path]::GetFullPath($OutDir)
$workDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "smoke-offline-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -Path $workDir -ItemType Directory -Force

$configuration = New-PesterConfiguration
$configuration.Run.Container = New-PesterContainer -Path (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeOffline.Pester.ps1') -Data @{
    RepoRoot = $repoRoot; OutDir = $outRoot; Slice = $Slice; Category = $Category; ToolSha = $ToolSha; WorkDir = $workDir
}
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
try {
    $result = Invoke-Pester -Configuration $configuration
} finally {
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
}
if ($result.Result -ne 'Passed') {
    exit 1
}
exit 0
