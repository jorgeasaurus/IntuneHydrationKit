function New-HydrationLookupResult {
    <#
    .SYNOPSIS
        Creates a closed discriminated union object representing a Graph existing-object lookup outcome.
    .DESCRIPTION
        Returns a [PSCustomObject] tagged with PSTypeName 'IntuneHydrationKit.LookupResult' and
        a variant-specific subtype 'IntuneHydrationKit.LookupResult.<Kind>'. Separating Found,
        NotFound, and Failed eliminates ambiguity between "object absent" and "lookup failed",
        enforcing fail-closed duplicate avoidance.
    .PARAMETER Kind
        Closed discriminator: Found, NotFound, or Failed.
    .PARAMETER Item
        Matched Graph object when Kind is Found.
    .PARAMETER Id
        Object identifier when Kind is Found. Derived from Item.id when omitted.
    .PARAMETER DisplayName
        Matched object display name when Kind is Found. Derived from Item.displayName or Item.name when omitted.
    .PARAMETER MatchType
        How the match succeeded when Kind is Found: Exact, Normalized, or LegacyUnprefixed.
    .PARAMETER QueriedName
        Display name queried when Kind is NotFound or Failed.
    .PARAMETER Message
        Failure reason when Kind is Failed.
    .PARAMETER HttpStatus
        Optional HTTP status code when Kind is Failed.
    .PARAMETER ErrorCode
        Optional Graph error code when Kind is Failed.
    .OUTPUTS
        [PSCustomObject] tagged with IntuneHydrationKit.LookupResult.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Found', 'NotFound', 'Failed')]
        [string]$Kind,

        [Parameter()]
        [AllowNull()]
        [object]$Item = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Id = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$DisplayName = $null,

        [Parameter()]
        [ValidateSet('Exact', 'Normalized', 'LegacyUnprefixed')]
        [string]$MatchType = 'Exact',

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$QueriedName = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message = $null,

        [Parameter()]
        [AllowNull()]
        [Nullable[int]]$HttpStatus = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ErrorCode = $null
    )

    $itemId = $null
    $itemName = $null
    if ($null -ne $Item) {
        $itemId = $Item.id
        $itemName = $Item.displayName ?? $Item.name
    }

    $properties = [ordered]@{
        PSTypeName = 'IntuneHydrationKit.LookupResult'
        Kind       = $Kind
    }

    # exhaustive: LookupResult
    switch ($Kind) {
        'Found' {
            $properties['Item'] = $Item
            $properties['Id'] = if ($Id) { $Id } elseif ($itemId) { [string]$itemId }
            $properties['DisplayName'] = if ($DisplayName) { $DisplayName } elseif ($itemName) { [string]$itemName }
            $properties['MatchType'] = $MatchType
        }
        'NotFound' {
            $properties['QueriedName'] = $QueriedName
        }
        'Failed' {
            $properties['QueriedName'] = $QueriedName
            $properties['Message'] = $Message
            if ($null -ne $HttpStatus) { $properties['HttpStatus'] = [int]$HttpStatus }
            if (-not [string]::IsNullOrWhiteSpace($ErrorCode)) { $properties['ErrorCode'] = $ErrorCode }
        }
    }

    $result = [PSCustomObject]$properties
    $result.PSObject.TypeNames.Insert(0, "IntuneHydrationKit.LookupResult.$Kind")
    return $result
}
