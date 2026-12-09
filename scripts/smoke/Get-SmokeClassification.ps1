#Requires -Version 7.0

<#
.SYNOPSIS
    Gives every item of one or more smoke-results.v1 files a verdict and writes classification.json.
.DESCRIPTION
    No Graph and no tenant access. Each item gets the first verdict that applies:

    collision           skipped-exists in a create phase (finding)
    regression          skipped-inuse in a delete phase (finding)
    throttled           failed with graphStatus 429 or a throttling message (finding)
    ok                  success, unless the entry for the tool expects a non-success
    ok                  would-create or would-delete, because a dry run cannot see the gate
    fixed               created, updated or deleted, but the entry for the tool expects a non-success (notice)
    ok                  skipped-other 'Not found in tenant' or 'Already deleted' in a delete-plan or delete
                        phase: nothing to delete, for example a template the create could not make. A
                        delete that misses an object the create made leaves it for the sweeper, whose
                        report makes that a finding.
    regression          non-success and no entry for the tool (finding)
    expected            non-success that matches the entry for the tool and phase
    regression-changed  non-success that does not match the entry for the tool (finding)

    A file with aborted = true adds one record with the verdict aborted (finding).

    An entry for the tool and phase that no item matched, in a file where its category ran, is
    listed under missingExpected (notice).

    The script throws when an input cannot be read. Findings never make it fail: the caller reads
    'findings' from the output.
.PARAMETER ResultsPath
    One or more smoke-results.v1 files.
.PARAMETER ExpectedOutcomesPath
    Path to smoke/expected-outcomes.json.
.PARAMETER OutFile
    Path of classification.json.
.EXAMPLE
    ./scripts/smoke/Get-SmokeClassification.ps1 -ResultsPath out/module.core.create.json -ExpectedOutcomesPath smoke/expected-outcomes.json -OutFile out/classification.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string[]]$ResultsPath,

    [Parameter(Mandatory)]
    [string]$ExpectedOutcomesPath,

    [Parameter(Mandatory)]
    [string]$OutFile
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$verdicts = [ordered]@{
    'ok'                 = $false
    'expected'           = $false
    'fixed'              = $false
    'regression'         = $true
    'regression-changed' = $true
    'collision'          = $true
    'throttled'          = $true
    'aborted'            = $true
}

function Get-SmokeVerdict {
    # Returns the verdict and the reason for one item.
    param(
        [System.Collections.IDictionary]$Item,
        [System.Collections.IDictionary]$Entry,
        [string]$Tool,
        [string]$Phase
    )

    $outcome = $Item['outcome']
    $expectation = if ($Entry) { $Entry['expect'][$Tool] }
    if ($outcome -eq 'skipped-exists' -and $Phase -eq 'create') {
        return 'collision', 'The object already existed. The strict prefix and the sweep before the run should make that impossible.'
    }
    if ($outcome -eq 'skipped-inuse' -and $Phase -eq 'delete') {
        return 'regression', 'The delete was refused because the object is in use. Smoke objects are created without assignments.'
    }
    if ($outcome -eq 'failed' -and ($Item['graphStatus'] -eq 429 -or $Item['message'] -match 'throttl|too many requests')) {
        return 'throttled', 'Graph throttled the request, so the item was not checked.'
    }
    if (Test-SmokeSuccessOutcome -Outcome $outcome) {
        if ($null -eq $expectation -or (Test-SmokeSuccessOutcome -Outcome $expectation['outcome']) -or $outcome -like 'would-*') {
            return 'ok', $null
        }
        return 'fixed', "The entry expects $($expectation['outcome']), but the item succeeded. Remove or change the entry."
    }
    if ($Phase -ne 'create' -and $outcome -eq 'skipped-other' -and $Item['message'] -cmatch '^(Not found in tenant|Already deleted)$') {
        return 'ok', 'Nothing to delete.'
    }
    if ($null -eq $expectation) {
        return 'regression', 'No expected-outcomes entry for this tool.'
    }
    if (Test-SmokeExpectation -Expectation $expectation -Item $Item) {
        return 'expected', $Entry['reason']
    }
    $matchers = foreach ($name in 'outcome', 'subCode', 'graphCode', 'messagePattern') {
        if ($expectation[$name]) { "$name '$($expectation[$name])'" }
    }
    return 'regression-changed', "The entry expects $($matchers -join ', ')."
}

