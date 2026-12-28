function Update-HydrationGraphTokenIfNeeded {
    <#
    .SYNOPSIS
        Refreshes the interactive browser OAuth access token before it expires.
    .DESCRIPTION
        Interactive sign-in uses Connect-MgGraph -AccessToken, which the Microsoft Graph
        PowerShell SDK does not automatically refresh. On long runs (60-90+ minutes), this
        helper exchanges the in-memory SecureString refresh token via the OAuth v2.0 token
        endpoint before expiry and reconnects Microsoft Graph with the new access token.
    .PARAMETER BufferSeconds
        Refresh when fewer than this many seconds remain before token expiry. Defaults to 300 (5 minutes).
    .PARAMETER Force
        Force a refresh attempt even if the current token is not yet within the expiry buffer.
    .PARAMETER ThrowOnError
        Rethrow refresh failures instead of logging a warning and returning $false.
    .OUTPUTS
        System.Boolean - $true when a token refresh succeeded; $false otherwise.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'Connect-MgGraph -AccessToken and in-memory refresh token storage require SecureString conversion of OAuth tokens already in memory.')]
    param(
        [Parameter()]
        [int]$BufferSeconds = 300,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$ThrowOnError
    )

    if (-not $script:HydrationState -or
        -not $script:HydrationState.RefreshToken -or
        -not $script:HydrationState.TokenExpiresAt -or
        [string]::IsNullOrWhiteSpace([string]$script:HydrationState.TenantId) -or
        [string]::IsNullOrWhiteSpace([string]$script:HydrationState.TokenAuthorityHost) -or
        [string]::IsNullOrWhiteSpace([string]$script:HydrationState.TokenClientId)) {
        return $false
    }

    $mgContext = Get-MgContext -ErrorAction SilentlyContinue
    if (-not $mgContext -or
        [string]$mgContext.AuthType -ne 'UserProvidedAccessToken' -or
        -not [string]::Equals([string]$mgContext.TenantId, [string]$script:HydrationState.TenantId, [System.StringComparison]::OrdinalIgnoreCase)) {
        $script:HydrationState.RefreshToken = $null
        $script:HydrationState.TokenExpiresAt = $null
        $script:HydrationState.TokenRefreshRetryAfter = $null
        $script:HydrationState.TokenAuthorityHost = $null
        $script:HydrationState.TokenClientId = $null
        $script:HydrationState.TokenScopes = @()
        return $false
    }

    $now = [DateTimeOffset]::UtcNow
    if (-not $Force -and $script:HydrationState.TokenRefreshRetryAfter) {
        if ($now -lt [DateTimeOffset]$script:HydrationState.TokenRefreshRetryAfter) {
            return $false
        }
    }

    $expiresAt = [DateTimeOffset]$script:HydrationState.TokenExpiresAt
    if (-not $Force -and $now.AddSeconds($BufferSeconds) -lt $expiresAt) {
        return $false
    }

    try {
        $plainRefreshToken = [System.Net.NetworkCredential]::new('', $script:HydrationState.RefreshToken).Password
        if ([string]::IsNullOrWhiteSpace($plainRefreshToken)) {
            return $false
        }

        $body = @{
            client_id     = [string]$script:HydrationState.TokenClientId
            grant_type    = 'refresh_token'
            refresh_token = $plainRefreshToken
        }
        $scopes = @($script:HydrationState.TokenScopes | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        if ($scopes.Count -gt 0) {
            $body['scope'] = ($scopes -join ' ')
        }

        Write-Verbose 'Refreshing Microsoft Graph interactive access token before expiration...'
        $refreshedTokens = Invoke-HydrationOAuthTokenRequest `
            -AuthorityHost ([string]$script:HydrationState.TokenAuthorityHost) `
            -TenantId ([string]$script:HydrationState.TenantId) `
            -Body $body

        if (-not $refreshedTokens -or [string]::IsNullOrWhiteSpace([string]$refreshedTokens.access_token)) {
            throw 'Token refresh response did not include an access_token.'
        }

        # Persist a rotated refresh token immediately so single-use refresh tokens are never lost
        if ($refreshedTokens.PSObject.Properties['refresh_token'] -and -not [string]::IsNullOrWhiteSpace([string]$refreshedTokens.refresh_token)) {
            $script:HydrationState.RefreshToken = ConvertTo-SecureString -String ([string]$refreshedTokens.refresh_token) -AsPlainText -Force
        }

        $newExpiresAt = $null
        $claims = ConvertFrom-HydrationJwtPayload -AccessToken ([string]$refreshedTokens.access_token)
        if ($claims -and $claims.PSObject.Properties['exp'] -and $null -ne $claims.exp) {
            $expUnix = 0L
            if ([long]::TryParse([string]$claims.exp, [ref]$expUnix)) {
                $newExpiresAt = [DateTimeOffset]::FromUnixTimeSeconds($expUnix)
            }
        }
        if ($null -eq $newExpiresAt -and $refreshedTokens.PSObject.Properties['expires_in'] -and $null -ne $refreshedTokens.expires_in) {
            $expiresInSeconds = 0
            if ([int]::TryParse([string]$refreshedTokens.expires_in, [ref]$expiresInSeconds) -and $expiresInSeconds -gt 0) {
                $newExpiresAt = [DateTimeOffset]::UtcNow.AddSeconds($expiresInSeconds)
            }
        }
        if ($null -eq $newExpiresAt) {
            $newExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(55)
        }
        if ($newExpiresAt -le [DateTimeOffset]::UtcNow) {
            throw 'Refreshed access token is already expired.'
        }

        $newSecureToken = ConvertTo-SecureString -String ([string]$refreshedTokens.access_token) -AsPlainText -Force
        $environment = if ($script:HydrationState.Environment) { [string]$script:HydrationState.Environment } else { 'Global' }

        Connect-MgGraph -AccessToken $newSecureToken -Environment $environment -NoWelcome -ErrorAction Stop

        $script:HydrationState.TokenExpiresAt = $newExpiresAt
        $script:HydrationState.TokenRefreshRetryAfter = $null
        Write-Verbose "Refreshed Microsoft Graph access token (expires at $($newExpiresAt.ToString('u')))."
        return $true
    } catch {
        $exceptionMessage = $_.Exception.Message
        $errorDetailsMessage = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { [string]$_.ErrorDetails.Message } else { '' }
        $combinedErrorText = "$exceptionMessage $errorDetailsMessage"
        if ($combinedErrorText -match '\binvalid_grant\b') {
            $script:HydrationState.RefreshToken = $null
            $script:HydrationState.TokenRefreshRetryAfter = $null
            $reauthenticationHint = " The sign-in can no longer be renewed. Requests fail with HTTP 401 after the current access token expires at $($expiresAt.ToString('u')). Sign in again and rerun to finish the remaining items."
        } else {
            $reauthenticationHint = ''
            $script:HydrationState.TokenRefreshRetryAfter = [DateTimeOffset]::UtcNow.AddSeconds(60)
        }

        $detailSuffix = if (-not [string]::IsNullOrWhiteSpace($errorDetailsMessage) -and $exceptionMessage -notlike "*$errorDetailsMessage*") {
            " ($errorDetailsMessage)"
        } else {
            ''
        }
        $errorMessage = "Failed to refresh Microsoft Graph access token: $exceptionMessage$detailSuffix$reauthenticationHint"
        if ($ThrowOnError) {
            throw
        }
        Write-Warning $errorMessage
        return $false
    }
}
