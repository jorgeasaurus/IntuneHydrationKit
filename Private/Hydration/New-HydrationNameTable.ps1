function New-HydrationNameTable {
    <#
    .SYNOPSIS
        Returns an empty hashtable for existing objects keyed by name.
    .DESCRIPTION
        A run with a custom import prefix (strict mode) keys names exactly, so an object whose name
        differs from the run's own only in case never stands in for it on create or delete. Every other
        run gets the case-insensitive @{} the imports always used.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseLiteralInitializerForHashtable', '', Justification = 'A strict run needs a case-sensitive table, which @{} cannot be')]
    param()

    if ($script:StrictImportPrefix -eq $true) {
        return [hashtable]::new([System.StringComparer]::Ordinal)
    }

    return @{}
}
