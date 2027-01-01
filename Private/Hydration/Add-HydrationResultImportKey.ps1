function Add-HydrationResultImportKey {
    <#
    .SYNOPSIS
        Stamps the settings import key of a step on its results and passes every input through.
    .DESCRIPTION
        A result that already has an ImportKey keeps it. Inputs that are not result objects pass
        through unchanged, in the same order. Reconstructs stamped PSCustomObjects via an ordered
        dictionary while preserving IntuneHydrationKit PSTypeNames so no dynamic Add-Member mutation occurs.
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
            $properties = [ordered]@{}
            foreach ($prop in $InputObject.PSObject.Properties) {
                $properties[$prop.Name] = $prop.Value
            }
            $properties['ImportKey'] = $ImportKey
            $stamped = [PSCustomObject]$properties
            $customTypes = @($InputObject.PSObject.TypeNames | Where-Object { $_ -like 'IntuneHydrationKit.*' })
            for ($idx = $customTypes.Count - 1; $idx -ge 0; $idx--) {
                $stamped.PSObject.TypeNames.Insert(0, $customTypes[$idx])
            }
            return $stamped
        }

        return $InputObject
    }
}
