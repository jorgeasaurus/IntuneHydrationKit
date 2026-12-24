function Get-HydrationGroupLookupUri {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$GroupDefinition
    )

    $safePrefixedName = $GroupDefinition.displayName -replace "'", "''"
    $safeOriginalName = $GroupDefinition._OriginalDisplayName -replace "'", "''"

    $filter = if ($script:StrictImportPrefix -ne $true -and $safePrefixedName -ne $safeOriginalName) {
        "displayName eq '$safePrefixedName' or displayName eq '$safeOriginalName'"
    } else {
        "displayName eq '$safePrefixedName'"
    }

    $encodedFilter = [System.Uri]::EscapeDataString($filter)
    return "/groups?`$filter=$encodedFilter&`$select=id,displayName,description"
}
