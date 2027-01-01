#Requires -Version 7.0

<#
.SYNOPSIS
    Compares two inventory files of one job and writes only the diff and the smoke-object list.
.DESCRIPTION
    No Graph and no tenant access. Objects are matched on collection and id. Smoke-named means smoke-named
    for one of the tags, case included ('[SMOKEPS] X' is a pre-existing object like any other).

    leftover   an object of the after inventory that is smoke-named (finding unless -AllowLeftover)
    notDisabled a smoke-named Conditional Access policy left in a state other than 'disabled' (finding,
               also with -AllowLeftover)
    added      an object of the after inventory that is new and not smoke-named (finding)
    missing    a non-smoke object of the before inventory that is gone (finding)
    changed    an object of both inventories, not smoke-named in at least one, whose name, timestamp,
               Conditional Access state, or mobile app committedContentVersion or size differs (finding).
               A pre-existing object renamed to a smoke name is changed and a leftover: the next sweep
               would delete it.
    unreadable a collection that one inventory could read and the other could not (finding); one that
               neither could read is listed without a finding

    The output also has the object count per collection, the SKUs of the after inventory, and the
    names of kit objects ('[IHD] ' prefix or ' - [IHD]' suffix) that existed before. It never holds
    the name of any other unchanged object.

    Exit 1 when there is a finding.
.PARAMETER Before
    Inventory taken at the start of the job.
.PARAMETER After
    Inventory taken at the end of the job.
.PARAMETER Tag
    Smoke tags or prefixes, for example '[smokeps]', '[smokeweb]'.
.PARAMETER OutFile
    Path of the diff (smoke-inventory-diff.v1).
.PARAMETER AllowLeftover
    keep_objects: smoke objects are listed but are not a finding.
.EXAMPLE
    ./scripts/smoke/Compare-SmokeInventory.ps1 -Before before.json -After after.json -Tag '[smokeps]', '[smokeweb]' -OutFile ./smoke-out/inventory-diff.module-core.json
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Before,

    [Parameter(Mandatory)]
    [string]$After,

    [Parameter(Mandatory)]
    [string[]]$Tag,

    [Parameter(Mandatory)]
    [string]$OutFile,

    [Parameter()]
    [switch]$AllowLeftover
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeTenant.psm1')

$tags = @($Tag | ForEach-Object { Get-SmokeTag -Prefix $_ })
$inventories = @{ before = Read-SmokeJson -Path $Before; after = Read-SmokeJson -Path $After }
foreach ($side in 'before', 'after') {
    if ($inventories[$side]['schema'] -ne 'smoke-inventory.v1') {
        throw "'$($side -eq 'before' ? $Before : $After)' is not a smoke-inventory.v1 file."
    }
}

$diff = [ordered]@{
    schema         = 'smoke-inventory-diff.v1'
    tags           = $tags
    beforeTakenAt  = $inventories.before['takenAt']
    afterTakenAt   = $inventories.after['takenAt']
    allowLeftover  = [bool]$AllowLeftover
    leftovers      = [System.Collections.Generic.List[object]]::new()
    notDisabled    = [System.Collections.Generic.List[object]]::new()
    added          = [System.Collections.Generic.List[object]]::new()
    missing        = [System.Collections.Generic.List[object]]::new()
    changed        = [System.Collections.Generic.List[object]]::new()
    unreadable     = [System.Collections.Generic.List[object]]::new()
    collections    = [System.Collections.Generic.List[object]]::new()
    skus           = @($inventories.after['skus'])
    kitObjects     = [System.Collections.Generic.List[object]]::new()
}

