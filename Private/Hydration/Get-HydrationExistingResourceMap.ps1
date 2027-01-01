function Get-HydrationExistingResourceMap {
    <#
    .SYNOPSIS
        Prefetches existing Graph resources into a deduplicated list and lookup map.
    .DESCRIPTION
        Queries one or more Graph list endpoints via Get-GraphPagedResults, tracks marker ownership
        via Test-HydrationKitObject, upgrades duplicate name entries to prefer kit-tagged records,
        and records endpoint list failures for fail-closed handling.
    .PARAMETER Endpoints
        Array of endpoint hashtables containing Uri and Endpoint, plus optional NameField
        ('displayName', 'name', or 'auto'), MarkerField ('description', 'notes', or 'none'),
        and IncludeState ($true/$false).
    .PARAMETER ResourceLabel
        Human-readable resource label used in warning messages when listing fails.
    .OUTPUTS
        PSCustomObject with Lookup, LookupByEndpoint, Items, FailedEndpoints, and FailedErrors.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [hashtable[]]$Endpoints,

        [Parameter()]
        [string]$ResourceLabel = 'resources'
    )

    function Resolve-PrefetchedItemName {
        param(
            [Parameter(Mandatory)]
            [object]$Item,

            [Parameter(Mandatory)]
            [string]$NameField
        )

        if ($NameField -eq 'name' -and $Item.name) { return [string]$Item.name }
        if ($Item.displayName) { return [string]$Item.displayName }
        if ($Item.name) { return [string]$Item.name }
        return $null
    }

    function Test-PrefetchedItemTagged {
        param(
            [Parameter(Mandatory)]
            [object]$Item,

            [Parameter(Mandatory)]
            [string]$MarkerField
        )

        if ($MarkerField -eq 'description') { return [bool](Test-HydrationKitObject -Description $Item.description) }
        if ($MarkerField -eq 'notes') { return [bool](Test-HydrationKitObject -Notes $Item.notes) }
        return $false
    }

    function Set-PreferredNameEntry {
        param(
            [Parameter(Mandatory)][hashtable]$Table,
            [Parameter(Mandatory)][string]$Key,
            [Parameter(Mandatory)][hashtable]$Record
        )

        if (-not $Table.ContainsKey($Key) -or ($Record.IsTagged -and -not $Table[$Key].IsTagged)) {
            $Table[$Key] = $Record
        }
    }

    function Add-PrefetchedPageItem {
        param(
            [Parameter()][AllowNull()][AllowEmptyCollection()][object[]]$PageItems,
            [Parameter(Mandatory)][hashtable]$Context
        )

        foreach ($item in @($PageItems)) {
            if ($null -eq $item) { continue }
            $itemName = Resolve-PrefetchedItemName -Item $item -NameField $Context.NameField
            if ([string]::IsNullOrWhiteSpace($itemName)) { continue }

            $isTagged = Test-PrefetchedItemTagged -Item $item -MarkerField $Context.MarkerField
            $record = @{
                Name = $itemName; Id = $item.id; Description = $item.description
                Notes = $item.notes; Endpoint = $Context.Endpoint; IsTagged = $isTagged
            }
            if ($Context.IncludeState) { $record['State'] = $item.state }

            $itemId = [string]$item.id
            if ([string]::IsNullOrWhiteSpace($itemId) -or $Context.SeenIds.Add($itemId)) { $Context.ItemList.Add($record) }
            Set-PreferredNameEntry -Table $Context.Lookup -Key $itemName -Record $record
            Set-PreferredNameEntry -Table $Context.EndpointLookup -Key $itemName -Record $record
        }
    }

    $lookup = New-HydrationNameTable
    $lookupByEndpoint = @{}
    $itemList = [System.Collections.Generic.List[object]]::new()
    $seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $failedEndpoints = [System.Collections.Generic.List[string]]::new()
    $failedErrors = @{}

    foreach ($endpointConfig in $Endpoints) {
        $uri = [string]$endpointConfig['Uri']
        $rawEndpoint = [string](Get-HydrationPropertyValue -InputObject $endpointConfig -PropertyName 'Endpoint' -DefaultValue '')
        $endpoint = if (-not [string]::IsNullOrWhiteSpace($rawEndpoint)) { $rawEndpoint } else { ($uri -split '\?', 2)[0] }
        $endpointLookup = New-HydrationNameTable
        $lookupByEndpoint[$endpoint] = $endpointLookup

        $context = @{
            Endpoint       = $endpoint
            NameField      = [string](Get-HydrationPropertyValue -InputObject $endpointConfig -PropertyName 'NameField' -DefaultValue 'auto')
            MarkerField    = [string](Get-HydrationPropertyValue -InputObject $endpointConfig -PropertyName 'MarkerField' -DefaultValue 'description')
            IncludeState   = [bool](Get-HydrationPropertyValue -InputObject $endpointConfig -PropertyName 'IncludeState' -DefaultValue $false)
            Lookup         = $lookup
            EndpointLookup = $endpointLookup
            ItemList       = $itemList
            SeenIds        = $seenIds
        }

        try {
            Get-GraphPagedResults -Uri $uri -ProcessItems {
                param($items)
                Add-PrefetchedPageItem -PageItems @($items) -Context $context
            }
        } catch {
            Write-Warning "Could not retrieve existing $ResourceLabel from $endpoint`: $_"
            $failedEndpoints.Add($endpoint)
            $failedErrors[$endpoint] = $_
        }
    }

    return [pscustomobject]@{
        Lookup           = $lookup
        LookupByEndpoint = $lookupByEndpoint
        Items            = @($itemList)
        FailedEndpoints  = @($failedEndpoints)
        FailedErrors     = $failedErrors
    }
}
