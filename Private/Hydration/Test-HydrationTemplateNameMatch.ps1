function Test-HydrationTemplateNameMatch {
    [CmdletBinding()]
    [OutputType([bool])]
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

    # Strict prefix mode: only names that carry the import prefix are ever in scope.
    $hasPrefix = $Name.StartsWith($Prefix, [System.StringComparison]::Ordinal)
    if ($script:StrictImportPrefix -eq $true -and -not $hasPrefix) {
        return $false
    }

    # Exact match only: callers build the set with OrdinalIgnoreCase, so the stored
    # name is compared again with -ceq to keep look-alikes out of delete scope.
    $candidateNames = @($Name)
    if ($hasPrefix) {
        $candidateNames += $Name.Substring($Prefix.Length)
    }

    foreach ($candidateName in $candidateNames) {
        $storedName = $null
        if ($KnownTemplateNames.TryGetValue($candidateName, [ref]$storedName) -and $storedName -ceq $candidateName) {
            return $true
        }
    }

    return $false
}
