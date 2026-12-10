function Get-HydrationImportPrefix {
    <#
    .SYNOPSIS
        Returns the active resource naming prefix for the current run.
    .DESCRIPTION
        Returns $script:ImportPrefix when set (including an explicit empty string),
        or '[IHD] ' when $script:ImportPrefix is unset ($null).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($null -eq $script:ImportPrefix) {
        return '[IHD] '
    }

    return [string]$script:ImportPrefix
}
