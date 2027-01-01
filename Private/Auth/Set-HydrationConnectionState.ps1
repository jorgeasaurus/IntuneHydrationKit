function Set-HydrationConnectionState {
    <#
    .SYNOPSIS
        Updates the module-scoped authentication and Graph connection state.
    .DESCRIPTION
        Sole state owner for $script:HydrationState connection transitions. Constructs a closed
        IntuneHydrationKit.AuthSession union via New-HydrationAuthSession and keeps legacy
        $script:HydrationState properties synchronized for backwards compatibility.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Connected')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Connected')]
        [string]$TenantId,

        [Parameter(Mandatory, ParameterSetName = 'Connected')]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment,

        [Parameter(ParameterSetName = 'Connected')]
        [ValidateSet('Interactive', 'AppOnly', 'DelegatedToken')]
        [string]$SessionKind,

        [Parameter(ParameterSetName = 'Connected')]
        [bool]$AccessToken = $false,

        [Parameter(ParameterSetName = 'Connected')]
        [bool]$AccessTokenAppOnly = $false,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowEmptyCollection()]
        [string[]]$AccessTokenScopes = @(),

        [Parameter(ParameterSetName = 'Connected')]
        [AllowNull()]
        [SecureString]$RefreshToken = $null,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowNull()]
        [Nullable[DateTimeOffset]]$TokenExpiresAt = $null,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowNull()]
        [string]$TokenAuthorityHost = $null,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowNull()]
        [string]$TokenClientId = $null,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowNull()]
        [string]$ClientId = $null,

        [Parameter(ParameterSetName = 'Connected')]
        [AllowEmptyCollection()]
        [string[]]$TokenScopes = @(),

        [Parameter(Mandatory, ParameterSetName = 'Disconnected')]
        [switch]$Disconnect
    )

    if ($Disconnect) {
        $disconnectedSession = New-HydrationAuthSession -Kind Disconnected
        if ($script:HydrationState) {
            $script:HydrationState.Connected = $false
            $script:HydrationState.AuthSession = $disconnectedSession
            $script:HydrationState.RefreshToken = $null
            $script:HydrationState.TokenExpiresAt = $null
            $script:HydrationState.TokenRefreshRetryAfter = $null
            $script:HydrationState.TokenAuthorityHost = $null
            $script:HydrationState.TokenClientId = $null
            $script:HydrationState.TokenScopes = @()
        }
        return $disconnectedSession
    }

    $resolvedKind = if ($SessionKind) {
        $SessionKind
    } elseif ($AccessToken -and $AccessTokenAppOnly) {
        'AppOnly'
    } elseif ($AccessToken) {
        'DelegatedToken'
    } elseif (-not [string]::IsNullOrWhiteSpace($ClientId)) {
        'AppOnly'
    } else {
        'Interactive'
    }

    $authSession = $null
    # exhaustive: AuthSession
    switch ($resolvedKind) {
        'Disconnected' {
            $authSession = New-HydrationAuthSession -Kind Disconnected
        }
        'Interactive' {
            $authSession = New-HydrationAuthSession `
                -Kind Interactive `
                -TenantId $TenantId `
                -Environment $Environment `
                -AccessTokenScopes $AccessTokenScopes `
                -HasRefreshToken ($null -ne $RefreshToken) `
                -TokenExpiresAt $TokenExpiresAt `
                -TokenAuthorityHost $TokenAuthorityHost `
                -TokenClientId $TokenClientId
        }
        'AppOnly' {
            $authSession = New-HydrationAuthSession `
                -Kind AppOnly `
                -TenantId $TenantId `
                -Environment $Environment `
                -AccessTokenScopes $AccessTokenScopes `
                -ClientId $ClientId
        }
        'DelegatedToken' {
            $authSession = New-HydrationAuthSession `
                -Kind DelegatedToken `
                -TenantId $TenantId `
                -Environment $Environment `
                -AccessTokenScopes $AccessTokenScopes
        }
        default {
            throw "Unsupported AuthSession kind: '$resolvedKind'."
        }
    }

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
