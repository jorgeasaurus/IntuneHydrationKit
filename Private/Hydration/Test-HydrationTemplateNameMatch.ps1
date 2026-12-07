function Test-HydrationTemplateNameMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames,

        [Parameter()]
        [string]$Prefix = $(if ([string]::IsNullOrEmpty($script:ImportPrefix)) { '[IHD] ' } else { $script:ImportPrefix })
    )

    if (-not $KnownTemplateNames -or $KnownTemplateNames.Count -eq 0) {
        return $false
    }

    if ($script:StrictImportPrefix -eq $true) {
        if (-not $Name.StartsWith($Prefix, [System.StringComparison]::Ordinal)) {
            return $false
        }
        return $KnownTemplateNames.Contains($Name) -or $KnownTemplateNames.Contains($Name.Substring($Prefix.Length))
    }

    $escapedPrefix = [regex]::Escape($Prefix)
    $unprefixedName = $Name -replace "^$escapedPrefix", ''

    return $KnownTemplateNames.Contains($Name) -or $KnownTemplateNames.Contains($unprefixedName)
}
