function Get-HydrationMobileAppBaseName {
    <#
    .SYNOPSIS
        Returns the raw app name used to derive hydration mobile app display names.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$DisplayName
    )

    if ([string]::IsNullOrWhiteSpace($DisplayName)) {
        return $DisplayName
    }

    $suffix = Get-HydrationMobileAppNameSuffix
    $prefix = [string]$script:ImportPrefix
    if ([string]::IsNullOrWhiteSpace($prefix)) {
        $prefix = '[IHD] '
    }

    $baseName = $DisplayName.Trim()
    if ($baseName.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $baseName = $baseName.Substring($prefix.Length).TrimStart()
    }

    if ($baseName.EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $baseName = $baseName.Substring(0, $baseName.Length - $suffix.Length).TrimEnd()
    }

    if ([string]::IsNullOrWhiteSpace($baseName)) {
        return $DisplayName
    }

    return $baseName
}

# Lives in this file, not its own: tests that dot-source the mobile app name helpers file by file
# already load this one.
function Get-HydrationMobileAppNameSuffix {
    <#
    .SYNOPSIS
        Returns the suffix of hydration mobile app names, ' - <tag>'.
    .DESCRIPTION
        The tag is the import prefix trimmed, so the default prefix '[IHD] ' gives ' - [IHD]'
        and '[smoke-ps] ' gives ' - [smoke-ps]'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $prefix = [string]$script:ImportPrefix
    if ([string]::IsNullOrWhiteSpace($prefix)) {
        $prefix = '[IHD] '
    }

    return " - $($prefix.Trim())"
}
