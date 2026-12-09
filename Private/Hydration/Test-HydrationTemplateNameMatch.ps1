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

    # Exact match only: callers build the set with OrdinalIgnoreCase, so the stored
    # name is compared again with -ceq to keep look-alikes out of delete scope.
    $candidateNames = @($Name)
    if ($Name.StartsWith($Prefix, [System.StringComparison]::Ordinal)) {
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
