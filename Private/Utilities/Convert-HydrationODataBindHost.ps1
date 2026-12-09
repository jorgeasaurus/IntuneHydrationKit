function Convert-HydrationODataBindHost {
    <#
    .SYNOPSIS
        Points commercial Graph hosts in @odata.bind references at the connected cloud's Graph host
    .DESCRIPTION
        Internal helper that walks a Graph request body (PSCustomObject, IDictionary and arrays) and,
        for every property named *@odata.bind whose value is a string or an array of strings, replaces
        a leading https://graph.microsoft.com (followed by '/' or the end of the value, compared
        case-insensitively) with GraphBaseUri. Other hosts, relative references and all other properties
        are left alone. The body is changed in place.
        Without GraphBaseUri the body is not changed and the commercial references are only counted, so a
        caller can skip resolving the Graph environment for a body that carries none.
    .PARAMETER InputObject
        The request body to update. Expected to be a JSON tree (no reference cycles).
    .PARAMETER GraphBaseUri
        Graph endpoint of the connected cloud, for example https://graph.microsoft.us
    .OUTPUTS
        The number of @odata.bind values that start with the commercial Graph host.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object]$InputObject,

        [Parameter()]
        [string]$GraphBaseUri
    )

    $commercialHost = 'https://graph.microsoft.com'
    $replacementHost = $GraphBaseUri.TrimEnd('/')
    $found = [ref]0

    # Returns the rewritten reference, or $null when the value is not a commercial reference or only counting.
    function Get-RewrittenReference {
        param([object]$Value)

        if ($Value -isnot [string] -or
            -not $Value.StartsWith($commercialHost, [System.StringComparison]::OrdinalIgnoreCase) -or
            ($Value.Length -gt $commercialHost.Length -and $Value[$commercialHost.Length] -ne '/')) {
            return $null
        }

        $found.Value++
        if (-not $replacementHost) {
            return $null
        }
        return $replacementHost + $Value.Substring($commercialHost.Length)
    }

    # Returns the new value for a string bind; rewrites the entries of an array bind in place.
    function Update-BindValue {
        param([object]$Value)

        if ($Value -is [System.Collections.IList]) {
            for ($i = 0; $i -lt $Value.Count; $i++) {
                $rewritten = Get-RewrittenReference -Value $Value[$i]
                if ($null -ne $rewritten) {
                    $Value[$i] = $rewritten
                }
            }
            return $null
        }

        return Get-RewrittenReference -Value $Value
    }

    function Update-Node {
        param([object]$Node)

        if ($null -eq $Node -or $Node -is [string] -or $Node -is [System.ValueType]) {
            return
        }

        if ($Node -is [System.Collections.IDictionary]) {
            foreach ($key in @($Node.Keys)) {
                if ([string]$key -like '*@odata.bind') {
                    $rewritten = Update-BindValue -Value $Node[$key]
                    if ($null -ne $rewritten) {
                        $Node[$key] = $rewritten
                    }
                } else {
                    Update-Node -Node $Node[$key]
                }
            }
            return
        }

        if ($Node -is [System.Collections.IEnumerable]) {
            foreach ($item in $Node) {
                Update-Node -Node $item
            }
            return
        }

        foreach ($property in @($Node.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' })) {
            if ($property.Name -like '*@odata.bind') {
                $rewritten = Update-BindValue -Value $property.Value
                if ($null -ne $rewritten) {
                    $property.Value = $rewritten
                }
            } else {
                Update-Node -Node $property.Value
            }
        }
    }

    Update-Node -Node $InputObject
    return $found.Value
}