$expected = Read-SmokeJson -Path $ExpectedOutcomesPath
$records = [System.Collections.Generic.List[object]]::new()
$summary = [System.Collections.Generic.List[object]]::new()
$missingExpected = [System.Collections.Generic.List[object]]::new()

foreach ($path in $ResultsPath) {
    $results = Read-SmokeResult -Path $path
    $tool = $results['tool']
    $phase = $results['phase']
    $entries = @($expected['entries'] | Where-Object { $_['phase'] -eq $phase -and $_['expect'].Contains($tool) })
    $matchedEntries = [System.Collections.Generic.HashSet[object]]::new()
    $fileRecords = [System.Collections.Generic.List[object]]::new()

    if ($results['aborted']) {
        $fileRecords.Add([ordered]@{
                tool = $tool; slice = $results['slice']; phase = $phase
                category = $null; templatePath = $null; name = $null; outcome = $null
                graphStatus = $null; graphCode = $null; subCode = $null; message = $null
                verdict = 'aborted'; finding = $true
                reason = "The run aborted. $($results['abortMessage'])".Trim()
                entryIssue = $null
            })
    }

    foreach ($item in $results['items']) {
        $entry = Find-SmokeEntry -Entry $entries -Item $item
        if ($entry) {
            [void]$matchedEntries.Add($entry)
        }
        $verdict, $reason = Get-SmokeVerdict -Item $item -Entry $entry -Tool $tool -Phase $phase
        $fileRecords.Add([ordered]@{
                tool = $tool; slice = $results['slice']; phase = $phase
                category = $item['category']; templatePath = $item['templatePath']; name = $item['name']; outcome = $item['outcome']
                graphStatus = $item['graphStatus']; graphCode = $item['graphCode']; subCode = $item['subCode']; message = $item['message']
                verdict = $verdict; finding = $verdicts[$verdict]; reason = $reason
                entryIssue = if ($entry) { $entry['issue'] } else { $null }
            })
    }

    if (-not $results['aborted']) {
        $categoriesRun = @($results['items'] | ForEach-Object { $_['category'] })
        foreach ($entry in $entries) {
            if (-not $matchedEntries.Contains($entry) -and $entry['category'] -in $categoriesRun) {
                $missingExpected.Add([ordered]@{
                        tool = $tool; slice = $results['slice']; phase = $phase
                        category = $entry['category']; templatePath = $entry['templatePath']; name = $entry['name']
                        expectedOutcome = $entry['expect'][$tool]['outcome']; entryIssue = $entry['issue']
                        reason = 'No item matched this entry although its category ran. The template may have been renamed or removed.'
                    })
            }
        }
    }

    $counts = [ordered]@{}
    foreach ($verdict in $verdicts.Keys) {
        $counts[$verdict] = @($fileRecords | Where-Object { $_['verdict'] -eq $verdict }).Count
    }
    $summary.Add([ordered]@{
            tool = $tool; slice = $results['slice']; phase = $phase; mode = $results['mode']; aborted = $results['aborted']
            total = $fileRecords.Count
            findings = @($fileRecords | Where-Object { $_['finding'] }).Count
            counts = $counts
        })
    $records.AddRange($fileRecords)
}

Write-SmokeJson -Path $OutFile -InputObject ([ordered]@{
        schema          = 'smoke-classification.v1'
        findings        = @($records | Where-Object { $_['finding'] }).Count
        summary         = $summary.ToArray()
        items           = $records.ToArray()
        missingExpected = $missingExpected.ToArray()
    })
