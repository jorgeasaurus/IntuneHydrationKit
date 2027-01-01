#Requires -Version 7.0

<#
.SYNOPSIS
    Writes the run summary of the tenant-smoke workflow (summary.md) and its verdict (verdict.json).
.DESCRIPTION
    No Graph and no tenant access. Reads, recursively under -InputDir: classification.json,
    parity.<slice>.<phase>.json, smoke-results.*.json, sweep.<job>.json and inventory-diff.<job>.json.

    summary.md has: the verdict; one row per tool and slice (created, failed, skipped as expected,
    regressions, fixed, deleted by the tool, swept after the tool, left over); the commits; the licence
    SKUs; the regressions with Graph status, code and message; fixed and missing-entry notices; parity per
    slice and phase, with "mobile apps: not comparable item-for-item" and the counts per tool; the sweeps;
    the inventory verdict; failed jobs; the warning when the last commit is 45 or more days old (GitHub
    turns a schedule off after 60 days without activity).

    The run is red when there is a finding: a classification or parity finding, a sweep or inventory
    finding, or a job that failed or was cancelled. verdict.json has red, the reasons, a fingerprint of the
    finding set (names, not ids, so the same failure gives the same fingerprint every week) and the smoke
    objects left at the end of the run, which leftovers.md lists for the leftover issue.

    The end state comes only from the inventory of the last tenant job that ran (in workflow order:
    preflight, the tool jobs, final-sweep), taken after its last tenant operation. An earlier job's
    inventory says nothing about what later jobs did. Without that inventory, inventoryTaken is false, no
    leftovers are listed and the run is red: its final state is unknown.

    notInventoried lists the collections an inventory could not read because the tenant lacks their
    licence. The summary names them beside the verdict: the run proves nothing about them.
.PARAMETER InputDir
    Folder with the downloaded artifacts and the compare output.
.PARAMETER OutDir
    Folder for summary.md, leftovers.md and verdict.json.
.PARAMETER Mode
    Mode of the run.
.PARAMETER KeepObjects
    keep_objects of the run: smoke objects left at the end are expected and go to the leftover issue.
.PARAMETER JobResultsJson
    toJSON(needs) of the report job: each job's result.
.PARAMETER ModuleSha
    Commit of the module under test.
.PARAMETER RunUrl
    Link to the workflow run.
.PARAMETER LastCommitDate
    Date of the last commit on the default branch.
.EXAMPLE
    ./scripts/smoke/Write-SmokeSummary.ps1 -InputDir ./artifacts -OutDir ./report -Mode live -JobResultsJson $env:NEEDS -ModuleSha $env:GITHUB_SHA -RunUrl $url
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$InputDir,

    [Parameter(Mandatory)]
    [string]$OutDir,

    [Parameter(Mandatory)]
    [ValidateSet('offline', 'inventory', 'dry-run', 'live')]
    [string]$Mode,

    [Parameter()]
    [switch]$KeepObjects,

    [Parameter()]
    [string]$JobResultsJson = '{}',

    [Parameter()]
    [string]$ModuleSha,

    [Parameter()]
    [string]$RunUrl,

    [Parameter()]
    [Nullable[datetime]]$LastCommitDate
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

function Format-Cell {
    param($Value)
    $text = "$Value" -replace '\r?\n', ' ' -replace '\|', '\|'
    if ($text.Length -gt 200) {
        $text = $text.Substring(0, 197) + '...'
    }
    return $text
}

$inputFiles = @(Get-ChildItem -LiteralPath $InputDir -Recurse -File)
function Get-SmokeFile {
    param([string]$Pattern)
    return @($inputFiles | Where-Object { $_.Name -match $Pattern } | Sort-Object Name)
}

$findingKeys = [System.Collections.Generic.List[string]]::new()
$reasons = [System.Collections.Generic.List[string]]::new()
$lines = [System.Collections.Generic.List[string]]::new()

$classificationFile = Get-SmokeFile -Pattern '^classification\.json$' | Select-Object -First 1
$classification = if ($classificationFile) { Read-SmokeJson -Path $classificationFile.FullName }
$records = @(if ($classification) { $classification['items'] })
$resultsFiles = Get-SmokeFile -Pattern '^smoke-results\.(module|webapp)\.(core|apps|cis)\.(create|delete-plan|delete)\.json$'
$results = @($resultsFiles | ForEach-Object { Read-SmokeJson -Path $_.FullName })
$parities = @(Get-SmokeFile -Pattern '^parity\.(core|apps|cis)\.(create|delete-plan|delete)\.json$' | ForEach-Object { Read-SmokeJson -Path $_.FullName })
$sweeps = [ordered]@{}
foreach ($file in (Get-SmokeFile -Pattern '^sweep\..+\.json$')) {
    $sweeps[$file.BaseName.Substring(6)] = Read-SmokeJson -Path $file.FullName
}
$diffs = [ordered]@{}
foreach ($file in (Get-SmokeFile -Pattern '^inventory-diff\..+\.json$')) {
    $diffs[$file.BaseName.Substring(15)] = Read-SmokeJson -Path $file.FullName
}
$jobs = $JobResultsJson | ConvertFrom-Json -AsHashtable

