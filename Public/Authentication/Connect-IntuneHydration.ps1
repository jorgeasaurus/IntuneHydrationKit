function Connect-IntuneHydration {
    <#
    .SYNOPSIS
        Connects to Microsoft Graph with required scopes for Intune hydration
    .DESCRIPTION
        Establishes authentication to Microsoft Graph using interactive, client secret or access token auth.
        Supports multiple cloud environments: Global (Commercial), USGov, USGovDoD, Germany, China.

        Access token auth connects with a token minted elsewhere, for example by a pipeline through a
        federated credential. The token's tenant (tid claim) must equal -TenantId; otherwise the command
        throws before it disconnects or connects anything.
    .PARAMETER TenantId
        The Azure AD tenant ID (GUID format). Optional for interactive authentication; required for client secret
        and access token authentication.
    .PARAMETER ClientId
        Application (client) ID for app registration auth
    .PARAMETER ClientSecret
        Client secret for authentication (use SecureString for production)
    .PARAMETER AccessToken
        Microsoft Graph access token (SecureString) for access token authentication. The token is not refreshed,
        so it must stay valid for the whole run. App-only tokens (roles claim, no scp claim) skip delegated scope
        validation in Test-IntunePrerequisites.
    .PARAMETER Interactive
        Use interactive authentication
    .PARAMETER Environment
        Graph environment: Global, USGov, USGovDoD, Germany, China
    .PARAMETER Scopes
        Delegated Microsoft Graph scopes to request for interactive authentication.
        Defaults to the full Intune Hydration Kit scope set when omitted.
    .PARAMETER ForceConsent
        Request the Microsoft identity consent prompt during interactive authentication.
    .EXAMPLE
        Connect-IntuneHydration -Interactive -Environment USGov
    .EXAMPLE
        Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive
    .EXAMPLE
        Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -ClientId "app-id" -ClientSecret $secret
    .EXAMPLE
        Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive -Environment USGov
    .EXAMPLE
        Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -AccessToken $token

        Connect with an access token (SecureString) minted outside the module.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Interactive')]
    param(
        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(Mandatory = $true, ParameterSetName = 'ClientSecret')]
        [Parameter(Mandatory = $true, ParameterSetName = 'AccessToken')]
        [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
        [string]$TenantId,

        [Parameter(Mandatory = $true, ParameterSetName = 'ClientSecret')]
        [ValidateNotNullOrEmpty()]
        [string]$ClientId,

        [Parameter(Mandatory = $true, ParameterSetName = 'ClientSecret')]
        [ValidateNotNullOrEmpty()]
        [SecureString]$ClientSecret,

        [Parameter(Mandatory = $true, ParameterSetName = 'AccessToken')]
        [ValidateNotNull()]
        [SecureString]$AccessToken,

        [Parameter(ParameterSetName = 'Interactive')]
        [switch]$Interactive,

        [Parameter()]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment = 'Global',

        [Parameter(ParameterSetName = 'Interactive')]
        [ValidateNotNullOrEmpty()]
        [string[]]$Scopes,

        [Parameter(ParameterSetName = 'Interactive')]
        [switch]$ForceConsent
    )

    $resolvedScopes = if ($Scopes) { $Scopes } else { Get-HydrationGraphScopes }
    $environmentInfo = Get-HydrationGraphEnvironmentInfo -Environment $Environment
    $isInteractiveAuth = $PSCmdlet.ParameterSetName -eq 'Interactive' -or $Interactive.IsPresent
    $isAccessTokenAuth = $PSCmdlet.ParameterSetName -eq 'AccessToken'

    $accessTokenPermission = [pscustomobject]@{ AppOnly = $false; Scopes = [string[]]@() }
    if ($isAccessTokenAuth) {
        $plainAccessToken = [System.Net.NetworkCredential]::new('', $AccessToken).Password
        $tokenTenantId = Get-HydrationTenantIdFromAccessToken -AccessToken $plainAccessToken
        if ($tokenTenantId -ne $TenantId) {
            $expectedTenant = Get-ObfuscatedTenantId -TenantId $TenantId
            $mismatchMessage = if ($tokenTenantId) {
                "The access token was issued for tenant $(Get-ObfuscatedTenantId -TenantId $tokenTenantId), not $expectedTenant. Microsoft Graph was not connected."
            } else {
                "The access token has no readable tenant ID (tid claim), so it cannot be matched to $expectedTenant. Microsoft Graph was not connected."
            }
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new($mismatchMessage),
                'AccessTokenTenantMismatch',
                [System.Management.Automation.ErrorCategory]::SecurityError,
                $TenantId
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        $accessTokenPermission = Get-HydrationAccessTokenPermission -AccessToken $plainAccessToken
    }

    Write-Information (Format-HydrationDisplayMessage -Message "Connecting to $Environment environment ($($environmentInfo.Endpoint))" -Style 'Info' -Emoji '🔐') -InformationAction Continue

    try {
        $connectParams = @{
            Environment = $Environment
            NoWelcome   = $true
            ErrorAction = 'Stop'
        }
        if ($TenantId) {
            $connectParams['TenantId'] = $TenantId
        }

        $browserConnection = $null
        if ($isInteractiveAuth) {
            $browserTenantId = if ($TenantId) { $TenantId } else { 'organizations' }
            $browserConnection = Connect-HydrationGraphViaBrowser -TenantId $browserTenantId -Scopes $resolvedScopes -Environment $Environment -ForceConsent:$ForceConsent
            $connectedTenantId = $browserConnection.TenantId

            if ($connectedTenantId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
                throw 'Unable to determine the signed-in tenant ID after interactive authentication.'
            }
        } elseif ($isAccessTokenAuth) {
            Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
            Connect-MgGraph -AccessToken $AccessToken -Environment $Environment -NoWelcome -ErrorAction Stop
            $connectedTenantId = $TenantId
        } else {
            # Create credential object for client secret auth
            $credential = New-Object System.Management.Automation.PSCredential($ClientId, $ClientSecret)
            $connectParams['ClientSecretCredential'] = $credential
            Connect-MgGraph @connectParams
            $connectedTenantId = $TenantId
        }

        $connectionStateParams = @{
            TenantId           = $connectedTenantId
            Environment        = $Environment
            AccessToken        = $isAccessTokenAuth
            AccessTokenAppOnly = $accessTokenPermission.AppOnly
            AccessTokenScopes  = $accessTokenPermission.Scopes
        }
        if ($browserConnection -and $browserConnection.PSObject.Properties['RefreshToken']) {
            $connectionStateParams['RefreshToken'] = $browserConnection.RefreshToken
            $connectionStateParams['TokenExpiresAt'] = $browserConnection.TokenExpiresAt
            $connectionStateParams['TokenAuthorityHost'] = $browserConnection.TokenAuthorityHost
            $connectionStateParams['TokenClientId'] = $browserConnection.TokenClientId
            $connectionStateParams['TokenScopes'] = @($browserConnection.TokenScopes)
        }
        $null = Set-HydrationConnectionState @connectionStateParams

        Write-Information (Format-HydrationDisplayMessage -Message "Successfully connected to tenant: $(Get-ObfuscatedTenantId -TenantId $connectedTenantId) ($Environment)" -Style 'Success' -Emoji '✅') -InformationAction Continue
    } catch {
        if ($script:HydrationState) {
            $script:HydrationState.Connected = $false
            $script:HydrationState.RefreshToken = $null
            $script:HydrationState.TokenExpiresAt = $null
            $script:HydrationState.TokenRefreshRetryAfter = $null
            $script:HydrationState.TokenAuthorityHost = $null
            $script:HydrationState.TokenClientId = $null
            $script:HydrationState.TokenScopes = @()
        }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Failed to connect to Microsoft Graph: $($_.Exception.Message)", $_.Exception),
            'GraphConnectionFailed',
            [System.Management.Automation.ErrorCategory]::ConnectionError,
            $TenantId
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }
}
