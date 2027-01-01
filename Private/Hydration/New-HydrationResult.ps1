function New-HydrationResult {
    <#
    .SYNOPSIS
        Creates a standardized result object for hydration operations
    .DESCRIPTION
        Internal helper function for creating consistent result objects across all hydration operations.
        Constructs a [PSCustomObject] tagged with PSTypeName 'IntuneHydrationKit.HydrationResult'
        using a single ordered dictionary with zero dynamic Add-Member mutations.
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
        [ValidateSet('Created', 'Updated', 'Deleted', 'Skipped', 'WouldCreate', 'WouldUpdate', 'WouldDelete', 'Failed')]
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

    # Inline rather than a helper: tests dot-source this file alone.
    $templateFile = $TemplatePath
    if (-not $templateFile -and $Path -and [System.IO.Path]::IsPathRooted($Path)) {
        $templateFile = $Path
    }
    $normalizedTemplatePath = $null
    $isRootedTemplate = $templateFile -and [System.IO.Path]::IsPathRooted($templateFile)
    if ($isRootedTemplate -and $script:TemplatesPath -and [System.IO.Path]::IsPathRooted($script:TemplatesPath)) {
        $candidateRelative = [System.IO.Path]::GetRelativePath($script:TemplatesPath, $templateFile)
        if (-not [System.IO.Path]::IsPathRooted($candidateRelative) -and -not $candidateRelative.StartsWith('.')) {
            $normalizedTemplatePath = $candidateRelative.Replace('\', '/')
        }
    } elseif ($templateFile -and -not $isRootedTemplate) {
        $normalizedTemplatePath = $templateFile.Replace('\', '/')
    }

    $properties = [ordered]@{
        PSTypeName = 'IntuneHydrationKit.HydrationResult'
        Name       = $Name
        Action     = $Action
        Status     = $Status
        Timestamp  = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    }

    $optionalProperties = [ordered]@{
        Path         = $Path
        Type         = $Type
        Id           = $Id
        Platform     = $Platform
        State        = $State
        HttpStatus   = $HttpStatus
        ErrorCode    = $ErrorCode
        TemplatePath = $normalizedTemplatePath
        ImportKey    = $ImportKey
    }

    foreach ($entry in $optionalProperties.GetEnumerator()) {
        if ($entry.Value) {
            $properties[$entry.Key] = $entry.Value
        }
    }

    if ($Attempts -gt 0) {
        $properties['Attempts'] = $Attempts
    }

    $result = [PSCustomObject]$properties
    if ($Action) {
        $result.PSObject.TypeNames.Insert(0, "IntuneHydrationKit.HydrationResult.$Action")
    }
    return $result
}
