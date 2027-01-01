function Select-HydrationExistingMatch {
    <#
    .SYNOPSIS
        Selects the existing Graph object that matches a template name.
    .DESCRIPTION
        Canonical implementation of the dual-lookup match policy: candidates are
        matched on the prefixed name or the legacy unprefixed name. A run with a
        custom import prefix (strict mode) accepts the prefixed name only with
        ordinal comparison; non-strict mode preserves PowerShell -eq matching.
        When -PreferTagged is set, a candidate carrying the hydration kit marker
        wins over any untagged match. Returns $null when nothing matches, or a
        typed IntuneHydrationKit.LookupResult union when -AsLookupResult is specified.
    .PARAMETER Candidates
        Objects returned from a Graph list/filter call.
    .PARAMETER Name
        Preferred (prefixed) display name.
    .PARAMETER LegacyName
        Optional legacy unprefixed name accepted as a match, except in strict prefix mode.
    .PARAMETER NameProperty
        Property holding the object name. Defaults to displayName.
    .PARAMETER PreferTagged
        Prefer candidates tagged with the hydration kit marker.
    .PARAMETER CaseSensitive
        Match names exactly (ordinal, case-sensitive) instead of case-insensitively.
    .PARAMETER RequireTagged
        Return only a candidate tagged with the hydration kit marker; never fall
        back to an untagged match.
    .PARAMETER AsLookupResult
        Return a closed IntuneHydrationKit.LookupResult union (Found or NotFound) instead
        of unwrapping the matched Graph object.
    .OUTPUTS
        psobject or $null
    #>
    [CmdletBinding()]
    [OutputType([psobject])]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Candidates = @(),

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$LegacyName,

        [Parameter()]
        [string]$NameProperty = 'displayName',

        [Parameter()]
        [switch]$PreferTagged,

        [Parameter()]
        [switch]$CaseSensitive,

        [Parameter()]
        [switch]$RequireTagged,

        [Parameter()]
        [switch]$AsLookupResult
    )

    $strictMode = $script:StrictImportPrefix -eq $true
    $acceptLegacy = -not $strictMode -and -not [string]::IsNullOrWhiteSpace($LegacyName) -and $LegacyName -ne $Name
    $nameEquals = ($CaseSensitive -or $strictMode) ? {
        param([string]$Left, [string]$Right)
        [string]::Equals($Left, $Right, [System.StringComparison]::Ordinal)
    } : {
        param([string]$Left, [string]$Right)
        $Left -eq $Right
    }

    $nameMatches = @($Candidates | Where-Object {
            $candidateName = [string]$_.$NameProperty
            (& $nameEquals $candidateName $Name) -or ($acceptLegacy -and (& $nameEquals $candidateName $LegacyName))
        })

    $selected = $null
    if ($PreferTagged -or $RequireTagged) {
        $selected = $nameMatches |
            Where-Object { Test-HydrationKitObject -Description $_.description -ObjectName ([string]$_.$NameProperty) } |
            Select-Object -First 1
    }
    if ($null -eq $selected -and -not $RequireTagged) {
        $selected = $nameMatches | Select-Object -First 1
    }

    $lookupResult = New-HydrationLookupResult -Kind NotFound -QueriedName $Name
    if ($null -ne $selected) {
        $matchedName = [string]$selected.$NameProperty
        $matchType = 'LegacyUnprefixed'
        if ([string]::Equals($matchedName, $Name, [System.StringComparison]::Ordinal)) {
            $matchType = 'Exact'
        } elseif ($matchedName -eq $Name) {
            $matchType = 'Normalized'
        }
        $lookupResult = New-HydrationLookupResult -Kind Found -Item $selected -DisplayName $matchedName -MatchType $matchType
    }

    if ($AsLookupResult) {
        return $lookupResult
    }

    # exhaustive: LookupResult
    switch ($lookupResult.Kind) {
        'Found' { return $lookupResult.Item }
        'NotFound' { return $null }
        'Failed' { return $null }
        default { throw "Unsupported LookupResult kind: '$($lookupResult.Kind)'." }
    }
}
