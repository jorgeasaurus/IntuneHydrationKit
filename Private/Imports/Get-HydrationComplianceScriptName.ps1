function Get-HydrationComplianceScriptName {
    <#
    .SYNOPSIS
        Returns the display name of the compliance script a custom compliance template uses.
    .DESCRIPTION
        The name is deviceCompliancePolicyScriptDefinition.displayName, or '<prefixed policy name> Script'
        when the definition has none. With the default prefix the definition's name stays bare, as
        today. A custom import prefix (strict mode) prefixes it, so the run never reuses a script it
        did not create.
    .PARAMETER Template
        The compliance policy template, as read from its JSON file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Template
    )

    $definitionName = $Template.deviceCompliancePolicyScriptDefinition.displayName
    if (-not $definitionName) {
        return "$($script:ImportPrefix)$($Template.displayName) Script"
    }

    if ($script:StrictImportPrefix -eq $true) {
        return "$($script:ImportPrefix)$definitionName"
    }

    return [string]$definitionName
}
