function New-HydrationCodeVerifier {
    [CmdletBinding()]
    param()

    $bytes = [byte[]]::new(32)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
    return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-HydrationCodeChallenge {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Verifier
    )

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Verifier))
    } finally {
        $sha256.Dispose()
    }
    return [Convert]::ToBase64String($hash).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-HydrationFreeTcpPort {
    [CmdletBinding()]
    param()

    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try {
        return $listener.LocalEndpoint.Port
    } finally {
        $listener.Stop()
    }
}

function Get-HydrationBrowserAuthLogoDataUri {
    [CmdletBinding()]
    param()

    $logoPath = Join-Path $script:ModuleRoot 'media/IHTLogoClearLight.png'
    if (-not (Test-Path -Path $logoPath)) {
        return $null
    }

    $logoBytes = [System.IO.File]::ReadAllBytes($logoPath)
    return "data:image/png;base64,$([Convert]::ToBase64String($logoBytes))"
}

function New-HydrationBrowserAuthResponseHtml {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Success', 'Error')]
        [string]$Status,

        [string]$Message
    )

    $isSuccess = $Status -eq 'Success'
    $title = if ($isSuccess) { 'Authentication complete' } else { 'Authentication failed' }
    $defaultMessage = if ($isSuccess) {
        'You can close this tab and return to PowerShell.'
    } else {
        'Return to PowerShell for the full error.'
    }

    $logoDataUri = Get-HydrationBrowserAuthLogoDataUri
    $logoHtml = if ($logoDataUri) {
        "<img class='logo' src='$logoDataUri' alt='Intune Hydration Kit logo' />"
    } else {
        "<div class='mark'>IHK</div>"
    }

    $templatePath = Join-Path $script:ModuleRoot 'Private/Auth/Templates/BrowserAuthResponse.html'
    $template = [System.IO.File]::ReadAllText($templatePath)
    $replacements = @{
        '{{TITLE}}'       = [System.Net.WebUtility]::HtmlEncode($title)
        '{{MESSAGE}}'     = [System.Net.WebUtility]::HtmlEncode($(if ($Message) { $Message } else { $defaultMessage }))
        '{{ACCENT}}'      = if ($isSuccess) { '#21a366' } else { '#c2410c' }
        '{{STATUS_TEXT}}' = if ($isSuccess) { 'Connected' } else { 'Action needed' }
        '{{LOGO_HTML}}'   = $logoHtml
    }

    foreach ($key in $replacements.Keys) {
        $template = $template.Replace($key, $replacements[$key])
    }

    return $template
}

function New-HydrationOAuthAuthorizeUri {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$ClientId,

        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [string]$AuthorityHost,

        [Parameter(Mandatory)]
        [string]$RedirectUri,

        [Parameter(Mandatory)]
        [string[]]$Scopes,

        [Parameter(Mandatory)]
        [string]$State,

        [Parameter(Mandatory)]
        [string]$CodeChallenge,

        [Parameter()]
        [ValidateSet('login', 'none', 'consent', 'select_account')]
        [string]$Prompt = 'select_account'
    )

    $authParams = [ordered]@{
        client_id             = $ClientId
        response_type         = 'code'
        redirect_uri          = $RedirectUri
        response_mode         = 'query'
        scope                 = ($Scopes -join ' ')
        state                 = $State
        code_challenge        = $CodeChallenge
        code_challenge_method = 'S256'
        prompt                = $Prompt
    }

    $query = ($authParams.GetEnumerator() | ForEach-Object {
            "$($_.Key)=$([Uri]::EscapeDataString([string]$_.Value))"
        }) -join '&'

    return "$($AuthorityHost.TrimEnd('/'))/$TenantId/oauth2/v2.0/authorize?$query"
}

function Get-HydrationOAuthCallbackResult {
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Code,

        [AllowEmptyString()]
        [string]$AuthError,

        [AllowEmptyString()]
        [string]$ErrorDescription,

        [AllowEmptyString()]
        [string]$ReturnedState,

        [Parameter(Mandatory)]
        [string]$ExpectedState
    )

    if ($ReturnedState -ne $ExpectedState) {
        return [PSCustomObject]@{
            Status       = 'Error'
            Message      = 'OAuth state mismatch. Return to PowerShell and try signing in again.'
            ErrorMessage = 'OAuth state mismatch. Aborting authentication.'
        }
    }

    if ([string]::IsNullOrWhiteSpace($Code)) {
        return [PSCustomObject]@{
            Status       = 'Error'
            Message      = $ErrorDescription
            ErrorMessage = "Authorization failed: $AuthError - $ErrorDescription"
        }
    }

    return [PSCustomObject]@{
        Status       = 'Success'
        Message      = $null
        ErrorMessage = $null
    }
}

