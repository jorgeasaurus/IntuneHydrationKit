#Requires -Version 7.0

<#
.SYNOPSIS
    Writes the module settings file for one slice and phase of the smoke run and returns its path.
.DESCRIPTION
    Starts from smoke/settings.<slice>.template.json, fills in the tenant ID and sets per phase:

    phase         create  delete  dryRun
    create        true    false   false (true in dry-run mode)
    delete-plan   false   true    true
    delete        false   true    false (true in dry-run mode)

    reporting.outputPath is <OutDir>/module/<slice>/<phase>, so no phase overwrites another phase's report.
    With -Category only those import keys of the slice stay on; keys of the other slices are left to them.
    It throws for a key that is an import of no slice, and when no key is an import of this slice.
    The file is written to <OutDir>/settings/settings.<slice>.<phase>.json. No Graph and no tenant access.
.PARAMETER Slice
    core, apps or cis.
.PARAMETER Phase
    create, delete-plan or delete.
.PARAMETER Mode
    offline, dry-run or live. dry-run makes every phase a dry run.
.PARAMETER OutDir
    Output folder of the run.
.PARAMETER TenantId
    Tenant ID for tenant.tenantId.
.PARAMETER Category
    Optional import keys, for a small run.
.EXAMPLE
    ./scripts/smoke/New-SmokeSettings.ps1 -Slice core -Phase create -Mode live -OutDir ./smoke-out -TenantId $env:EXPECTED_TENANT_ID
#>
[CmdletBinding()]
[OutputType([string])]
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
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
    [string]$TenantId,

    [Parameter()]
    [string[]]$Category
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$templatePath = Join-Path -Path $PSScriptRoot -ChildPath "../../smoke/settings.$Slice.template.json"
$settings = Read-SmokeJson -Path $templatePath
$outRoot = [System.IO.Path]::GetFullPath($OutDir)

$settings['tenant']['tenantId'] = $TenantId
$settings['options']['create'] = $Phase -eq 'create'
$settings['options']['delete'] = $Phase -ne 'create'
$settings['options']['dryRun'] = $Mode -eq 'dry-run' -or $Phase -eq 'delete-plan'
$settings['reporting']['outputPath'] = Join-Path -Path $outRoot -ChildPath "module/$Slice/$Phase"

$wanted = @($Category | Where-Object { $_ } | ForEach-Object { $_.Trim() })
if ($wanted.Count -gt 0) {
    $importsBySlice = Get-SmokeSliceImport
    $unknown = @($wanted | Where-Object { $_ -cnotin @($importsBySlice.Values | ForEach-Object { $_ }) })
    if ($unknown.Count -gt 0) {
        throw "No slice has the import $($unknown -join ', ')."
    }
    $inSlice = $importsBySlice[$Slice]
    if (-not @($wanted | Where-Object { $_ -cin $inSlice })) {
        throw "None of the categories $($wanted -join ', ') is an import of the $Slice slice ($($inSlice -join ', '))."
    }
    foreach ($key in $inSlice) {
        $settings['imports'][$key] = $key -cin $wanted
    }
}

$path = Join-Path -Path $outRoot -ChildPath "settings/settings.$Slice.$Phase.json"
Write-SmokeJson -InputObject $settings -Path $path
return $path
