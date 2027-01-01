#Requires -Version 7.0

<#
.SYNOPSIS
    Reads every collection the tools can write to and writes the inventory file (smoke-inventory.v1).
.DESCRIPTION
    GET requests only. For each collection of Get-SmokeCollection it records, per object: id, name, the
    last-change timestamp where the type has one (lastModifiedDateTime, modifiedDateTime for Conditional
    Access), state for Conditional Access, committedContentVersion and size for mobile apps. It also records
    the skuPartNumber of each subscribed SKU.

    A collection that needs a licence (Get-SmokeCollection's Licence) and answers 400, 403 or 404 is recorded
    as not readable, with its HTTP status and no objects, so Compare-SmokeInventory.ps1 can tell it apart from
    an empty one. Any other failure (401, throttling or a server error after the retries, a 403 on a
    collection that needs no licence) is not a state the run can prove anything about: the script reads the
    other collections, then throws and writes no file.

    When -ConfirmTag is provided, each listed object whose name matches one of the smoke tags is confirmed
    with a point GET by id. An entry whose point GET reports gone (404 or 400 ResourceNotFound via
    Test-GraphResourceNotFound) is omitted as a stale list entry and logged. Any other point GET failure
    causes the inventory to fail without writing OutFile.

    The file holds the names of tenant objects. Keep it out of artifacts; upload only the diff.
.PARAMETER AccessToken
    Graph token (SecureString).
.PARAMETER OutFile
    Path of the inventory file.
.PARAMETER ConfirmTag
    Optional smoke tags or prefixes, for example '[smokeps]', '[smokeweb]'. Listed objects matching one of
    these tags are confirmed with a point GET so stale deleted list entries are omitted.
.PARAMETER GraphBaseUri
    Graph host, https://graph.microsoft.com by default.
.EXAMPLE
    ./scripts/smoke/Get-SmokeInventory.ps1 -AccessToken $token -ConfirmTag '[smokeps]', '[smokeweb]' -OutFile "$env:RUNNER_TEMP/inventory-before.json"
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [securestring]$AccessToken,

    [Parameter(Mandatory)]
    [string]$OutFile,

    [Parameter()]
    [string[]]$ConfirmTag,

    [Parameter()]
    [string]$GraphBaseUri = 'https://graph.microsoft.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeTenant.psm1')

$confirmTags = @(if ($PSBoundParameters.ContainsKey('ConfirmTag')) {
        $ConfirmTag | ForEach-Object { Get-SmokeTag -Prefix $_ }
    })

$collections = [ordered]@{}
$failures = [System.Collections.Generic.List[string]]::new()
foreach ($collection in (Get-SmokeCollection)) {
    $entry = [ordered]@{ readable = $true; status = $null; objects = @() }
    try {
        $entry.objects = @(foreach ($object in (Get-SmokeGraphList -Uri "$GraphBaseUri/beta/$($collection.Path)" -AccessToken $AccessToken)) {
                $record = [ordered]@{
                    id   = "$(Get-SmokeProperty -InputObject $object -Name 'id')"
                    name = "$(Get-SmokeProperty -InputObject $object -Name $collection.Name)"
                }
                if ($collection.Modified) {
                    $modified = Get-SmokeProperty -InputObject $object -Name $collection.Modified
                    $record['modified'] = if ($modified -is [datetime]) { $modified.ToUniversalTime().ToString('o') } else { "$modified" }
                }
                foreach ($property in $collection.Extra) {
                    $value = Get-SmokeProperty -InputObject $object -Name $property
                    $record[$property] = if ($null -eq $value) { $null } else { "$value" }
                }
                if ($confirmTags.Count -gt 0 -and (Test-SmokeOwnedName -Name $record.name -Tag $confirmTags)) {
                    try {
                        $null = Invoke-SmokeGraphRequest -Method GET -Uri "$GraphBaseUri/beta/$($collection.Path)/$($record.id)" -AccessToken $AccessToken
                    } catch {
                        $status = Get-SmokeHttpStatus -ErrorRecord $_
                        if (Test-GraphResourceNotFound -ErrorRecord $_) {
                            Write-Host "Inventory: omitting stale list entry $($collection.Path)/$($record.id) '$($record.name)' (HTTP $status)."
                            continue
                        }
                        $failures.Add("$($collection.Path)/$($record.id): $(if ($status) { "HTTP $status. " })$($_.Exception.Message)")
                        continue
                    }
                }
                $record
            })
    } catch {
        $status = Get-SmokeHttpStatus -ErrorRecord $_
        if (-not (Test-SmokeCollectionUnavailable -Collection $collection -Status $status)) {
            $failures.Add("$($collection.Path): $(if ($status) { "HTTP $status. " })$($_.Exception.Message)")
            continue
        }
        Write-Warning "Cannot read $($collection.Path): HTTP $status. It needs $($collection.Licence), so it is recorded as not readable."
        $entry.readable = $false
        $entry.status = $status
    }
    $collections[$collection.Path] = $entry
}
if ($failures.Count -gt 0) {
    throw "The inventory is incomplete, so it was not written:`n$($failures -join "`n")"
}

$skus = @(try {
        @(Get-SmokeGraphList -Uri "$GraphBaseUri/v1.0/subscribedSkus?`$select=skuPartNumber" -AccessToken $AccessToken) |
            ForEach-Object { "$(Get-SmokeProperty -InputObject $_ -Name 'skuPartNumber')" } | Sort-Object -Unique
    } catch {
        Write-Warning "Cannot read subscribedSkus: $($_.Exception.Message)"
    })

Write-SmokeJson -Path $OutFile -InputObject ([ordered]@{
        schema      = 'smoke-inventory.v1'
        takenAt     = (Get-Date).ToUniversalTime().ToString('o')
        skus        = $skus
        collections = $collections
    })
$total = ($collections.Values | ForEach-Object { $_.objects.Count } | Measure-Object -Sum).Sum
Write-Host "Inventory: $total objects in $($collections.Count) collections."
