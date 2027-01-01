#Requires -Version 7.0

<#
.SYNOPSIS
    Exits 1 unless every object a delete plan would delete is smoke-named for the tag, case included.
.DESCRIPTION
    No Graph and no tenant access. Reads a smoke-results.v1 file of a delete-plan phase. Every item with
    the outcome would-delete must have a rawName that is smoke-named for the tag: it starts with '<tag> '
    or ends with ' - <tag>', case included.

    With -InventoryPath (the inventory taken before the create), an item whose id is in that inventory
    targets an object that existed before the run; that object's name must be smoke-named as well. This
    catches a plan that names '[smokeps] X' but resolved to the id of '[SMOKEPS] X'.

    An aborted results file fails the check too: the plan was not seen.
.PARAMETER ResultsPath
    smoke-results.v1 file of the delete-plan phase.
.PARAMETER Tag
    The tool's smoke tag or prefix, for example '[smokeps]'.
.PARAMETER InventoryPath
    Optional smoke-inventory.v1 file taken before the create.
.EXAMPLE
    ./scripts/smoke/Assert-SmokeDeletePlan.ps1 -ResultsPath ./smoke-out/results/smoke-results.module.core.delete-plan.json -Tag '[smokeps]'
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ResultsPath,

    [Parameter(Mandatory)]
    [string]$Tag,

    [Parameter()]
    [string]$InventoryPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeTenant.psm1')

$smokeTag = Get-SmokeTag -Prefix $Tag
$results = Read-SmokeResult -Path $ResultsPath
if ($results['phase'] -ne 'delete-plan') {
    throw "'$ResultsPath' is a $($results['phase']) phase, not a delete-plan phase."
}
if ($results['aborted']) {
    Write-Host "::error title=Delete plan::The delete plan aborted, so it was not checked. $($results['abortMessage'])"
    exit 1
}

$preExisting = @{}
if ($InventoryPath) {
    $inventory = Read-SmokeJson -Path $InventoryPath
    foreach ($entry in $inventory['collections'].Values) {
        foreach ($object in @($entry['objects'])) {
            $preExisting[$object['id']] = $object['name']
        }
    }
}

$planned = @($results['items'] | Where-Object { $_['outcome'] -eq 'would-delete' })
$violations = [System.Collections.Generic.List[string]]::new()
foreach ($item in $planned) {
    $rawName = "$($item['rawName'])"
    if (-not (Test-SmokeOwnedName -Name $rawName -Tag $smokeTag)) {
        $violations.Add("'$rawName' ($($item['category'])) is not smoke-named for $smokeTag.")
        continue
    }
    $id = "$($item['id'])"
    if ($id -and $preExisting.ContainsKey($id) -and -not (Test-SmokeOwnedName -Name $preExisting[$id] -Tag $smokeTag)) {
        $violations.Add("'$rawName' ($($item['category'])) resolves to $id, which existed before the run as '$($preExisting[$id])'.")
    }
}

foreach ($violation in $violations) {
    Write-Host "::error title=Delete plan::$violation"
}
if ($violations.Count -gt 0) {
    Write-Host "The delete plan holds $($violations.Count) of $($planned.Count) objects that are not the run's own. The tool delete must not run."
    exit 1
}
Write-Host "Delete plan: all $($planned.Count) objects are smoke-named for $smokeTag."
exit 0
