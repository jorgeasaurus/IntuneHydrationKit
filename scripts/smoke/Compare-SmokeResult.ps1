#Requires -Version 7.0

<#
.SYNOPSIS
    Compares the module's and the web app's smoke-results.v1 files for one slice and phase and writes parity.json.
.DESCRIPTION
    No Graph and no tenant access.

    When a results file is missing or its run aborted, parity is not evaluated: the output has
    evaluated = false and a reason, and that is never a pass.

    Categories listed in notComparable are never joined. The output gives their outcome counts
    per tool, and they never count as a match or a finding.

    Every other item is joined on category + templatePath + name. When an item of the same
    category and name has no templatePath in either tool, the items are joined on category + name.
    Each key becomes one record with one case:

    match              both tools succeeded
    known-difference   the expected-outcomes entry names both tools and matches both items
    same-failure       neither succeeded, with the same subCode, graphCode or (without codes) outcome
    different-failure  neither succeeded, in different ways; the classification reports each side
    catalog-differs    one tool succeeded, or the item is in one tool only, and the template's hash
                       differs between the two catalog manifests
    parity-regression  one tool succeeded and the other did not (finding)
    only-in-module     in the module only (finding unless onlyIn names it, or, in a delete-plan or
                       delete phase, the item is a 'Not found in tenant' / 'Already deleted' skip or
                       an expected outcome: then neither tool deleted anything)
    only-in-webapp     in the web app only (same rule)
    ambiguous          the key is not unique within one tool, so the items were not compared

    The script throws when an input cannot be read, a file holds the other tool's results, or
    the two files are not the same slice and phase. Findings never make it fail: the caller reads
    'evaluated' and 'findings' from the output.
.PARAMETER ModuleResultsPath
    The module's smoke-results.v1 file.
.PARAMETER WebAppResultsPath
    The web app's smoke-results.v1 file for the same slice and phase.
.PARAMETER ExpectedOutcomesPath
    Path to smoke/expected-outcomes.json.
.PARAMETER ModuleCatalogManifestPath
    Templates/catalog.manifest.json of the module commit under test. Give it with -WebAppCatalogManifestPath.
.PARAMETER WebAppCatalogManifestPath
    Templates/catalog.manifest.json of the module commit the web app pins.
.PARAMETER OutFile
    Path of parity.json.
.EXAMPLE
    ./scripts/smoke/Compare-SmokeResult.ps1 -ModuleResultsPath out/module.core.create.json -WebAppResultsPath out/webapp.core.create.json -ExpectedOutcomesPath smoke/expected-outcomes.json -OutFile out/parity.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ModuleResultsPath,

    [Parameter(Mandatory)]
    [string]$WebAppResultsPath,

    [Parameter(Mandatory)]
    [string]$ExpectedOutcomesPath,

    [Parameter()]
    [string]$ModuleCatalogManifestPath,

    [Parameter()]
    [string]$WebAppCatalogManifestPath,

    [Parameter(Mandatory)]
    [string]$OutFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$tools = 'module', 'webapp'
$cases = [ordered]@{
    'match'             = $false
    'known-difference'  = $false
    'same-failure'      = $false
    'different-failure' = $false
    'catalog-differs'   = $false
    'parity-regression' = $true
    'only-in-module'    = $true
    'only-in-webapp'    = $true
    'ambiguous'         = $false
}

function Get-SmokeCatalogHash {
    # 'Folder/file.json' -> hash, ignoring case, from a Templates/catalog.manifest.json file.
    param([string]$Path)

    $hashes = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $manifest = Read-SmokeJson -Path $Path
    foreach ($folder in $manifest['categories'].Keys) {
        $files = $manifest['categories'][$folder]['files']
        foreach ($file in $files.Keys) {
            $hashes["$folder/$file"] = $files[$file]
        }
    }
    return , $hashes
}

function Get-SmokeOutcomeCount {
    param([object[]]$Item)

    $outcomes = [ordered]@{}
    foreach ($group in @($Item | Group-Object -Property { $_['outcome'] } | Sort-Object -Property Name)) {
        $outcomes[$group.Name] = $group.Count
    }
    return [ordered]@{ total = $Item.Count; outcomes = $outcomes }
}

function Test-SmokeSameFailure {
    param([System.Collections.IDictionary]$ModuleItem, [System.Collections.IDictionary]$WebAppItem)

    foreach ($field in 'subCode', 'graphCode') {
        if ($ModuleItem[$field] -or $WebAppItem[$field]) {
            return $ModuleItem[$field] -eq $WebAppItem[$field]
        }
    }
    return $ModuleItem['outcome'] -eq $WebAppItem['outcome']
}

