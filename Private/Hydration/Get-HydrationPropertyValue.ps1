function Get-HydrationPropertyValue {
    <#
    .SYNOPSIS
        Safely reads a named property from a hashtable, ordered dictionary, or PSObject.
    .DESCRIPTION
        Returns the property value when present on either an IDictionary or a PSObject,
        or DefaultValue when absent or null. Avoids PowerShell 7.1+ null-conditional operators
        and repetitive dictionary/PSObject branching.
    .PARAMETER InputObject
        Source dictionary or PSObject.
    .PARAMETER PropertyName
        Name of the property or dictionary key to read.
    .PARAMETER DefaultValue
        Value returned when InputObject is null or the property is missing.
    .OUTPUTS
        object
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter()]
        [AllowNull()]
        [object]$DefaultValue = $null
    )

    if ($null -eq $InputObject) {
        return $DefaultValue
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($PropertyName)) {
            return $InputObject[$PropertyName]
        }
        return $DefaultValue
    }

    $prop = $InputObject.PSObject.Properties[$PropertyName]
    if ($null -ne $prop) {
        return $prop.Value
    }

    return $DefaultValue
}
