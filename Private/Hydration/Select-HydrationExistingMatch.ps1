function Select-HydrationExistingMatch {
    <#
    .SYNOPSIS
        Selects the existing Graph object that matches a template name.
    .DESCRIPTION
        Canonical implementation of the dual-lookup match policy: candidates are
        matched on the prefixed name or the legacy unprefixed name. A run with a
        custom import prefix (strict mode) accepts the prefixed name only. When
        -PreferTagged is set, a candidate carrying the hydration kit marker wins
        over any untagged match. Returns $null when nothing matches.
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
        [switch]$RequireTagged
    )

    $strictMode = $script:StrictImportPrefix -eq $true
    $acceptLegacy = -not $strictMode -and -not [string]::IsNullOrWhiteSpace($LegacyName) -and $LegacyName -ne $Name
    $nameMatches = @($Candidates | Where-Object {
            $candidateName = $_.$NameProperty
            if ($CaseSensitive -or $strictMode) {
                $candidateName -ceq $Name -or ($acceptLegacy -and $candidateName -ceq $LegacyName)
            } else {
                $candidateName -eq $Name -or ($acceptLegacy -and $candidateName -eq $LegacyName)
            }
        })

    if ($nameMatches.Count -eq 0) {
        return $null
    }

    if ($PreferTagged -or $RequireTagged) {
        foreach ($candidate in $nameMatches) {
            if (Test-HydrationKitObject -Description $candidate.description -ObjectName $candidate.$NameProperty) {
                return $candidate
            }
        }
    }

    if ($RequireTagged) {
        return $null
    }

    return $nameMatches[0]
}
