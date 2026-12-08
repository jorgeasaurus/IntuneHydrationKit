function Get-HydrationAccessTokenPermission {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$AccessToken
    )

    $claims = $null
    $tokenParts = $AccessToken -split '\.'
    if ($tokenParts.Count -ge 2) {
        $payload = $tokenParts[1].Replace('-', '+').Replace('_', '/')
        $payload = $payload.PadRight($payload.Length + ((4 - $payload.Length % 4) % 4), '=')
        try {
            $claims = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload)) | ConvertFrom-Json -ErrorAction Stop
        } catch {
            $claims = $null
        }
    }

    $scopes = @(if ($claims -and $claims.scp) { $claims.scp -split ' ' | Where-Object { $_ } })

    return [pscustomobject]@{
        # App-only tokens carry application permissions in roles and have no delegated scp claim.
        AppOnly = [bool]($claims -and $null -ne $claims.roles -and $scopes.Count -eq 0)
        Scopes  = [string[]]$scopes
    }
}
