function Test-HydrationMobileAppNameInSet {
    <#
    .SYNOPSIS
        Checks whether any supported hydration mobile app name variant exists in a name set.
    .DESCRIPTION
        A run with a custom import prefix (strict mode) checks the exact name, case included, even
        when the set ignores case: a bare or differently tagged app name, or 'X - [SMOKEPS]' for
        '[smokeps] ', never matches the run's 'X - <tag>' names.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$DisplayName,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.HashSet[string]]$NameSet
    )

    if ($script:StrictImportPrefix -eq $true) {
        $storedName = $null
        return $NameSet.TryGetValue($DisplayName, [ref]$storedName) -and $storedName -ceq $DisplayName
    }

    foreach ($nameVariant in Get-HydrationMobileAppNameVariant -DisplayName $DisplayName) {
        if ($NameSet.Contains($nameVariant)) {
            return $true
        }
    }

    return $false
}