$expected = Read-SmokeJson -Path $ExpectedOutcomesPath
if ([bool]$ModuleCatalogManifestPath -ne [bool]$WebAppCatalogManifestPath) {
    throw 'Give both -ModuleCatalogManifestPath and -WebAppCatalogManifestPath, or neither.'
}
$catalogs = if ($ModuleCatalogManifestPath) {
    @{ module = Get-SmokeCatalogHash -Path $ModuleCatalogManifestPath; webapp = Get-SmokeCatalogHash -Path $WebAppCatalogManifestPath }
}

$resultsPaths = @{ module = $ModuleResultsPath; webapp = $WebAppResultsPath }
$results = [ordered]@{}
$problems = [System.Collections.Generic.List[string]]::new()
foreach ($tool in $tools) {
    $path = $resultsPaths[$tool]
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $problems.Add("The $tool results file is missing: $path.")
        continue
    }
    $results[$tool] = Read-SmokeResult -Path $path
    if ($results[$tool]['tool'] -ne $tool) {
        throw "'$path' holds $($results[$tool]['tool']) results, not $tool results."
    }
    if ($results[$tool]['aborted']) {
        $problems.Add("The $tool run aborted. $($results[$tool]['abortMessage'])".Trim())
    }
}
if ($results.Count -eq 2 -and ($results.module['slice'] -ne $results.webapp['slice'] -or $results.module['phase'] -ne $results.webapp['phase'] -or $results.module['mode'] -ne $results.webapp['mode'])) {
    throw "The files are not the same slice, phase and mode: module $($results.module['slice'])/$($results.module['phase'])/$($results.module['mode']), web app $($results.webapp['slice'])/$($results.webapp['phase'])/$($results.webapp['mode'])."
}

$first = $results.Values | Select-Object -First 1
$moduleSha = if ($results.Contains('module')) { $results.module['catalogSha'] }
$webAppSha = if ($results.Contains('webapp')) { $results.webapp['catalogSha'] }
$records = [System.Collections.Generic.List[object]]::new()
$notComparable = [System.Collections.Generic.List[object]]::new()

