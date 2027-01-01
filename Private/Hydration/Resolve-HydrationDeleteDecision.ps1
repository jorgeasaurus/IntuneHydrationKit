function Resolve-HydrationDeleteDecision {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$Description,

        [Parameter()]
        [string]$Notes,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames,

        # For types without a marker field. The name is the only proof of ownership, so it must
        # carry the import prefix: a bare template name may belong to an admin's own object.
        [Parameter()]
        [switch]$NameOnly,

        [Parameter()]
        [AllowEmptyString()]
        [string]$NamePrefix,

        [Parameter()]
        [switch]$MobileAppName,

        [Parameter()]
        [switch]$RequireOwnership,

        [Parameter()]
        [bool]$IsOwned = $true,

        [Parameter()]
        [string]$OwnershipFailureMessage = 'not created by Intune Hydration Kit'
    )

    if ((${KnownTemplateNames}?.Count ?? 0) -eq 0) {
        return New-HydrationDeleteDecision -Kind Skip -Reason TemplateNameSetMissing -Message 'template names are required for safe deletion' -MatchesTemplateName $false
    }

    $matchesTemplateName = $MobileAppName ? (Test-HydrationMobileAppNameInSet -DisplayName $Name -NameSet $KnownTemplateNames) : (Test-HydrationTemplateNameMatch -Name $Name -KnownTemplateNames $KnownTemplateNames)
    if (-not $matchesTemplateName) {
        return New-HydrationDeleteDecision -Kind Skip -Reason TemplateNameNotInScope -Message 'not in current template set' -MatchesTemplateName $false
    }

    if ($NameOnly) {
        $effectivePrefix = $PSBoundParameters.ContainsKey('NamePrefix') ? $NamePrefix : (Get-HydrationImportPrefix)
        $hasValidPrefix = -not [string]::IsNullOrEmpty($effectivePrefix) -and $Name.StartsWith($effectivePrefix, [System.StringComparison]::Ordinal)
        return $hasValidPrefix ? (New-HydrationDeleteDecision -Kind Delete) : (New-HydrationDeleteDecision -Kind Skip -Reason ImportPrefixMissing -Message 'name does not carry the import prefix' -MatchesTemplateName $true)
    }

    if ($RequireOwnership) {
        return $IsOwned ? (New-HydrationDeleteDecision -Kind Delete) : (New-HydrationDeleteDecision -Kind Skip -Reason NotHydrationKitObject -Message $OwnershipFailureMessage -MatchesTemplateName $true)
    }

    if ([string]::IsNullOrWhiteSpace($Description) -and [string]::IsNullOrWhiteSpace($Notes)) {
        return New-HydrationDeleteDecision -Kind NeedsMarkerVerification
    }

    $isHydrationObject = Test-HydrationKitObject -Description $Description -Notes $Notes -ObjectName $Name
    return $isHydrationObject ? (New-HydrationDeleteDecision -Kind Delete) : (New-HydrationDeleteDecision -Kind Skip -Reason NotHydrationKitObject -Message $OwnershipFailureMessage -MatchesTemplateName $true)
}
