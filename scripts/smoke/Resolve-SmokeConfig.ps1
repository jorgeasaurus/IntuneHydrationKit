#Requires -Version 7.0

<#
.SYNOPSIS
    Resolves and checks the run configuration of the tenant-smoke workflow and writes it as job outputs.
.DESCRIPTION
    inputs.* is empty on a scheduled run, so every job reads this configuration instead of the inputs.

    schedule           mode live, tools both, slices core,apps,cis, no categories, webapp_ref dev,
                       keep_objects false
    workflow_dispatch  the inputs, checked: mode offline|inventory|dry-run|live; tools both|module|webapp;
                       slices a comma list of core, apps, cis; categories a comma list of module import
                       keys, each in a selected slice; webapp_ref dev|main; keep_objects true|false

    The web app runner has no category filter, so categories need tools: module. keep_objects matters only
    in live mode and is false otherwise.

    Outputs: mode, tools, slices, categories, webapp_ref, keep_objects, tenant (a tenant mode), full_run
    (the scheduled configuration, the only one that updates the weekly tracking issue), and one flag per
    tool job, for example module_core, which is true when that job runs in a dry-run or live mode.
    Every value is written as 'name=value' to -OutputPath and returned as an ordered dictionary.
.EXAMPLE
    ./scripts/smoke/Resolve-SmokeConfig.ps1 -EventName $env:GITHUB_EVENT_NAME -Mode $env:INPUT_MODE ... -OutputPath $env:GITHUB_OUTPUT
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
[OutputType([System.Collections.Specialized.OrderedDictionary])]
param(
    [Parameter(Mandatory)]
    [string]$EventName,

    [Parameter()]
    [AllowEmptyString()]
    [string]$Mode,

    [Parameter()]
    [AllowEmptyString()]
    [string]$Tools,

    [Parameter()]
    [AllowEmptyString()]
    [string]$Slices,

    [Parameter()]
    [AllowEmptyString()]
    [string]$Categories,

    [Parameter()]
    [AllowEmptyString()]
    [string]$WebAppRef,

    [Parameter()]
    [AllowEmptyString()]
    [string]$KeepObjects,

    [Parameter()]
    [string]$OutputPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$allSlices = 'core', 'apps', 'cis'

function Split-SmokeList {
    param([string]$Value)
    return @("$Value" -split '[,\s]+' | Where-Object { $_ })
}

function Assert-SmokeChoice {
    param([string]$Name, [string]$Value, [string[]]$Allowed)
    if ($Value -cnotin $Allowed) {
        throw "Input $Name '$Value' is not one of $($Allowed -join ', ')."
    }
}

if ($EventName -eq 'schedule') {
    $Mode = 'live'; $Tools = 'both'; $Slices = $allSlices -join ','; $Categories = ''; $WebAppRef = 'dev'; $KeepObjects = 'false'
} elseif ($EventName -ne 'workflow_dispatch') {
    throw "The tenant smoke workflow runs on schedule and workflow_dispatch only, not on '$EventName'."
}

Assert-SmokeChoice -Name 'mode' -Value $Mode -Allowed 'offline', 'inventory', 'dry-run', 'live'
Assert-SmokeChoice -Name 'tools' -Value $Tools -Allowed 'both', 'module', 'webapp'
Assert-SmokeChoice -Name 'webapp_ref' -Value $WebAppRef -Allowed 'dev', 'main'
Assert-SmokeChoice -Name 'keep_objects' -Value $KeepObjects -Allowed 'true', 'false'

$requestedSlices = Split-SmokeList -Value $Slices
foreach ($slice in $requestedSlices) {
    Assert-SmokeChoice -Name 'slices' -Value $slice -Allowed $allSlices
}
$selectedSlices = @($allSlices | Where-Object { $_ -in $requestedSlices })
if ($selectedSlices.Count -eq 0) {
    throw 'Input slices names no slice. Use a comma list of core, apps, cis.'
}

$selectedCategories = @(Split-SmokeList -Value $Categories | Select-Object -Unique)
if ($selectedCategories.Count -gt 0) {
    if ($Tools -ne 'module') {
        throw 'Input categories needs tools: module. The web app runner has no category filter and would run the whole slice.'
    }
    $importsBySlice = Get-SmokeSliceImport
    $known = @($importsBySlice.Values | ForEach-Object { $_ })
    foreach ($category in $selectedCategories) {
        Assert-SmokeChoice -Name 'categories' -Value $category -Allowed $known
    }
    foreach ($slice in $selectedSlices) {
        if (-not @($selectedCategories | Where-Object { $_ -cin $importsBySlice[$slice] })) {
            throw "Input categories holds no import of the $slice slice ($($importsBySlice[$slice] -join ', '))."
        }
    }
}

$tenantMode = $Mode -in 'dry-run', 'live'
$config = [ordered]@{
    mode         = $Mode
    tools        = $Tools
    slices       = $selectedSlices -join ','
    categories   = $selectedCategories -join ','
    webapp_ref   = $WebAppRef
    keep_objects = if ($Mode -eq 'live') { $KeepObjects } else { 'false' }
    tenant       = if ($Mode -ne 'offline') { 'true' } else { 'false' }
    full_run     = if ($Mode -eq 'live' -and $Tools -eq 'both' -and $selectedSlices.Count -eq 3 -and $selectedCategories.Count -eq 0) { 'true' } else { 'false' }
}
foreach ($slice in $allSlices) {
    foreach ($tool in 'module', 'webapp') {
        $runs = $tenantMode -and $slice -in $selectedSlices -and $Tools -in $tool, 'both'
        $config["${tool}_$slice"] = if ($runs) { 'true' } else { 'false' }
    }
}

if ($OutputPath) {
    $config.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" } | Add-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
}
foreach ($entry in $config.GetEnumerator()) {
    Write-Host "$($entry.Key): $($entry.Value)"
}
return $config
