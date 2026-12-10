function Get-HydrationTenantIdFromAccessToken {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$AccessToken
    )

    $claims = ConvertFrom-HydrationJwtPayload -AccessToken $AccessToken
    if ($claims -and $claims.tid -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
        return $claims.tid
    }

    return $null
}
