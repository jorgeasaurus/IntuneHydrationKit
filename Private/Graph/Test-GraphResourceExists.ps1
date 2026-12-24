function Test-GraphResourceExists {
    <#
    .SYNOPSIS
        Tests whether a Graph resource still exists.
    .DESCRIPTION
        Issues a GET against the resource URI. Returns $true on success and
        $false when Graph reports the resource is missing (HTTP 404 or HTTP 400
        ResourceNotFound; handles eventual consistency after deletes). Any other
        error is rethrown.
    .PARAMETER Uri
        Graph resource URI to check.
    .OUTPUTS
        bool
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Uri
    )

    try {
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $null = Invoke-MgGraphRequest -Method GET -Uri $Uri -ErrorAction Stop
        return $true
    } catch {
        if (Test-GraphResourceNotFound -ErrorRecord $_) {
            return $false
        }
        throw
    }
}
