#Requires -Version 7.0

<#
.SYNOPSIS
    Classifies every smoke-results file of a run and compares the two tools per slice and phase.
.DESCRIPTION
    No Graph and no tenant access. Finds the files named smoke-results.<tool>.<slice>.<phase>.json under
    -ResultsDir and writes to -OutDir:

    classification.json         Get-SmokeClassification.ps1 over all of them
    parity.<slice>.<phase>.json Compare-SmokeResult.ps1 for each slice and phase that either tool ran,
                                when -Tools is both. A missing file gives evaluated = false.

    For the pin drift check it reads the module's Templates/catalog.manifest.json and, when the web app's
    catalogSha is a commit in -RepoPath, that commit's manifest (git show). Without the commit both
    manifests are left out and only the SHAs are compared.

    Writes nothing when there is no results file (the inventory mode).
.PARAMETER ResultsDir
    Folder to search, recursively.
.PARAMETER OutDir
    Output folder.
.PARAMETER Tools
    both, module or webapp. Parity needs both.
.PARAMETER ExpectedOutcomesPath
    smoke/expected-outcomes.json by default.
.PARAMETER RepoPath
    Module checkout with history, for the web app's pinned catalog manifest. The repository root by default.
.EXAMPLE
    ./scripts/smoke/Invoke-SmokeCompare.ps1 -ResultsDir ./artifacts -OutDir ./smoke-out -Tools both
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResultsDir,

    [Parameter(Mandatory)]
    [string]$OutDir,

    [Parameter(Mandatory)]
    [ValidateSet('both', 'module', 'webapp')]
    [string]$Tools,

    [Parameter()]
    [string]$ExpectedOutcomesPath = (Join-Path -Path $PSScriptRoot -ChildPath '../../smoke/expected-outcomes.json'),

    [Parameter()]
    [string]$RepoPath = (Join-Path -Path $PSScriptRoot -ChildPath '../..')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$pattern = '^smoke-results\.(?<tool>module|webapp)\.(?<slice>core|apps|cis)\.(?<phase>create|delete-plan|delete)\.json$'
$files = @(Get-ChildItem -LiteralPath $ResultsDir -Recurse -File -Filter 'smoke-results.*.json' | Where-Object { $_.Name -match $pattern } | Sort-Object Name)
if ($files.Count -eq 0) {
    Write-Host 'No smoke results to classify.'
    return
}
$null = New-Item -Path $OutDir -ItemType Directory -Force

& (Join-Path -Path $PSScriptRoot -ChildPath 'Get-SmokeClassification.ps1') -ResultsPath $files.FullName -ExpectedOutcomesPath $ExpectedOutcomesPath -OutFile (Join-Path -Path $OutDir -ChildPath 'classification.json')

if ($Tools -ne 'both') {
    return
}

$byKey = [ordered]@{}
foreach ($file in $files) {
    $null = $file.Name -match $pattern
    $key = "$($Matches.slice).$($Matches.phase)"
    if (-not $byKey.Contains($key)) {
        $byKey[$key] = @{}
    }
    $byKey[$key][$Matches.tool] = $file.FullName
}

$manifests = @{}
$moduleManifest = Join-Path -Path $RepoPath -ChildPath 'Templates/catalog.manifest.json'
foreach ($key in $byKey.Keys) {
    $paths = $byKey[$key]
    $params = @{
        ModuleResultsPath    = if ($paths['module']) { $paths['module'] } else { Join-Path -Path $ResultsDir -ChildPath "missing-module-$key.json" }
        WebAppResultsPath    = if ($paths['webapp']) { $paths['webapp'] } else { Join-Path -Path $ResultsDir -ChildPath "missing-webapp-$key.json" }
        ExpectedOutcomesPath = $ExpectedOutcomesPath
        OutFile              = Join-Path -Path $OutDir -ChildPath "parity.$key.json"
    }
    $webAppSha = if ($paths['webapp']) { "$((Read-SmokeJson -Path $paths['webapp'])['catalogSha'])" } else { '' }
    if ($webAppSha -match '^[0-9a-f]{40}$') {
        if (-not $manifests.ContainsKey($webAppSha)) {
            $pinned = Join-Path -Path $OutDir -ChildPath "catalog.manifest.$webAppSha.json"
            $content = git -C $RepoPath show "$($webAppSha):Templates/catalog.manifest.json" 2>$null
            $manifests[$webAppSha] = if ($LASTEXITCODE -eq 0 -and $content) {
                Set-Content -LiteralPath $pinned -Value $content -Encoding utf8NoBOM
                $pinned
            }
            $global:LASTEXITCODE = 0
        }
        if ($manifests[$webAppSha]) {
            $params['ModuleCatalogManifestPath'] = $moduleManifest
            $params['WebAppCatalogManifestPath'] = $manifests[$webAppSha]
        }
    }
    & (Join-Path -Path $PSScriptRoot -ChildPath 'Compare-SmokeResult.ps1') @params
}
