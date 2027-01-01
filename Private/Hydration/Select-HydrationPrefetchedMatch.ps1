function Select-HydrationPrefetchedMatch {
    <#
    .SYNOPSIS
        Looks up an existing prefetched resource by prefixed or legacy unprefixed name.
    .DESCRIPTION
        Implements the canonical dual-lookup rule over a prefetched hashtable produced by
        Get-HydrationExistingResourceMap or New-HydrationNameTable. Checks the prefixed name
        first, then legacy unprefixed names unless strict prefix mode is active. Returns a
        typed IntuneHydrationKit.LookupResult union (Found or NotFound).
    .PARAMETER ExistingMap
        Hashtable mapping existing resource names to prefetched metadata records.
    .PARAMETER PrefixedName
        Canonical prefixed display name for the current run.
    .PARAMETER LegacyNames
        Optional legacy unprefixed candidate names accepted when strict prefix mode is off.
    .PARAMETER RequireTagged
        When set, accepts only records whose IsTagged flag is true.
    .PARAMETER StrictPrefix
        Optional explicit strict-prefix override. Defaults to $script:StrictImportPrefix.
    .OUTPUTS
        PSCustomObject tagged with IntuneHydrationKit.LookupResult.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$ExistingMap,

        [Parameter(Mandatory)]
        [string]$PrefixedName,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$LegacyNames = @(),

        [Parameter()]
        [switch]$RequireTagged,

        [Parameter()]
        [AllowNull()]
        [Nullable[bool]]$StrictPrefix = $null
    )

    function Find-CandidateMatch {
        param(
            [Parameter(Mandatory)]
            [hashtable]$Map,

            [Parameter(Mandatory)]
            [string]$Name,

            [Parameter(Mandatory)]
            [string]$MatchType,

            [Parameter(Mandatory)]
            [bool]$MustBeTagged
        )

        if (-not $Map.ContainsKey($Name)) { return $null }
        $entry = $Map[$Name]
        if ($MustBeTagged -and -not $entry.IsTagged) { return $null }
        return New-HydrationLookupResult -Kind Found -Item $entry -Id ([string]$entry.Id) -DisplayName $Name -MatchType $MatchType
    }

    $isStrict = if ($null -ne $StrictPrefix) { [bool]$StrictPrefix } else { $script:StrictImportPrefix -eq $true }
    $exactMatch = Find-CandidateMatch -Map $ExistingMap -Name $PrefixedName -MatchType 'Exact' -MustBeTagged:$RequireTagged
    if ($null -ne $exactMatch) { return $exactMatch }

    if ($isStrict) {
        return New-HydrationLookupResult -Kind NotFound -QueriedName $PrefixedName
    }

    foreach ($legacyName in $LegacyNames) {
        if ([string]::IsNullOrWhiteSpace($legacyName) -or $legacyName -eq $PrefixedName) { continue }
        $legacyMatch = Find-CandidateMatch -Map $ExistingMap -Name $legacyName -MatchType 'LegacyUnprefixed' -MustBeTagged:$RequireTagged
        if ($null -ne $legacyMatch) { return $legacyMatch }
    }

    return New-HydrationLookupResult -Kind NotFound -QueriedName $PrefixedName
}
