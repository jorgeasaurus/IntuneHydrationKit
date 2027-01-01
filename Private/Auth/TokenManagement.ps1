function ConvertTo-HydrationOAuthScope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$Scopes,

        [Parameter(Mandatory)]
        [string]$GraphEndpoint
    )

    $oidcScopes = @('openid', 'profile', 'offline_access', 'email')
    $graphResource = $GraphEndpoint.TrimEnd('/')

    return @(foreach ($scope in $Scopes) {
            if ($scope -like 'https://*' -or $scope -in $oidcScopes) {
                $scope
            } else {
                "$graphResource/$scope"
            }
        })
}

function Invoke-HydrationOAuthTokenRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$AuthorityHost,

        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [hashtable]$Body
    )

    $tokenUri = "$($AuthorityHost.TrimEnd('/'))/$TenantId/oauth2/v2.0/token"
    try {
        Invoke-RestMethod -Method POST -Uri $tokenUri -Body $Body -ContentType 'application/x-www-form-urlencoded' -ErrorAction Stop
    } catch {
        # The exception says only "400 (Bad Request)". The reason (AADSTS...) is in the response body.
        $reason = try {
            $_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction Stop
        } catch {
            Write-Verbose "Could not parse OAuth error response body as JSON: $($_.Exception.Message)"
            $null
        }
        if (-not $reason.error) {
            throw
        }
        throw [System.Exception]::new("Microsoft refused the token request: $($reason.error) - $($reason.error_description)", $_.Exception)
    }
}

function ConvertFrom-HydrationJwtPayload {
    <#
    .SYNOPSIS
        Decodes the JSON payload of a JWT access token without network calls.
    .DESCRIPTION
        Splits a dot-delimited JWT string, converts the URL-safe Base64 payload segment,
        and deserializes its UTF-8 JSON body. Returns $null for opaque or malformed tokens.
    .OUTPUTS
        PSCustomObject or $null
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$AccessToken
    )

    if ([string]::IsNullOrWhiteSpace($AccessToken)) {
        return $null
    }

    $tokenParts = $AccessToken -split '\.'
    if ($tokenParts.Count -lt 2) {
        return $null
    }

    $payload = $tokenParts[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) {
        2 { $payload += '==' }
        3 { $payload += '=' }
        0 { }
        default { return $null }
    }

    try {
        $payloadJson = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload))
        return ($payloadJson | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        Write-Verbose "Failed to decode JWT payload: $($_.Exception.Message)"
        return $null
    }
}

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

function Resolve-HydrationTokenExpiry {
    [CmdletBinding()]
    [OutputType([Nullable[DateTimeOffset]])]
    param(
        [Parameter(Mandatory)]
        [object]$Tokens,

        [Parameter()]
        [bool]$HasRefreshToken
    )

    $claims = ConvertFrom-HydrationJwtPayload -AccessToken ([string]$Tokens.access_token)
    if ($claims -and $claims.PSObject.Properties['exp'] -and $null -ne $claims.exp) {
        $expUnix = 0L
        if ([long]::TryParse([string]$claims.exp, [ref]$expUnix)) {
            return [DateTimeOffset]::FromUnixTimeSeconds($expUnix)
        }
    }

    if ($Tokens.PSObject.Properties['expires_in'] -and $null -ne $Tokens.expires_in) {
        $expiresInSeconds = 0
        if ([int]::TryParse([string]$Tokens.expires_in, [ref]$expiresInSeconds) -and $expiresInSeconds -gt 0) {
            return [DateTimeOffset]::UtcNow.AddSeconds($expiresInSeconds)
        }
    }

    if ($HasRefreshToken) {
        $defaultFallbackTokenLifetimeMinutes = 55
        return [DateTimeOffset]::UtcNow.AddMinutes($defaultFallbackTokenLifetimeMinutes)
    }

    return $null
}
