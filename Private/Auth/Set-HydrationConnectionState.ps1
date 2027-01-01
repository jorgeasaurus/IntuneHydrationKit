function Set-HydrationConnectionState {
    <#
    .SYNOPSIS
        Updates the module-scoped authentication and Graph connection state.
    .DESCRIPTION
        Sole state owner for $script:HydrationState connection and token-refresh transitions.
        Constructs a closed IntuneHydrationKit.AuthSession union via New-HydrationAuthSession
        and keeps legacy $script:HydrationState properties synchronized for backwards compatibility.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Connected')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Connected')][string]$TenantId,
        [Parameter(Mandatory, ParameterSetName = 'Connected')][ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')][string]$Environment,
        [Parameter(ParameterSetName = 'Connected')][ValidateSet('Interactive', 'AppOnly', 'DelegatedToken')][string]$SessionKind,
        [Parameter(ParameterSetName = 'Connected')][bool]$AccessToken = $false,
        [Parameter(ParameterSetName = 'Connected')][bool]$AccessTokenAppOnly = $false,
        [Parameter(ParameterSetName = 'Connected')][AllowEmptyCollection()][string[]]$AccessTokenScopes = @(),
        [Parameter(ParameterSetName = 'Connected')][Parameter(ParameterSetName = 'UpdateToken')][AllowNull()][SecureString]$RefreshToken = $null,
        [Parameter(ParameterSetName = 'Connected')][Parameter(ParameterSetName = 'UpdateToken')][AllowNull()][Nullable[DateTimeOffset]]$TokenExpiresAt = $null,
        [Parameter(ParameterSetName = 'UpdateToken')][AllowNull()][Nullable[DateTimeOffset]]$TokenRefreshRetryAfter = $null,
        [Parameter(ParameterSetName = 'Connected')][AllowNull()][string]$TokenAuthorityHost = $null,
        [Parameter(ParameterSetName = 'Connected')][AllowNull()][string]$TokenClientId = $null,
        [Parameter(ParameterSetName = 'Connected')][AllowNull()][string]$ClientId = $null,
        [Parameter(ParameterSetName = 'Connected')][AllowEmptyCollection()][string[]]$TokenScopes = @(),
        [Parameter(Mandatory, ParameterSetName = 'Disconnected')][switch]$Disconnect,
        [Parameter(Mandatory, ParameterSetName = 'UpdateToken')][ValidateSet('RotateRefreshToken', 'UpdateExpiresAt', 'ClearRefreshToken', 'ClearRefreshState', 'SetRetryAfter')][string]$TokenUpdateAction
    )

    function Update-HydrationTokenSession {
        param(
            [string]$Action,
            [SecureString]$NewRefreshToken,
            [Nullable[DateTimeOffset]]$NewExpiresAt,
            [Nullable[DateTimeOffset]]$RetryAfter
        )
        if (-not $script:HydrationState) { return $null }
        switch ($Action) {
            'RotateRefreshToken' { $script:HydrationState.RefreshToken = $NewRefreshToken }
            'UpdateExpiresAt' {
                $script:HydrationState.TokenExpiresAt = $NewExpiresAt
                $script:HydrationState.TokenRefreshRetryAfter = $null
            }
            'ClearRefreshToken' {
                $script:HydrationState.RefreshToken = $null
                $script:HydrationState.TokenRefreshRetryAfter = $null
            }
            'ClearRefreshState' {
                foreach ($key in @('RefreshToken', 'TokenExpiresAt', 'TokenRefreshRetryAfter', 'TokenAuthorityHost', 'TokenClientId')) {
                    $script:HydrationState[$key] = $null
                }
                $script:HydrationState.TokenScopes = @()
            }
            'SetRetryAfter' {
                $script:HydrationState.TokenRefreshRetryAfter = $RetryAfter
                return $script:HydrationState.AuthSession
            }
            default { throw "Unsupported TokenUpdateAction: '$Action'." }
        }
        if ($script:HydrationState.Connected -and -not [string]::IsNullOrWhiteSpace([string]$script:HydrationState.TenantId)) {
            $envName = $script:HydrationState.Environment ?? 'Global'
            $script:HydrationState.AuthSession = New-HydrationAuthSession -Kind Interactive `
                -TenantId ([string]$script:HydrationState.TenantId) -Environment $envName `
                -AccessTokenScopes @($script:HydrationState.AccessTokenScopes) `
                -HasRefreshToken ($null -ne $script:HydrationState.RefreshToken) `
                -TokenExpiresAt $script:HydrationState.TokenExpiresAt `
                -TokenAuthorityHost $script:HydrationState.TokenAuthorityHost `
                -TokenClientId $script:HydrationState.TokenClientId
        }
        return $script:HydrationState.AuthSession
    }

    if ($Disconnect) {
        $disconnectedSession = New-HydrationAuthSession -Kind Disconnected
        if ($script:HydrationState) {
            $script:HydrationState.Connected = $false; $script:HydrationState.AuthSession = $disconnectedSession
            $script:HydrationState.AccessToken = $false; $script:HydrationState.AccessTokenAppOnly = $false
            $script:HydrationState.AccessTokenScopes = @(); $script:HydrationState.TokenScopes = @()
            foreach ($key in @('TenantId', 'Environment', 'RefreshToken', 'TokenExpiresAt', 'TokenRefreshRetryAfter', 'TokenAuthorityHost', 'TokenClientId')) {
                $script:HydrationState[$key] = $null
            }
        }
        return $disconnectedSession
    }

    if ($TokenUpdateAction) {
        return Update-HydrationTokenSession -Action $TokenUpdateAction -NewRefreshToken $RefreshToken -NewExpiresAt $TokenExpiresAt -RetryAfter $TokenRefreshRetryAfter
    }

    $resolvedKind = if ($SessionKind) { $SessionKind }
        elseif ($AccessToken -and $AccessTokenAppOnly) { 'AppOnly' }
        elseif ($AccessToken) { 'DelegatedToken' }
        elseif (-not [string]::IsNullOrWhiteSpace($ClientId)) { 'AppOnly' }
        else { 'Interactive' }

    $sessionParams = @{ Kind = $resolvedKind }
    # exhaustive: AuthSession
    switch ($resolvedKind) {
        'Disconnected' { }
        'Interactive' {
            $sessionParams += @{
                TenantId = $TenantId; Environment = $Environment; AccessTokenScopes = $AccessTokenScopes
                HasRefreshToken = ($null -ne $RefreshToken); TokenExpiresAt = $TokenExpiresAt
                TokenAuthorityHost = $TokenAuthorityHost; TokenClientId = $TokenClientId
            }
        }
        'AppOnly' {
            $sessionParams += @{ TenantId = $TenantId; Environment = $Environment; AccessTokenScopes = $AccessTokenScopes; ClientId = $ClientId }
        }
        'DelegatedToken' {
            $sessionParams += @{ TenantId = $TenantId; Environment = $Environment; AccessTokenScopes = $AccessTokenScopes }
        }
        default { throw "Unsupported AuthSession kind: '$resolvedKind'." }
    }
    $authSession = New-HydrationAuthSession @sessionParams

    $environmentInfo = Get-HydrationGraphEnvironmentInfo -Environment $Environment
    $script:GraphEndpoint = $environmentInfo.Endpoint
    $script:HydrationState.Connected = $true
    $script:HydrationState.AuthSession = $authSession
    $script:HydrationState.TenantId = $TenantId
    $script:HydrationState.Environment = $Environment
    $script:HydrationState.AccessToken = $AccessToken
    $script:HydrationState.AccessTokenAppOnly = $AccessTokenAppOnly
    $script:HydrationState.AccessTokenScopes = $AccessTokenScopes
    $script:HydrationState.RefreshToken = $RefreshToken
    $script:HydrationState.TokenExpiresAt = $TokenExpiresAt
    $script:HydrationState.TokenRefreshRetryAfter = $null
    $script:HydrationState.TokenAuthorityHost = $TokenAuthorityHost
    $script:HydrationState.TokenClientId = $TokenClientId
    $script:HydrationState.TokenScopes = $TokenScopes

    return $environmentInfo
}