if ($problems.Count -eq 0) {
    $entries = @($expected['entries'] | Where-Object { $_['phase'] -eq $first['phase'] })
    $notComparableCategories = @($expected['notComparable'] | ForEach-Object { $_['category'] })

    foreach ($category in $expected['notComparable']) {
        $notComparable.Add([ordered]@{
                category = $category['category']
                reason   = $category['reason']
                module   = Get-SmokeOutcomeCount -Item @($results.module['items'] | Where-Object { $_['category'] -eq $category['category'] })
                webapp   = Get-SmokeOutcomeCount -Item @($results.webapp['items'] | Where-Object { $_['category'] -eq $category['category'] })
            })
    }

    $comparable = @{}
    foreach ($tool in $tools) {
        $comparable[$tool] = @($results[$tool]['items'] | Where-Object { $_['category'] -notin $notComparableCategories })
    }

    # A category + name that lacks a templatePath anywhere is joined on category + name for both tools.
    $fallbackKeys = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($item in @($comparable.module) + @($comparable.webapp)) {
        if (-not $item['templatePath']) {
            [void]$fallbackKeys.Add((Get-SmokeJoinKey -Category $item['category'] -Name $item['name']))
        }
    }

    $groups = [ordered]@{}
    foreach ($tool in $tools) {
        foreach ($item in $comparable[$tool]) {
            $key = Get-SmokeJoinKey -Category $item['category'] -Name $item['name']
            if (-not $fallbackKeys.Contains($key)) {
                $key = Get-SmokeJoinKey -Category $item['category'] -TemplatePath $item['templatePath'] -Name $item['name']
            }
            if (-not $groups.Contains($key)) {
                $groups[$key] = @{ module = [System.Collections.Generic.List[object]]::new(); webapp = [System.Collections.Generic.List[object]]::new() }
            }
            $groups[$key][$tool].Add($item)
        }
    }

    foreach ($group in $groups.Values) {
        $moduleItems = $group.module.ToArray()
        $webAppItems = $group.webapp.ToArray()
        $any = @($moduleItems) + @($webAppItems)
        $templatePath = $any | ForEach-Object { $_['templatePath'] } | Where-Object { $_ } | Select-Object -First 1
        $catalogKey = "$templatePath".Replace('\', '/')
        $catalogDiffers = $catalogs -and $catalogKey -and $catalogs.module[$catalogKey] -ne $catalogs.webapp[$catalogKey]
        # The expected-outcomes or onlyIn entry that explains the record. An explained record is never a finding.
        $explainedBy = $null

        if ($moduleItems.Count -gt 1 -or $webAppItems.Count -gt 1) {
            $case = 'ambiguous'
        } elseif ($moduleItems.Count -eq 1 -and $webAppItems.Count -eq 1) {
            $moduleItem = $moduleItems[0]
            $webAppItem = $webAppItems[0]
            $moduleSuccess = Test-SmokeSuccessOutcome -Outcome $moduleItem['outcome']
            $webAppSuccess = Test-SmokeSuccessOutcome -Outcome $webAppItem['outcome']
            # Look the entry up with the template path either side reported, so a path-scoped entry never covers another file.
            $probe = [ordered]@{ category = $moduleItem['category']; name = $moduleItem['name']; templatePath = $templatePath }
            $entry = Find-SmokeEntry -Entry $entries -Item $probe
            if ($entry -and $entry['expect'].Contains('module') -and $entry['expect'].Contains('webapp') -and
                (Test-SmokeExpectation -Expectation $entry['expect']['module'] -Item $moduleItem) -and
                (Test-SmokeExpectation -Expectation $entry['expect']['webapp'] -Item $webAppItem)) {
                $explainedBy = $entry
            }

            $case = if ($moduleSuccess -and $webAppSuccess) { 'match' }
            elseif ($explainedBy) { 'known-difference' }
            elseif (-not $moduleSuccess -and -not $webAppSuccess) {
                if (Test-SmokeSameFailure -ModuleItem $moduleItem -WebAppItem $webAppItem) { 'same-failure' } else { 'different-failure' }
            } elseif ($catalogDiffers) { 'catalog-differs' }
            else { 'parity-regression' }
        } else {
            $tool = if ($moduleItems.Count -eq 1) { 'module' } else { 'webapp' }
            $explainedBy = Find-SmokeEntry -Entry @($expected['onlyIn'] | Where-Object { $_['tool'] -eq $tool }) -Item $any[0]
            $lone = $any[0]
            $loneEntry = Find-SmokeEntry -Entry $entries -Item $lone
            $loneExpected = $loneEntry -and $loneEntry['expect'].Contains($tool) -and (Test-SmokeExpectation -Expectation $loneEntry['expect'][$tool] -Item $lone)
            $loneNotFound = $lone['outcome'] -eq 'skipped-other' -and $lone['message'] -cmatch '^(Not found in tenant|Already deleted)$'
            if (-not $explainedBy -and $first['phase'] -ne 'create' -and ($loneNotFound -or $loneExpected)) {
                # The web app plans every template on delete; the module only what it finds. A lone "not found"
                # or expected skip deleted nothing on either side.
                $explainedBy = if ($loneExpected) { $loneEntry } else { [ordered]@{ reason = 'Neither tool deleted it: one did not plan it, the other found nothing.'; issue = $null } }
            }
            $case = if (-not $explainedBy -and $catalogDiffers) { 'catalog-differs' } else { "only-in-$tool" }
        }

        $records.Add([ordered]@{
                case         = $case
                finding      = $cases[$case] -and -not $explainedBy
                category     = $any[0]['category']
                templatePath = $templatePath
                name         = $any[0]['name']
                reason       = if ($explainedBy) { $explainedBy['reason'] }
                entryIssue   = if ($explainedBy) { $explainedBy['issue'] }
                module       = $moduleItems
                webapp       = $webAppItems
            })
    }
}

$summary = [ordered]@{}
foreach ($case in $cases.Keys) {
    $summary[$case] = @($records | Where-Object { $_['case'] -eq $case }).Count
}

Write-SmokeJson -Path $OutFile -InputObject ([ordered]@{
        schema           = 'smoke-parity.v1'
        evaluated        = $problems.Count -eq 0
        reason           = if ($problems.Count) { "Parity not evaluated. $($problems -join ' ')" }
        slice            = if ($first) { $first['slice'] }
        phase            = if ($first) { $first['phase'] }
        moduleCatalogSha = $moduleSha
        webappCatalogSha = $webAppSha
        pinDrift         = if ($moduleSha -and $webAppSha) { $moduleSha -ne $webAppSha }
        findings         = @($records | Where-Object { $_['finding'] }).Count
        summary          = $summary
        notComparable    = $notComparable.ToArray()
        items            = $records.ToArray()
    })