foreach ($record in @($records | Where-Object { $_['finding'] })) {
    $findingKeys.Add("classification|$($record['verdict'])|$($record['tool'])|$($record['slice'])|$($record['phase'])|$($record['category'])|$($record['templatePath'])|$($record['name'])")
}
if ($classification -and $classification['findings'] -gt 0) {
    $reasons.Add("$($classification['findings']) classification findings")
}
foreach ($parity in $parities) {
    foreach ($item in @($parity['items'] | Where-Object { $_['finding'] })) {
        $findingKeys.Add("parity|$($item['case'])|$($parity['slice'])|$($parity['phase'])|$($item['category'])|$($item['templatePath'])|$($item['name'])")
    }
    if ($parity['findings'] -gt 0) {
        $reasons.Add("$($parity['findings']) parity findings in $($parity['slice']) $($parity['phase'])")
    }
}
foreach ($job in $sweeps.Keys) {
    $sweep = $sweeps[$job]
    foreach ($list in 'refused', 'failed', 'notSmokeNamed') {
        foreach ($record in @($sweep[$list])) {
            $findingKeys.Add("sweep|$job|$list|$($record['collection'])|$($record['name'])")
        }
    }
    if ($sweep['expectEmpty']) {
        foreach ($record in @($sweep['deleted'])) {
            $findingKeys.Add("sweep|$job|left-by-tool-delete|$($record['collection'])|$($record['name'])")
        }
    }
    if ($sweep['findings'] -gt 0) {
        $reasons.Add("$($sweep['findings']) sweep findings in $job")
    }
}
foreach ($job in $diffs.Keys) {
    $diff = $diffs[$job]
    foreach ($list in 'added', 'missing', 'changed', 'leftovers', 'notDisabled') {
        if ($list -eq 'leftovers' -and $diff['allowLeftover']) {
            continue
        }
        foreach ($record in @(if ($diff.Contains($list)) { $diff[$list] })) {
            $findingKeys.Add("inventory|$job|$list|$($record['collection'])|$($record['name'])")
        }
    }
    foreach ($record in @($diff['unreadable'] | Where-Object { $_['finding'] })) {
        $findingKeys.Add("inventory|$job|unreadable|$($record['collection'])")
    }
    if ($diff['findings'] -gt 0) {
        $reasons.Add("$($diff['findings']) inventory findings in $job")
    }
}
$failedJobs = @($jobs.Keys | Where-Object { $jobs[$_]['result'] -in 'failure', 'cancelled' } | Sort-Object)
foreach ($job in $failedJobs) {
    $findingKeys.Add("job|$job|$($jobs[$job]['result'])")
    $reasons.Add("job $job $($jobs[$job]['result'])")
}

# The tenant jobs in the order they run, with the name of their inventory-diff file.
$tenantJobs = [ordered]@{
    'preflight' = 'preflight'; 'module-core' = 'module-core'; 'webapp-core' = 'webapp-core'; 'module-apps' = 'module-apps'
    'webapp-apps' = 'webapp-apps'; 'module-cis' = 'module-cis'; 'webapp-cis' = 'webapp-cis'; 'final-sweep' = 'final'
}
$lastTenantJob = @($tenantJobs.Keys | Where-Object { $jobs.Contains($_) -and $jobs[$_]['result'] -ne 'skipped' }) | Select-Object -Last 1
$finalDiff = if ($lastTenantJob) { $diffs[$tenantJobs[$lastTenantJob]] }
if ($lastTenantJob -and -not $finalDiff) {
    $findingKeys.Add("inventory|$lastTenantJob|final-state-unknown")
    $reasons.Add("no inventory after $lastTenantJob, the last job that ran against the tenant, so the final state is unknown")
}
$notInventoried = [ordered]@{}
foreach ($diff in $diffs.Values) {
    foreach ($record in @($diff['unreadable'] | Where-Object { -not $_['finding'] })) {
        $notInventoried[$record['collection']] = $record['after']
    }
}

