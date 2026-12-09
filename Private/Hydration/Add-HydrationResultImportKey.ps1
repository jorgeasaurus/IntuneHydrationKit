function Add-HydrationResultImportKey {
    <#
    .SYNOPSIS
        Stamps the settings import key of a step on its results and passes every input through.
    .DESCRIPTION
        A result that already has an ImportKey keeps it. Inputs that are not result objects pass
        through unchanged, in the same order.
    .PARAMETER InputObject
        Results of one orchestration step.
    .PARAMETER ImportKey
        Settings import key of the step, for example conditionalAccess.
    .EXAMPLE
        Import-IntuneConditionalAccessPolicy | Add-HydrationResultImportKey -ImportKey 'conditionalAccess'
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$ImportKey
    )

    process {
        if ($InputObject -is [System.Management.Automation.PSCustomObject] -and -not $InputObject.PSObject.Properties['ImportKey']) {
            $InputObject | Add-Member -NotePropertyName 'ImportKey' -NotePropertyValue $ImportKey
        }

        $InputObject
    }
}
