function ConvertTo-HydrationOrderedHashtable {
    <#
    .SYNOPSIS
        Converts a PSObject or dictionary's top-level properties into an OrderedDictionary.
    .DESCRIPTION
        Produces a shallow mutable OrderedDictionary from a Graph template PSObject or dictionary
        so callers can set or add Graph payload keys (such as name, notes, or roleScopeTagIds)
        without mutating objects via Add-Member.
    .PARAMETER InputObject
        Source PSObject or IDictionary to convert.
    .OUTPUTS
        System.Collections.Specialized.OrderedDictionary
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [object]$InputObject
    )

    $result = [ordered]@{}
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) {
            $result[$key] = $InputObject[$key]
        }
        return $result
    }

    foreach ($prop in $InputObject.PSObject.Properties) {
        if ($prop.MemberType -eq 'NoteProperty') {
            $result[$prop.Name] = $prop.Value
        }
    }

    return $result
}
