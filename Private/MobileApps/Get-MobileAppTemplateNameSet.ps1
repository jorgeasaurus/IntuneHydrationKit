function Get-MobileAppTemplateNameSet {
    <#
    .SYNOPSIS
        Builds a HashSet of display names from mobile app template files or parsed template objects.
    .DESCRIPTION
        Reads each template file or parsed template object, extracts displayName, and returns a
        case-insensitive HashSet containing the current suffixed name plus
        supported raw and legacy-prefixed variants. Used for idempotency and
        template-scoped deletes.
    .PARAMETER TemplateFiles
        Array of FileInfo objects representing the template files to read.
    .PARAMETER Templates
        Array of parsed template objects with a displayName property.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Files')]
    [OutputType([System.Collections.Generic.HashSet[string]])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Files')]
        [System.IO.FileInfo[]]$TemplateFiles,

        [Parameter(Mandatory, ParameterSetName = 'Templates')]
        [psobject[]]$Templates
    )

    $displayNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if ($PSCmdlet.ParameterSetName -eq 'Templates') {
        foreach ($template in $Templates) {
            if ($template -and -not [string]::IsNullOrWhiteSpace($template.displayName)) {
                foreach ($nameVariant in Get-HydrationMobileAppNameVariant -DisplayName ([string]$template.displayName)) {
                    [void]$displayNames.Add($nameVariant)
                }
            }
        }
        return , $displayNames
    }

    foreach ($templateFile in $TemplateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
            if (-not [string]::IsNullOrWhiteSpace($template.displayName)) {
                $templateDisplayName = [string]$template.displayName
                foreach ($nameVariant in Get-HydrationMobileAppNameVariant -DisplayName $templateDisplayName) {
                    [void]$displayNames.Add($nameVariant)
                }
            }
        } catch {
            Write-Verbose "Skipping template display-name lookup for '$($templateFile.FullName)': $($_.Exception.Message)"
        }
    }

    return , $displayNames
}
