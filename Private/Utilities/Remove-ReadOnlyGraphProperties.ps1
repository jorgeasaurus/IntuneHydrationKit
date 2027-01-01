function Remove-ReadOnlyGraphProperties {
    <#
    .SYNOPSIS
        Removes read-only and system properties from a Graph API object before import
    .DESCRIPTION
        Internal helper function that removes common read-only properties that cannot be
        included when creating or updating resources via Microsoft Graph API.
        Accepts additional properties to remove for resource-specific cleanup.
    .PARAMETER InputObject
        The PSObject to remove properties from (modified in place). Null input is ignored.
    .PARAMETER AdditionalProperties
        Additional property names to remove beyond the core read-only set
    .PARAMETER ODataAnnotationsOnly
        When set, removes only OData annotation properties (*@odata.*) other than '@odata.type',
        leaving read-only Graph properties such as 'id' untouched.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [PSObject]$InputObject,

        [Parameter()]
        [string[]]$AdditionalProperties = @(),

        [Parameter()]
        [switch]$ODataAnnotationsOnly
    )

    if ($null -eq $InputObject) {
        return
    }

    $stripODataOnly = $ODataAnnotationsOnly.IsPresent

    # Core read-only properties common to most Graph resources
    $coreReadOnlyProperties = @(
        'id',
        'createdDateTime',
        'lastModifiedDateTime',
        'version',
        '@odata.context'
    )

    # Combine core properties with any additional ones
    $allPropertiesToRemove = $coreReadOnlyProperties + $AdditionalProperties
    # Track visited references using RuntimeHelpers.GetHashCode + ReferenceEquals for PS 7.0 (.NET Core 3.1) compatibility
    $visitedNodesByHash = [System.Collections.Generic.Dictionary[int, System.Collections.Generic.List[object]]]::new()

    function Add-VisitedNode {
        param([Parameter(Mandatory)][object]$Node)

        $identityHash = [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($Node)
        $bucket = $null
        if (-not $visitedNodesByHash.TryGetValue($identityHash, [ref]$bucket)) {
            $bucket = [System.Collections.Generic.List[object]]::new()
            $visitedNodesByHash[$identityHash] = $bucket
        } else {
            foreach ($existing in $bucket) {
                if ([object]::ReferenceEquals($existing, $Node)) {
                    return $false
                }
            }
        }

        $bucket.Add($Node)
        return $true
    }

    function Test-ShouldRemoveProperty {
        param([Parameter(Mandatory)][string]$Name)

        if ($stripODataOnly) {
            return $Name -like '*@odata.*' -and $Name -ne '@odata.type'
        }
        if ($Name -in $allPropertiesToRemove -or $Name -like '#*') {
            return $true
        }
        if ($Name -match '@odata\.') {
            return $Name -ne '@odata.type' -and $Name -notlike '*@odata.bind'
        }
        return $false
    }

    function Test-IsScalarLikeNode {
        param([Parameter()][object]$Node)

        return (
            $Node -is [string] -or
            $Node -is [System.ValueType] -or
            $Node -is [System.Uri] -or
            $Node -is [System.Version]
        )
    }

    function Get-NoteProperties {
        param([Parameter()][object]$Node)

        if (-not $Node.PSObject -or -not $Node.PSObject.Properties) {
            return @()
        }
        return @($Node.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' })
    }

    function Remove-DictionaryProperty {
        param([Parameter(Mandatory)][System.Collections.IDictionary]$Dictionary)

        foreach ($key in @($Dictionary.Keys)) {
            if (Test-ShouldRemoveProperty -Name ([string]$key)) {
                $Dictionary.Remove($key)
            }
        }
        foreach ($key in @($Dictionary.Keys)) {
            Remove-PropertiesRecursively -Node $Dictionary[$key]
        }
    }

    function Remove-ObjectNoteProperty {
        param([Parameter(Mandatory)][object]$Target)

        $noteProperties = Get-NoteProperties -Node $Target
        if ($noteProperties.Count -eq 0) {
            return
        }
        foreach ($property in $noteProperties) {
            if (Test-ShouldRemoveProperty -Name $property.Name) {
                $Target.PSObject.Properties.Remove($property.Name)
            }
        }
        foreach ($property in (Get-NoteProperties -Node $Target)) {
            Remove-PropertiesRecursively -Node $property.Value
        }
    }

    function Remove-PropertiesRecursively {
        param([Parameter()][object]$Node)

        if ($null -eq $Node -or (Test-IsScalarLikeNode -Node $Node)) {
            return
        }
        if (-not (Add-VisitedNode -Node $Node)) {
            return
        }
        if ($Node -is [System.Collections.IDictionary]) {
            Remove-DictionaryProperty -Dictionary $Node
            return
        }
        if ($Node -is [System.Collections.IEnumerable]) {
            foreach ($item in @($Node)) {
                Remove-PropertiesRecursively -Node $item
            }
            return
        }
        Remove-ObjectNoteProperty -Target $Node
    }

    Remove-PropertiesRecursively -Node $InputObject
}
