function Set-HydrationConnectionState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment,

        [Parameter()]
        [bool]$AccessToken = $false,

        [Parameter()]
        [bool]$AccessTokenAppOnly = $false,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$AccessTokenScopes = @(),

        [Parameter()]
        [AllowNull()]
        [SecureString]$RefreshToken = $null,

        [Parameter()]
        [AllowNull()]
        [Nullable[DateTimeOffset]]$TokenExpiresAt = $null,

        [Parameter()]
        [AllowNull()]
        [string]$TokenAuthorityHost = $null,

        [Parameter()]
        [AllowNull()]
        [string]$TokenClientId = $null,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$TokenScopes = @()
    )

    $environmentInfo = Get-HydrationGraphEnvironmentInfo -Environment $Environment
    $script:GraphEndpoint = $environmentInfo.Endpoint
    $script:HydrationState.Connected = $true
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
