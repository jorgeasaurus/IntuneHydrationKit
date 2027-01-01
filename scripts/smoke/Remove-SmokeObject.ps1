#Requires -Version 7.0

<#
.SYNOPSIS
    The independent sweeper: deletes smoke-named objects of the given tags and writes a sweep report.
.DESCRIPTION
    Knows nothing of templates or the hydration marker. It reads every collection of Get-SmokeCollection
    and nothing else, and deletes:

    - every object whose name is smoke-named for one of the tags, case included ('[SMOKEPS] X' is not);
    - every id of the -CreatedIdsPath files that is still smoke-named. The id is looked up in all those
      listings, and when none has it, with a GET on the fixed collection named by objectType. The file's url
      is never used.
      A recorded id that answers 404 or 400 ResourceNotFound is gone.

    A collection that needs a licence and answers 400, 403 or 404 is listed in unreadable. Any other failure
    to list a collection is a failed record: its smoke objects were not found. The other collections are
    still swept.

    Collections are swept dependents first (compliance policies, compliance scripts, configuration
    policies, Conditional Access, app protection, mobile apps, remediations, enrollment, notifications,
    filters, groups last). Each object is read again right before its DELETE and deleted only when that
    read is still smoke-named and, for Conditional Access, its state is 'disabled'. Anything else is
    refused and reported.

    With -WhatIf nothing is deleted and the report lists wouldDelete. With -ExpectEmpty (the tool delete
    of the job ran) every object the sweeper deletes is a finding, because the tool's delete missed it.

    Exit 1 when the report has findings: a refused object, a failed listing, read or delete, a recorded id
    that is not smoke-named, or a deletion under -ExpectEmpty.
.PARAMETER Tag
    Smoke tags or prefixes, for example '[smokeps]', '[smokeweb]'.
.PARAMETER AccessToken
    Graph token (SecureString).
.PARAMETER OutFile
    Path of the sweep report (smoke-sweep.v1).
.PARAMETER CreatedIdsPath
    created-ids files of the tools. Missing files are ignored.
.PARAMETER ExpectEmpty
    The tool delete ran, so nothing should be left to sweep.
.PARAMETER GraphBaseUri
    Graph host, https://graph.microsoft.com by default.
.EXAMPLE
    ./scripts/smoke/Remove-SmokeObject.ps1 -Tag '[smokeps]', '[smokeweb]' -AccessToken $token -OutFile ./smoke-out/sweep.final.json
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string[]]$Tag,

    [Parameter(Mandatory)]
    [securestring]$AccessToken,

    [Parameter(Mandatory)]
    [string]$OutFile,

    [Parameter()]
    [string[]]$CreatedIdsPath,

    [Parameter()]
    [switch]$ExpectEmpty,

    [Parameter()]
    [string]$GraphBaseUri = 'https://graph.microsoft.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeTenant.psm1')

$tags = @($Tag | ForEach-Object { Get-SmokeTag -Prefix $_ })
$collections = @(Get-SmokeCollection)
$collectionByPath = @{}
foreach ($collection in $collections) {
    $collectionByPath[$collection.Path] = $collection
}

$report = [ordered]@{
    schema       = 'smoke-sweep.v1'
    tags         = $tags
    whatIf       = [bool]$WhatIfPreference
    expectEmpty  = [bool]$ExpectEmpty
    deleted      = [System.Collections.Generic.List[object]]::new()
    wouldDelete  = [System.Collections.Generic.List[object]]::new()
    refused      = [System.Collections.Generic.List[object]]::new()
    failed       = [System.Collections.Generic.List[object]]::new()
    notSmokeNamed = [System.Collections.Generic.List[object]]::new()
    unreadable   = [System.Collections.Generic.List[object]]::new()
}

function New-SmokeRecord {
    param([string]$Collection, [string]$Id, [string]$Name, [string]$Reason)

    $record = [ordered]@{ collection = $Collection; id = $Id; name = $Name }
    if ($Reason) {
        $record['reason'] = $Reason
    }
    return $record
}

# Listings: collection -> id -> name
$listing = [ordered]@{}
foreach ($collection in $collections) {
    $listing[$collection.Path] = [ordered]@{}
    try {
        foreach ($object in @(Get-SmokeGraphList -Uri "$GraphBaseUri/beta/$($collection.Path)" -AccessToken $AccessToken)) {
            $listing[$collection.Path]["$(Get-SmokeProperty -InputObject $object -Name 'id')"] = "$(Get-SmokeProperty -InputObject $object -Name $collection.Name)"
        }
    } catch {
        $status = Get-SmokeHttpStatus -ErrorRecord $_
        if (Test-SmokeCollectionUnavailable -Collection $collection -Status $status) {
            $report.unreadable.Add([ordered]@{ collection = $collection.Path; status = $status })
        } else {
            $report.failed.Add((New-SmokeRecord -Collection $collection.Path -Id $null -Name $null -Reason "Cannot list the collection, so its smoke objects were not found. $($_.Exception.Message)"))
        }
    }
}

# Candidates by 'collection|id', in collection order when deleted.
$candidates = [ordered]@{}
foreach ($path in $listing.Keys) {
    foreach ($id in $listing[$path].Keys) {
        if (Test-SmokeOwnedName -Name $listing[$path][$id] -Tag $tags) {
            $candidates["$path|$id"] = New-SmokeRecord -Collection $path -Id $id -Name $listing[$path][$id]
        }
    }
}