function Start-HydrationBrowser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Uri,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'Linux')]
        [string]$Platform
    )

    if (-not $Platform) {
        # Windows PowerShell 5.1 has no $IsWindows/$IsMacOS/$IsLinux automatic variables.
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            $Platform = 'Windows'
        } elseif ($IsMacOS) {
            $Platform = 'macOS'
        } elseif ($IsLinux) {
            $Platform = 'Linux'
        } else {
            $Platform = 'Windows'
        }
    }

    switch ($Platform) {
        'Windows' {
            Start-Process -FilePath $Uri -WhatIf:$false -Confirm:$false -ErrorAction Stop | Out-Null
        }
        'macOS' {
            $launcher = 'open'
        }
        'Linux' {
            $launcher = 'xdg-open'
        }
    }

    if ($Platform -eq 'Windows') {
        return
    }

    # open and xdg-open can stay running until the browser exits, so do not wait forever.
    # A short bounded check still catches a launcher that starts and then fails immediately.
    $process = Start-Process -FilePath $launcher -ArgumentList $Uri -PassThru -WhatIf:$false -Confirm:$false -ErrorAction Stop
    if ($null -eq $process -or -not $process.PSObject.Methods['WaitForExit']) {
        return
    }

    $launcherExitCheckTimeoutMs = 2000
    $exited = $false
    try {
        $exited = [bool]$process.WaitForExit($launcherExitCheckTimeoutMs)
    } catch {
        Write-Verbose "Could not wait for browser launcher '$launcher' exit status: $($_.Exception.Message)"
        return
    }

    if ($exited -and $null -ne $process.ExitCode -and [int]$process.ExitCode -ne 0) {
        throw "$launcher exited with code $($process.ExitCode)."
    }
}

function Send-HydrationBrowserResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Net.HttpListenerContext]$Context,

        [Parameter()]
        [int]$StatusCode = 200,

        [Parameter()]
        [string]$Html = ''
    )

    # The page only informs the user. A closed tab must not fail a sign-in that worked.
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Html)
        $Context.Response.StatusCode = $StatusCode
        $Context.Response.ContentType = 'text/html; charset=utf-8'
        $Context.Response.ContentLength64 = $bytes.Length
        $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $Context.Response.Close()
    } catch {
        Write-Verbose "Could not send the sign-in page to the browser: $_"
    }
}

function Wait-HydrationOAuthCallback {
    [CmdletBinding()]
    [OutputType([System.Net.HttpListenerContext])]
    param(
        [Parameter(Mandatory)]
        [System.Net.HttpListener]$Listener,

        [Parameter(Mandatory)]
        [TimeSpan]$Timeout
    )

    # Browsers and other local programs can send requests of their own, such as /favicon.ico. Answer those
    # and keep waiting for the OAuth callback. The short waits let Ctrl+C stop the sign-in.
    $callbackPollIntervalMs = 250
    $deadline = [DateTime]::UtcNow + $Timeout
    $contextTask = $Listener.GetContextAsync()

    while ($true) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Authentication timed out after $($Timeout.TotalMinutes) minutes."
        }
        if (-not $contextTask.Wait($callbackPollIntervalMs)) {
            continue
        }

        $context = $contextTask.Result
        $query = $context.Request.QueryString
        if ($context.Request.Url.AbsolutePath -eq '/' -and ($query['code'] -or $query['error'] -or $query['state'])) {
            return $context
        }

        Send-HydrationBrowserResponse -Context $context -StatusCode 404
        $contextTask = $Listener.GetContextAsync()
    }
}