$paths = @($inventories.before['collections'].Keys) + @($inventories.after['collections'].Keys) | Select-Object -Unique
foreach ($path in $paths) {
    $beforeEntry = $inventories.before['collections'][$path]
    $afterEntry = $inventories.after['collections'][$path]
    $beforeReadable = $beforeEntry -and $beforeEntry['readable']
    $afterReadable = $afterEntry -and $afterEntry['readable']
    $diff.collections.Add([ordered]@{
            collection = $path
            before     = if ($beforeReadable) { @($beforeEntry['objects']).Count } else { $null }
            after      = if ($afterReadable) { @($afterEntry['objects']).Count } else { $null }
        })
    if (-not $beforeReadable -or -not $afterReadable) {
        $diff.unreadable.Add([ordered]@{
                collection = $path
                before     = if ($beforeEntry) { $beforeEntry['status'] } else { $null }
                after      = if ($afterEntry) { $afterEntry['status'] } else { $null }
                finding    = $beforeReadable -or $afterReadable
            })
        continue
    }

    $beforeById = @{}
    foreach ($object in @($beforeEntry['objects'])) {
        $beforeById[$object['id']] = $object
        if ($object['name'] -cmatch '^\[IHD\] |\s-\s\[IHD\]$') {
            $diff.kitObjects.Add([ordered]@{ collection = $path; name = $object['name'] })
        }
    }
    $afterIds = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($object in @($afterEntry['objects'])) {
        [void]$afterIds.Add($object['id'])
        $old = $beforeById[$object['id']]
        $smokeNamed = Test-SmokeOwnedName -Name $object['name'] -Tag $tags
        if ($smokeNamed) {
            $diff.leftovers.Add([ordered]@{ collection = $path; id = $object['id']; name = $object['name'] })
            if ($path -eq 'identity/conditionalAccess/policies' -and "$($object['state'])" -cne 'disabled') {
                $diff.notDisabled.Add([ordered]@{ collection = $path; id = $object['id']; name = $object['name']; state = $object['state'] })
            }
        }
        if (-not $old) {
            if (-not $smokeNamed) {
                $diff.added.Add([ordered]@{ collection = $path; id = $object['id']; name = $object['name'] })
            }
        } elseif (-not $smokeNamed -or -not (Test-SmokeOwnedName -Name $old['name'] -Tag $tags)) {
            $fields = [ordered]@{}
            foreach ($key in @($old.Keys) + @($object.Keys) | Select-Object -Unique) {
                if ($key -ne 'id' -and "$($old[$key])" -cne "$($object[$key])") {
                    $fields[$key] = [ordered]@{ before = $old[$key]; after = $object[$key] }
                }
            }
            if ($fields.Count -gt 0) {
                $diff.changed.Add([ordered]@{ collection = $path; id = $object['id']; name = $object['name']; fields = $fields })
            }
        }
    }
    foreach ($object in @($beforeEntry['objects'])) {
        if (-not $afterIds.Contains($object['id']) -and -not (Test-SmokeOwnedName -Name $object['name'] -Tag $tags)) {
            $diff.missing.Add([ordered]@{ collection = $path; id = $object['id']; name = $object['name'] })
        }
    }
}

$findings = $diff.added.Count + $diff.missing.Count + $diff.changed.Count + $diff.notDisabled.Count + @($diff.unreadable | Where-Object { $_.finding }).Count
if (-not $AllowLeftover) {
    $findings += $diff.leftovers.Count
}
$diff['unchanged'] = ($diff.added.Count + $diff.missing.Count + $diff.changed.Count) -eq 0
$diff['findings'] = $findings
Write-SmokeJson -Path $OutFile -InputObject $diff

Write-Host "Inventory: $($diff.leftovers.Count) smoke objects left, $($diff.added.Count) added, $($diff.missing.Count) missing, $($diff.changed.Count) changed."
foreach ($list in 'leftovers', 'notDisabled', 'added', 'missing', 'changed') {
    if ($list -eq 'leftovers' -and $AllowLeftover) {
        continue
    }
    foreach ($record in $diff[$list]) {
        Write-Host "::error title=Inventory $list::$($record.collection)/$($record.id) '$($record.name)'"
    }
}
if ($findings -gt 0) {
    exit 1
}
exit 0
