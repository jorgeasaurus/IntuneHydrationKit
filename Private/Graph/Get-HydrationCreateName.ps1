function Get-HydrationCreateName {
    <#
    .SYNOPSIS
        Returns the name property and value of the object that a create body describes.
    .PARAMETER Body
        Request body: a JSON string, a dictionary or an object.
    .OUTPUTS
        PSCustomObject with Property (name or displayName) and Value, or $null when the body has no name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Body
    )

    $content = $Body
    if ($Body -is [string]) {
        try {
            $content = $Body | ConvertFrom-Json -ErrorAction Stop
        } catch {
            Write-Verbose "Create body is not JSON: $($_.Exception.Message)"
            return $null
        }
    }

    foreach ($property in 'name', 'displayName') {
        $value = $content.$property
        if ($value -is [string] -and $value) {
            return [pscustomobject]@{ Property = $property; Value = $value }
        }
    }

    return $null
}
