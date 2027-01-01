function New-HydrationAuthSession {
    <#
    .SYNOPSIS
        Creates a closed discriminated union object representing a Microsoft Graph authentication session.
    .DESCRIPTION
        Returns a [PSCustomObject] tagged with PSTypeName 'IntuneHydrationKit.AuthSession' and a
        variant-specific subtype 'IntuneHydrationKit.AuthSession.<Kind>'. Each variant exposes only
        the properties valid for that authentication session kind so illegal state combinations
        (such as a Disconnected session carrying a TenantId or an AppOnly session carrying a
        refresh token) cannot be constructed.
    .PARAMETER Kind
        Closed discriminator: Disconnected, Interactive, AppOnly, or DelegatedToken.
    .PARAMETER TenantId
        Connected tenant identifier. Required for Interactive, AppOnly, and DelegatedToken sessions.
    .PARAMETER Environment
        Microsoft Graph cloud environment. Defaults to Global.
    .PARAMETER AccessTokenScopes
        Granted Microsoft Graph scopes for the current session.
    .PARAMETER HasRefreshToken
        Indicates whether an interactive session currently holds an in-memory refresh token.
    .PARAMETER TokenExpiresAt
        UTC expiration timestamp of the interactive access token, when known.
    .PARAMETER TokenAuthorityHost
        Entra ID authority host used to refresh the interactive token.
    .PARAMETER TokenClientId
        OAuth client ID used to refresh the interactive token.
    .PARAMETER ClientId
        Application client ID for AppOnly client-secret sessions, when applicable.
    .OUTPUTS
        [PSCustomObject] tagged with IntuneHydrationKit.AuthSession.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Disconnected', 'Interactive', 'AppOnly', 'DelegatedToken')]
        [string]$Kind,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$TenantId,

        [Parameter()]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment = 'Global',

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$AccessTokenScopes = @(),

        [Parameter()]
        [bool]$HasRefreshToken = $false,

        [Parameter()]
        [AllowNull()]
        [Nullable[DateTimeOffset]]$TokenExpiresAt = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$TokenAuthorityHost = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$TokenClientId = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ClientId = $null
    )

    if ($Kind -ne 'Disconnected' -and [string]::IsNullOrWhiteSpace($TenantId)) {
        throw [System.ArgumentException]::new("TenantId is required for '$Kind' auth sessions.", 'TenantId')
    }

    $properties = [ordered]@{
        PSTypeName = 'IntuneHydrationKit.AuthSession'
        Kind       = $Kind
    }

    # exhaustive: AuthSession
    switch ($Kind) {
        'Disconnected' {
            # Disconnected carries no tenant or token properties.
        }
        'Interactive' {
            $properties['TenantId'] = $TenantId
            $properties['Environment'] = $Environment
            $properties['AccessTokenScopes'] = [string[]]@($AccessTokenScopes)
            $properties['HasRefreshToken'] = $HasRefreshToken
            if ($null -ne $TokenExpiresAt) { $properties['TokenExpiresAt'] = $TokenExpiresAt }
            if (-not [string]::IsNullOrWhiteSpace($TokenAuthorityHost)) { $properties['TokenAuthorityHost'] = $TokenAuthorityHost }
            if (-not [string]::IsNullOrWhiteSpace($TokenClientId)) { $properties['TokenClientId'] = $TokenClientId }
        }
        'AppOnly' {
            $properties['TenantId'] = $TenantId
            $properties['Environment'] = $Environment
            $properties['AccessTokenScopes'] = [string[]]@($AccessTokenScopes)
            if (-not [string]::IsNullOrWhiteSpace($ClientId)) { $properties['ClientId'] = $ClientId }
        }
        'DelegatedToken' {
            $properties['TenantId'] = $TenantId
            $properties['Environment'] = $Environment
            $properties['AccessTokenScopes'] = [string[]]@($AccessTokenScopes)
        }
    }

    $session = [PSCustomObject]$properties
    $session.PSObject.TypeNames.Insert(0, "IntuneHydrationKit.AuthSession.$Kind")
    return $session
}
