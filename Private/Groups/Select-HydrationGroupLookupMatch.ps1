function Select-HydrationGroupLookupMatch {
    [CmdletBinding()]
    param(
        [Parameter()]
        [object]$LookupResult,

        [Parameter(Mandatory)]
        [object]$GroupDefinition,

        [Parameter()]
        [switch]$PreferHydrationMarker,

        [Parameter()]
        [switch]$CaseSensitive,

        [Parameter()]
        [switch]$RequireTagged,

        [Parameter()]
        [switch]$PrefixedNameOnly
    )

    $legacyName = if ($PrefixedNameOnly) { $null } else { $GroupDefinition._OriginalDisplayName }

    return Select-HydrationExistingMatch `
        -Candidates $LookupResult.value `
        -Name $GroupDefinition.displayName `
        -LegacyName $legacyName `
        -PreferTagged:$PreferHydrationMarker `
        -CaseSensitive:$CaseSensitive `
        -RequireTagged:$RequireTagged
}