foreach ($file in @($CreatedIdsPath | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })) {
    foreach ($entry in @(Read-SmokeJson -Path $file)) {
        $id = "$($entry['id'])"
        if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            $report.notSmokeNamed.Add((New-SmokeRecord -Collection $null -Id $id -Name $entry['rawName'] -Reason "The recorded id in '$file' is not a Graph object id."))
            continue
        }
        $objectType = "$($entry['objectType'])"
        $foundIn = @($listing.Keys | Where-Object { $listing[$_].Contains($id) })
        if ($foundIn.Count -eq 0 -and $collectionByPath.ContainsKey($objectType)) {
            try {
                $object = Invoke-SmokeGraphRequest -Method GET -Uri "$GraphBaseUri/beta/$objectType/$id" -AccessToken $AccessToken
                $listing[$objectType][$id] = "$(Get-SmokeProperty -InputObject $object -Name $collectionByPath[$objectType].Name)"
                $foundIn = @($objectType)
            } catch {
                if (-not (Test-GraphResourceNotFound -ErrorRecord $_)) {
                    $report.failed.Add((New-SmokeRecord -Collection $objectType -Id $id -Name $entry['rawName'] -Reason $_.Exception.Message))
                }
            }
        }
        foreach ($path in $foundIn) {
            $name = $listing[$path][$id]
            if (Test-SmokeOwnedName -Name $name -Tag $tags) {
                $candidates["$path|$id"] = New-SmokeRecord -Collection $path -Id $id -Name $name
            } else {
                $report.notSmokeNamed.Add((New-SmokeRecord -Collection $path -Id $id -Name $name -Reason 'The run recorded this id, but the object is not smoke-named. It was not deleted.'))
            }
        }
    }
}

foreach ($collection in $collections) {
    foreach ($candidate in @($candidates.Values | Where-Object { $_.collection -eq $collection.Path })) {
        $uri = "$GraphBaseUri/beta/$($collection.Path)/$($candidate.id)"
        try {
            $current = Invoke-SmokeGraphRequest -Method GET -Uri $uri -AccessToken $AccessToken
        } catch {
            if (Test-GraphResourceNotFound -ErrorRecord $_) {
                $status = Get-SmokeHttpStatus -ErrorRecord $_
                Write-Host "Sweep: skipping stale list entry $($collection.Path)/$($candidate.id) '$($candidate.name)' (HTTP $status)."
            } else {
                $report.failed.Add((New-SmokeRecord -Collection $collection.Path -Id $candidate.id -Name $candidate.name -Reason $_.Exception.Message))
            }
            continue
        }
        $name = "$(Get-SmokeProperty -InputObject $current -Name $collection.Name)"
        if (-not (Test-SmokeOwnedName -Name $name -Tag $tags)) {
            $report.refused.Add((New-SmokeRecord -Collection $collection.Path -Id $candidate.id -Name $name -Reason 'The object is no longer smoke-named.'))
            continue
        }
        if ($collection.Path -eq 'identity/conditionalAccess/policies') {
            $state = "$(Get-SmokeProperty -InputObject $current -Name 'state')"
            if ($state -cne 'disabled') {
                $report.refused.Add((New-SmokeRecord -Collection $collection.Path -Id $candidate.id -Name $name -Reason "The Conditional Access policy is '$state', not 'disabled'. Not deleted."))
                continue
            }
        }
        $record = New-SmokeRecord -Collection $collection.Path -Id $candidate.id -Name $name
        if (-not $PSCmdlet.ShouldProcess("$($collection.Path)/$($candidate.id) '$name'", 'DELETE')) {
            $report.wouldDelete.Add($record)
            continue
        }
        try {
            $null = Invoke-SmokeGraphRequest -Method DELETE -Uri $uri -AccessToken $AccessToken
            $report.deleted.Add($record)
        } catch {
            if (-not (Test-GraphResourceNotFound -ErrorRecord $_)) {
                $deleteError = $_
                $isGone = $false
                if ((Get-SmokeHttpStatus -ErrorRecord $deleteError) -eq 0) {
                    # The response was lost. The object existed right before, so if it is gone now, this DELETE removed it.
                    try {
                        $null = Invoke-SmokeGraphRequest -Method GET -Uri $uri -AccessToken $AccessToken
                    } catch {
                        $isGone = Test-GraphResourceNotFound -ErrorRecord $_
                    }
                }
                if ($isGone) {
                    $report.deleted.Add($record)
                } else {
                    $record['reason'] = $deleteError.Exception.Message
                    $report.failed.Add($record)
                }
            }
        }
    }
}

$findings = $report.refused.Count + $report.failed.Count + $report.notSmokeNamed.Count
if ($ExpectEmpty) {
    $findings += $report.deleted.Count
}
$report['findings'] = $findings
Write-SmokeJson -Path $OutFile -InputObject $report

Write-Host "Sweep ($($tags -join ', ')): $($report.deleted.Count) deleted, $($report.wouldDelete.Count) would be deleted, $($report.refused.Count) refused, $($report.failed.Count) failed, $($report.notSmokeNamed.Count) recorded ids not smoke-named."
foreach ($list in 'refused', 'failed', 'notSmokeNamed') {
    foreach ($record in $report[$list]) {
        Write-Host "::error title=Sweep $list::$($record.collection)/$($record.id) '$($record.name)': $($record['reason'])"
    }
}
if ($ExpectEmpty -and $report.deleted.Count -gt 0) {
    Write-Host "::error title=Sweep::The tool delete left $($report.deleted.Count) objects that the sweeper removed."
}
if ($findings -gt 0) {
    exit 1
}
exit 0
