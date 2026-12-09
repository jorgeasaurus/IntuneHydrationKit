function New-HydrationResult {
    <#
    .SYNOPSIS
        Creates a standardized result object for hydration operations
    .DESCRIPTION
        Internal helper function for creating consistent result objects across all hydration operations
    .PARAMETER HttpStatus
        HTTP status of the failed Graph response.
    .PARAMETER ErrorCode
        Top-level error.code of the failed Graph response.
    .PARAMETER TemplatePath
        Template file the result maps to: a path relative to the module's Templates folder, or a full path
        under it. The result stores it relative to Templates with '/' separators. Without it, a full Path
        under Templates is used. A full path outside Templates gives no TemplatePath.
    .PARAMETER ImportKey
        Settings import key of the step that produced the result, for example conditionalAccess.
    .PARAMETER Attempts
        Number of apps created for a Win32 import, the last one included. Omitted when 0.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [string]$Name,

        [Parameter()]
        [string]$Path,

        [Parameter()]
        [string]$Type,

        [Parameter()]
        [string]$Action,

        [Parameter()]
        [Alias('Details')]
        [string]$Status,

        [Parameter()]
        [string]$Id,

        [Parameter()]
        [string]$Platform,

        [Parameter()]
        [string]$State,

        [Parameter()]
        [int]$HttpStatus,

        [Parameter()]
        [string]$ErrorCode,

        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [string]$ImportKey,

        [Parameter()]
        [int]$Attempts
    )
    $result = [PSCustomObject]@{
        Name      = $Name
        Action    = $Action
        Status    = $Status
        Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    }
    if ($Path) { $result | Add-Member -NotePropertyName 'Path' -NotePropertyValue $Path }
    if ($Type) { $result | Add-Member -NotePropertyName 'Type' -NotePropertyValue $Type }
    if ($Id) { $result | Add-Member -NotePropertyName 'Id' -NotePropertyValue $Id }
    if ($Platform) { $result | Add-Member -NotePropertyName 'Platform' -NotePropertyValue $Platform }
    if ($State) { $result | Add-Member -NotePropertyName 'State' -NotePropertyValue $State }
    if ($HttpStatus) { $result | Add-Member -NotePropertyName 'HttpStatus' -NotePropertyValue $HttpStatus }
    if ($ErrorCode) { $result | Add-Member -NotePropertyName 'ErrorCode' -NotePropertyValue $ErrorCode }

    # Inline rather than a helper: tests dot-source this file alone.
    $templateFile = if ($TemplatePath) { $TemplatePath } elseif ($Path -and [System.IO.Path]::IsPathRooted($Path)) { $Path }
    if ($templateFile -and [System.IO.Path]::IsPathRooted($templateFile)) {
        $relativePath = if ($script:TemplatesPath -and [System.IO.Path]::IsPathRooted($script:TemplatesPath)) {
            [System.IO.Path]::GetRelativePath($script:TemplatesPath, $templateFile)
        }
        $templateFile = if ($relativePath -and -not [System.IO.Path]::IsPathRooted($relativePath) -and -not $relativePath.StartsWith('.')) { $relativePath }
    }
    if ($templateFile) { $result | Add-Member -NotePropertyName 'TemplatePath' -NotePropertyValue $templateFile.Replace('\', '/') }
    if ($ImportKey) { $result | Add-Member -NotePropertyName 'ImportKey' -NotePropertyValue $ImportKey }
    if ($Attempts -gt 0) { $result | Add-Member -NotePropertyName 'Attempts' -NotePropertyValue $Attempts }
    return $result
}
