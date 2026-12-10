function Get-HydrationAccessTokenPermission {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$AccessToken
    )

    $claims = ConvertFrom-HydrationJwtPayload -AccessToken $AccessToken

    $scopes = @(if ($claims -and $claims.scp) { $claims.scp -split ' ' | Where-Object { $_ } })

    return [pscustomobject]@{
        # App-only tokens carry application permissions in roles and have no delegated scp claim.
        AppOnly = [bool]($claims -and $null -ne $claims.roles -and $scopes.Count -eq 0)
        Scopes  = [string[]]$scopes
    }
}
