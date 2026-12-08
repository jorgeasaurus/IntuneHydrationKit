function Get-HydrationMobileAppNameVariant {
    <#
    .SYNOPSIS
        Returns all supported Intune Hydration Kit mobile app display-name variants.
    .DESCRIPTION
        Centralizes the current suffix format and legacy raw/prefixed formats used
        for idempotency and template-scoped deletes. A run with a custom import prefix
        (strict mode) returns the current suffixed name only.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$DisplayName
    )

    if ([string]::IsNullOrWhiteSpace($DisplayName)) {
        return @()
    }

    $rawName = $DisplayName.Trim()
    $baseName = Get-HydrationMobileAppBaseName -DisplayName $rawName

    $currentName = Get-HydrationMobileAppDisplayName -DisplayName $baseName
    if ($script:StrictImportPrefix -eq $true) {
        return @($currentName)
    }

    $suffix = Get-HydrationMobileAppNameSuffix
    $legacyPrefixedName = "$($script:ImportPrefix)$baseName"
    $rawNameWithoutSuffix = $rawName
    if ($rawNameWithoutSuffix.EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $rawNameWithoutSuffix = $rawNameWithoutSuffix.Substring(0, $rawNameWithoutSuffix.Length - $suffix.Length).TrimEnd()
    }

    @(
        $currentName
        $rawName
        $legacyPrefixedName
        $baseName
        $rawNameWithoutSuffix
    ) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique
}