$sortedKeys = @($findingKeys | Sort-Object -Unique)
$red = $sortedKeys.Count -gt 0
$fingerprint = if ($red) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($sortedKeys -join "`n"))
    ([System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join ''
}

$leftovers = @(if ($finalDiff) { $finalDiff['leftovers'] })

$verdictText = if ($red) { 'RED' } else { 'GREEN' }
$lines.Add("# Tenant smoke test: $verdictText")
$lines.Add('')
$lines.Add("Mode **$Mode**$(if ($KeepObjects) { ', keep_objects' }). $(if ($RunUrl) { "[Workflow run]($RunUrl)." })")
$lines.Add('')
if ($red) {
    $lines.Add("Findings: $($reasons -join '; ').")
} else {
    $lines.Add('No findings.')
}
$lines.Add('')
if ($notInventoried.Count -gt 0) {
    $lines.Add("Not inventoried, so the run proves nothing about them: $(@($notInventoried.Keys | ForEach-Object { "$_ (HTTP $($notInventoried[$_]))" }) -join ', ').")
    $lines.Add('')
}

$lines.Add('| Tool | Slice | Created | Failed | Skipped (expected) | Regressions | Fixed | Deleted by tool | Swept | Left over |')
$lines.Add('|---|---|---|---|---|---|---|---|---|---|')
foreach ($tool in 'module', 'webapp') {
    foreach ($slice in 'core', 'apps', 'cis') {
        $sliceResults = @($results | Where-Object { $_['tool'] -eq $tool -and $_['slice'] -eq $slice })
        if ($sliceResults.Count -eq 0) {
            continue
        }
        $items = @($sliceResults | ForEach-Object { $result = $_; @($result['items']) | ForEach-Object { $_['phase'] = $result['phase']; $_ } })
        $sliceRecords = @($records | Where-Object { $_['tool'] -eq $tool -and $_['slice'] -eq $slice })
        $created = @($items | Where-Object { $_['phase'] -eq 'create' -and $_['outcome'] -in 'created', 'updated', 'would-create' }).Count
        $failed = @($items | Where-Object { $_['phase'] -eq 'create' -and $_['outcome'] -eq 'failed' }).Count
        $expected = @($sliceRecords | Where-Object { $_['phase'] -eq 'create' -and $_['verdict'] -eq 'expected' }).Count
        $regressions = @($sliceRecords | Where-Object { $_['finding'] }).Count
        $fixed = @($sliceRecords | Where-Object { $_['verdict'] -eq 'fixed' }).Count
        $deleted = @($items | Where-Object { $_['phase'] -eq 'delete' -and $_['outcome'] -eq 'deleted' }).Count
        $sweepKey = if ($sweeps.Contains("$tool-$slice")) { "$tool-$slice" } elseif ($tool -eq 'module' -and $sweeps.Contains("offline-$slice")) { "offline-$slice" }
        $swept = if ($sweepKey) { @($sweeps[$sweepKey]['deleted']).Count } else { '' }
        $diff = $diffs["$tool-$slice"]
        $left = if ($diff) { @($diff['leftovers']).Count } else { '' }
        $lines.Add("| $tool | $slice | $created | $failed | $expected | $regressions | $fixed | $deleted | $swept | $left |")
    }
}
$lines.Add('')

$webApp = $results | Where-Object { $_['tool'] -eq 'webapp' } | Select-Object -First 1
$lines.Add('## Commits')
$lines.Add('')
$lines.Add("- Module: $(if ($ModuleSha) { $ModuleSha } else { 'unknown' })")
if ($webApp) {
    $lines.Add("- Web app: $(if ($webApp['toolSha']) { $webApp['toolSha'] } else { 'unknown' })")
    $lines.Add("- Module commit the web app's templates come from (.module-ref): $(if ($webApp['catalogSha']) { $webApp['catalogSha'] } else { 'unknown' })")
}
$skus = @($diffs.Values | ForEach-Object { @($_['skus']) } | Where-Object { $_ } | Sort-Object -Unique)
if ($skus.Count -gt 0) {
    $lines.Add("- Licence SKUs: $($skus -join ', ')")
}
$lines.Add('')

$findingRecords = @($records | Where-Object { $_['finding'] })
if ($findingRecords.Count -gt 0) {
    $lines.Add('## Regressions')
    $lines.Add('')
    $lines.Add('| Tool | Slice | Phase | Verdict | Category | Name | Graph | Message |')
    $lines.Add('|---|---|---|---|---|---|---|---|')
    foreach ($record in $findingRecords) {
        $graph = (@($record['graphStatus'], $record['graphCode'], $record['subCode']) | Where-Object { $_ }) -join ' '
        $lines.Add("| $($record['tool']) | $($record['slice']) | $($record['phase']) | $($record['verdict']) | $($record['category']) | $(Format-Cell $record['name']) | $(Format-Cell $graph) | $(Format-Cell $(if ($record['message']) { $record['message'] } else { $record['reason'] })) |")
    }
    $lines.Add('')
}

$fixedRecords = @($records | Where-Object { $_['verdict'] -eq 'fixed' })
$missingExpected = @(if ($classification) { $classification['missingExpected'] })
if ($fixedRecords.Count -gt 0 -or $missingExpected.Count -gt 0) {
    $lines.Add('## Notices')
    $lines.Add('')
    foreach ($record in $fixedRecords) {
        $lines.Add("- Fixed: $($record['tool']) $($record['slice']) $($record['phase']) '$(Format-Cell $record['name'])'. $($record['reason'])")
    }
    foreach ($entry in $missingExpected) {
        $lines.Add("- No item for the expected-outcomes entry $($entry['tool']) $($entry['phase']) '$(Format-Cell $entry['name'])'. $($entry['reason'])")
    }
    $lines.Add('')
}

if ($parities.Count -gt 0) {
    $lines.Add('## Parity')
    $lines.Add('')
    foreach ($parity in $parities) {
        $lines.Add("### $($parity['slice']) $($parity['phase'])")
        $lines.Add('')
        if (-not $parity['evaluated']) {
            $lines.Add("Parity not evaluated. $($parity['reason'])")
            $lines.Add('')
            continue
        }
        $counts = @($parity['summary'].Keys | Where-Object { $parity['summary'][$_] } | ForEach-Object { "$_ $($parity['summary'][$_])" })
        $lines.Add("$($counts -join ', '). Catalog SHAs: module $($parity['moduleCatalogSha']), web app $($parity['webappCatalogSha'])$(if ($parity['pinDrift']) { ' (pin drift)' }).")
        foreach ($block in @($parity['notComparable'])) {
            $lines.Add('')
            $lines.Add("$($block['category'] -eq 'mobileApps' ? 'mobile apps' : $block['category']): not comparable item-for-item. $($block['reason'])")
            foreach ($tool in 'module', 'webapp') {
                $outcomes = @($block[$tool]['outcomes'].Keys | ForEach-Object { "$_ $($block[$tool]['outcomes'][$_])" })
                $lines.Add("- $tool`: $($block[$tool]['total']) items$(if ($outcomes) { " ($($outcomes -join ', '))" })")
            }
        }
        $parityFindings = @($parity['items'] | Where-Object { $_['finding'] })
        if ($parityFindings.Count -gt 0) {
            $lines.Add('')
            $lines.Add('| Case | Category | Name | Module | Web app |')
            $lines.Add('|---|---|---|---|---|')
            foreach ($item in $parityFindings) {
                $sides = foreach ($tool in 'module', 'webapp') {
                    (@($item[$tool]) | ForEach-Object { "$($_['outcome']) $($_['subCode']) $($_['message'])".Trim() }) -join '; '
                }
                $lines.Add("| $($item['case']) | $($item['category']) | $(Format-Cell $item['name']) | $(Format-Cell $sides[0]) | $(Format-Cell $sides[1]) |")
            }
        }
        $lines.Add('')
    }
}

if ($sweeps.Count -gt 0) {
    $lines.Add('## Sweeps')
    $lines.Add('')
    $lines.Add('| Sweep | Tags | Deleted | Would delete | Refused | Failed | Recorded id not smoke-named |')
    $lines.Add('|---|---|---|---|---|---|---|')
    foreach ($job in $sweeps.Keys) {
        $sweep = $sweeps[$job]
        $lines.Add("| $job$(if ($sweep['expectEmpty']) { ' (after the tool delete)' }) | $(@($sweep['tags']) -join ' ') | $(@($sweep['deleted']).Count) | $(@($sweep['wouldDelete']).Count) | $(@($sweep['refused']).Count) | $(@($sweep['failed']).Count) | $(@($sweep['notSmokeNamed']).Count) |")
    }
    foreach ($job in $sweeps.Keys) {
        foreach ($list in 'refused', 'failed', 'notSmokeNamed') {
            foreach ($record in @($sweeps[$job][$list])) {
                $lines.Add("- $job $list`: $($record['collection']) '$(Format-Cell $record['name'])' ($($record['id'])). $(Format-Cell $record['reason'])")
            }
        }
        if ($sweeps[$job]['expectEmpty']) {
            foreach ($record in @($sweeps[$job]['deleted'])) {
                $lines.Add("- $job`: the tool delete left $($record['collection']) '$(Format-Cell $record['name'])'; the sweeper removed it.")
            }
        }
    }
    $lines.Add('')
}

if ($diffs.Count -gt 0) {
    $lines.Add('## Inventory')
    $lines.Add('')
    foreach ($job in $diffs.Keys) {
        $diff = $diffs[$job]
        $state = if ($diff['unchanged']) { 'no pre-existing object changed' } else { "$(@($diff['added']).Count) added, $(@($diff['missing']).Count) missing, $(@($diff['changed']).Count) changed" }
        $lines.Add("- $job`: $state; $(@($diff['leftovers']).Count) smoke objects left$(if ($diff['allowLeftover']) { ' (keep_objects)' }).")
        foreach ($list in 'added', 'missing', 'changed', 'leftovers', 'notDisabled') {
            foreach ($record in @(if ($diff.Contains($list)) { $diff[$list] })) {
                $fields = if ($record.Contains('fields')) { " ($(@($record['fields'].Keys) -join ', '))" } else { '' }
                $lines.Add("  - $list`: $($record['collection']) '$(Format-Cell $record['name'])' ($($record['id']))$fields")
            }
        }
        foreach ($record in @($diff['unreadable'])) {
            $lines.Add("  - not readable: $($record['collection']) (before $($record['before']), after $($record['after']))")
        }
    }
    $kit = $diffs.Values | Select-Object -First 1
    $kitObjects = @(if ($kit) { $kit['kitObjects'] })
    if ($kitObjects.Count -gt 0) {
        $lines.Add('')
        $lines.Add("<details><summary>$($kitObjects.Count) kit objects ([IHD]) in the tenant before the run</summary>")
        $lines.Add('')
        foreach ($group in ($kitObjects | Group-Object { $_['collection'] })) {
            $lines.Add("- $($group.Name): $(($group.Group | ForEach-Object { Format-Cell $_['name'] }) -join '; ')")
        }
        $lines.Add('')
        $lines.Add('</details>')
    }
    $lines.Add('')
}

if ($failedJobs.Count -gt 0) {
    $lines.Add('## Jobs that did not succeed')
    $lines.Add('')
    foreach ($job in $failedJobs) {
        $lines.Add("- $job`: $($jobs[$job]['result'])")
    }
    $lines.Add('')
}

if ($LastCommitDate) {
    $days = [int]((Get-Date).ToUniversalTime() - $LastCommitDate.ToUniversalTime()).TotalDays
    if ($days -ge 45) {
        $lines.Add("> Warning: the last commit on the default branch is $days days old. GitHub turns a scheduled workflow off after 60 days without repository activity.")
        $lines.Add('')
    }
}

$leftoverLines = [System.Collections.Generic.List[string]]::new()
$leftoverLines.Add("Smoke objects are left in the dev tenant after $(if ($RunUrl) { "[this run]($RunUrl)" } else { 'the run' })$(if ($KeepObjects) { ' (keep_objects)' }). The next live run's sweep removes them.")
$leftoverLines.Add('')
$leftoverLines.Add('| Type | Name | Id |')
$leftoverLines.Add('|---|---|---|')
foreach ($record in $leftovers) {
    $leftoverLines.Add("| $($record['collection']) | $(Format-Cell $record['name']) | $($record['id']) |")
}
$leftoverKeys = @($leftovers | ForEach-Object { "$($_['collection'])|$($_['id'])" } | Sort-Object)
$leftoverFingerprint = if ($leftoverKeys.Count -gt 0) {
    ([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($leftoverKeys -join "`n"))) | ForEach-Object { $_.ToString('x2') }) -join ''
}

$null = New-Item -Path $OutDir -ItemType Directory -Force
Set-Content -LiteralPath (Join-Path -Path $OutDir -ChildPath 'summary.md') -Value ($lines -join "`n") -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path -Path $OutDir -ChildPath 'leftovers.md') -Value ($leftoverLines -join "`n") -Encoding utf8NoBOM
Write-SmokeJson -Path (Join-Path -Path $OutDir -ChildPath 'verdict.json') -InputObject ([ordered]@{
        schema      = 'smoke-verdict.v1'
        red         = $red
        findings    = $sortedKeys.Count
        reasons     = $reasons.ToArray()
        fingerprint = $fingerprint
        leftovers   = $leftovers
        leftoverFingerprint = $leftoverFingerprint
        inventoryTaken = $null -ne $finalDiff
        notInventoried = @($notInventoried.Keys)
    })
Write-Host "Smoke run: $verdictText ($($sortedKeys.Count) findings)."
