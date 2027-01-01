function Connect-HydrationGraphViaBrowser {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '',
        Justification = 'Connect-MgGraph -AccessToken requires a SecureString; OAuth access token is already in memory.')]
    param(
        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [string[]]$Scopes,

        [Parameter(Mandatory)]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment,

        [Parameter()]
        [switch]$ForceConsent,

        [string]$ClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
    )

    $environmentInfo = Get-HydrationGraphEnvironmentInfo -Environment $Environment
    $resolvedScopes = @(ConvertTo-HydrationOAuthScope -Scopes $Scopes -GraphEndpoint $environmentInfo.Endpoint)
    $oauthScopes = [System.Collections.Generic.List[string]]::new()
    foreach ($scope in $resolvedScopes) {
        if (-not [string]::IsNullOrWhiteSpace([string]$scope)) {
            $oauthScopes.Add([string]$scope)
        }
    }
    if (-not ($oauthScopes -contains 'offline_access')) {
        $oauthScopes.Add('offline_access')
    }

    $maxBrowserSignInAttempts = 2
    foreach ($attempt in 1..$maxBrowserSignInAttempts) {
        $tokens = Get-HydrationTokenViaBrowser `
            -ClientId $ClientId `
            -TenantId $TenantId `
            -AuthorityHost $environmentInfo.AuthorityHost `
            -Scopes @($oauthScopes) `
            -ForceConsent:$ForceConsent

        $secureToken = ConvertTo-SecureString -String $tokens.access_token -AsPlainText -Force
        try {
            Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
            Connect-MgGraph -AccessToken $secureToken -Environment $Environment -NoWelcome -ErrorAction Stop
        } catch {
            if ($attempt -eq $maxBrowserSignInAttempts) {
                throw
            }

            Write-Verbose "Browser Graph token could not connect; retrying with a fresh browser sign-in: $_"
            continue
        }

        $tenantIdFromToken = Get-HydrationTenantIdFromAccessToken -AccessToken $tokens.access_token
        $connectedTenantId = if ($tenantIdFromToken) {
            $tenantIdFromToken
        } elseif ($TenantId -ne 'organizations') {
            $TenantId
        } else {
            throw 'Unable to determine the signed-in tenant ID after interactive authentication.'
        }

        $tokenExpiresAt = $null
        $claims = ConvertFrom-HydrationJwtPayload -AccessToken $tokens.access_token
        if ($claims -and $claims.PSObject.Properties['exp'] -and $null -ne $claims.exp) {
            $expUnix = 0L
            if ([long]::TryParse([string]$claims.exp, [ref]$expUnix)) {
                $tokenExpiresAt = [DateTimeOffset]::FromUnixTimeSeconds($expUnix)
            }
        }
        if ($null -eq $tokenExpiresAt -and $tokens.PSObject.Properties['expires_in'] -and $null -ne $tokens.expires_in) {
            $expiresInSeconds = 0
            if ([int]::TryParse([string]$tokens.expires_in, [ref]$expiresInSeconds) -and $expiresInSeconds -gt 0) {
                $tokenExpiresAt = [DateTimeOffset]::UtcNow.AddSeconds($expiresInSeconds)
            }
        }

        $secureRefreshToken = $null
        if ($tokens.PSObject.Properties['refresh_token'] -and -not [string]::IsNullOrWhiteSpace([string]$tokens.refresh_token)) {
            $secureRefreshToken = ConvertTo-SecureString -String ([string]$tokens.refresh_token) -AsPlainText -Force
            if ($null -eq $tokenExpiresAt) {
                $tokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(55)
            }
        }

        return [pscustomobject]@{
            TenantId           = $connectedTenantId
            Environment        = $Environment
            RefreshToken       = $secureRefreshToken
            TokenExpiresAt     = $tokenExpiresAt
            TokenAuthorityHost = $environmentInfo.AuthorityHost
            TokenClientId      = $ClientId
            TokenScopes        = @($oauthScopes)
        }
    }
}