function Get-HydrationTokenViaBrowser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ClientId,

        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [string]$AuthorityHost,

        [Parameter(Mandatory)]
        [string[]]$Scopes,

        [Parameter()]
        [switch]$ForceConsent,

        [int]$RedirectPort,

        [Parameter()]
        [TimeSpan]$Timeout = [TimeSpan]::FromMinutes(5)
    )

    if (-not $RedirectPort -or $RedirectPort -le 0) {
        $RedirectPort = Get-HydrationFreeTcpPort
    }

    $redirectUri = "http://localhost:$RedirectPort/"
    $verifier = New-HydrationCodeVerifier
    $challenge = New-HydrationCodeChallenge -Verifier $verifier
    $state = [Guid]::NewGuid().ToString('N')
    $prompt = if ($ForceConsent) { 'consent' } else { 'select_account' }

    $authUri = New-HydrationOAuthAuthorizeUri `
        -ClientId $ClientId `
        -TenantId $TenantId `
        -AuthorityHost $AuthorityHost `
        -RedirectUri $redirectUri `
        -Scopes $Scopes `
        -State $state `
        -CodeChallenge $challenge `
        -Prompt $prompt

    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($redirectUri)
    $listener.Start()
    $callbackReceived = $false

    try {
        Write-Information (Format-HydrationDisplayMessage -Message 'Opening browser for Microsoft Graph sign-in' -Style 'Info') -InformationAction Continue
        # Always launch the browser regardless of -WhatIf/-Confirm (sign-in is required even for dry-run queries)
        try {
            Start-HydrationBrowser -Uri $authUri
        } catch {
            # For example Linux without xdg-open
            Write-Verbose "Could not open the browser: $_"
            Write-Information (Format-HydrationDisplayMessage -Message "Could not open a browser. Open this address in a browser on this computer to sign in:`n$authUri" -Style 'Warning') -InformationAction Continue
        }

        $context = Wait-HydrationOAuthCallback -Listener $listener -Timeout $Timeout
        $callbackReceived = $true

        $query = $context.Request.QueryString
        $code = $query['code']
        $callbackResult = Get-HydrationOAuthCallbackResult `
            -Code $code `
            -AuthError $query['error'] `
            -ErrorDescription $query['error_description'] `
            -ReturnedState $query['state'] `
            -ExpectedState $state

        if ($callbackResult.ErrorMessage) {
            Send-HydrationBrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Error -Message $callbackResult.Message)
            throw $callbackResult.ErrorMessage
        }

        $body = @{
            client_id     = $ClientId
            grant_type    = 'authorization_code'
            code          = $code
            redirect_uri  = $redirectUri
            code_verifier = $verifier
            scope         = ($Scopes -join ' ')
        }

        # Get the token before the page says that sign-in worked
        try {
            $token = Invoke-HydrationOAuthTokenRequest -AuthorityHost $AuthorityHost -TenantId $TenantId -Body $body
        } catch {
            Send-HydrationBrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Error)
            throw
        }
        Send-HydrationBrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Success)
        return $token
    } finally {
        # Stop() does not wait until a response is sent, so the browser could lose the last page
        $browserResponseFlushDelayMs = 500
        if ($callbackReceived) {
            Start-Sleep -Milliseconds $browserResponseFlushDelayMs
        }
        $listener.Stop()
        $listener.Close()
    }
}

function Expand-HydrationBrowserOAuthScope {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string[]]$Scopes,

        [Parameter(Mandatory)]
        [string]$GraphEndpoint
    )

    $resolvedScopes = @(ConvertTo-HydrationOAuthScope -Scopes $Scopes -GraphEndpoint $GraphEndpoint)
    $oauthScopes = [System.Collections.Generic.List[string]]::new()
    foreach ($scope in $resolvedScopes) {
        if (-not [string]::IsNullOrWhiteSpace([string]$scope)) {
            $oauthScopes.Add([string]$scope)
        }
    }
    if (-not ($oauthScopes -contains 'offline_access')) {
        $oauthScopes.Add('offline_access')
    }

    return $oauthScopes.ToArray()
}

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
    $oauthScopes = Expand-HydrationBrowserOAuthScope -Scopes $Scopes -GraphEndpoint $environmentInfo.Endpoint

    $maxBrowserSignInAttempts = 2
    foreach ($attempt in 1..$maxBrowserSignInAttempts) {
        $tokens = Get-HydrationTokenViaBrowser `
            -ClientId $ClientId `
            -TenantId $TenantId `
            -AuthorityHost $environmentInfo.AuthorityHost `
            -Scopes $oauthScopes `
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

        $hasRefreshToken = $tokens.PSObject.Properties['refresh_token'] -and -not [string]::IsNullOrWhiteSpace([string]$tokens.refresh_token)
        $secureRefreshToken = if ($hasRefreshToken) {
            ConvertTo-SecureString -String ([string]$tokens.refresh_token) -AsPlainText -Force
        } else {
            $null
        }
        $tokenExpiresAt = Resolve-HydrationTokenExpiry -Tokens $tokens -HasRefreshToken $hasRefreshToken

        return [pscustomobject]@{
            TenantId           = $connectedTenantId
            Environment        = $Environment
            RefreshToken       = $secureRefreshToken
            TokenExpiresAt     = $tokenExpiresAt
            TokenAuthorityHost = $environmentInfo.AuthorityHost
            TokenClientId      = $ClientId
            TokenScopes        = $oauthScopes
        }
    }
}
