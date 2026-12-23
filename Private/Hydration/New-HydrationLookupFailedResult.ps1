function New-HydrationLookupFailedResult {
    <#
    .SYNOPSIS
        Returns the Failed result for an item whose existing objects could not be read.
    .DESCRIPTION
        A failed list or lookup says nothing about whether the object exists. Creating it anyway would
        duplicate everything a previous run imported, so the item fails and a rerun picks it up.
    .PARAMETER Name
        Display name of the item that was not created.
    .PARAMETER Path
        Full path of the template file.
    .PARAMETER Type
        Result type of the importer.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Type
    )

    $status = 'Existing objects could not be read; not created to avoid a duplicate'
    Write-HydrationLog -Message "  Failed: $Name - $status" -Level Warning
    return New-HydrationResult -Name $Name -Path $Path -Type $Type -Action 'Failed' -Status $status
}
