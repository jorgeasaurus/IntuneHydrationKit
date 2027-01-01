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

    function Send-BrowserResponse {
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

    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($redirectUri)
    $listener.Start()
    $callbackReceived = $false

    try {
        Write-Information (Format-HydrationDisplayMessage -Message "Opening browser for Microsoft Graph sign-in" -Style 'Info') -InformationAction Continue
        # Always launch the browser regardless of -WhatIf/-Confirm (sign-in is required even for dry-run queries)
        try {
            Start-HydrationBrowser -Uri $authUri
        } catch {
            # For example Linux without xdg-open
            Write-Verbose "Could not open the browser: $_"
            Write-Information (Format-HydrationDisplayMessage -Message "Could not open a browser. Open this address in a browser on this computer to sign in:`n$authUri" -Style 'Warning') -InformationAction Continue
        }

        # Browsers and other local programs can send requests of their own, such as /favicon.ico. Answer those
        # and keep waiting for the OAuth callback. The short waits let Ctrl+C stop the sign-in.
        $callbackPollIntervalMs = 250
        $deadline = [DateTime]::UtcNow + $Timeout
        $contextTask = $listener.GetContextAsync()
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
                break
            }
            Send-BrowserResponse -Context $context -StatusCode 404
            $contextTask = $listener.GetContextAsync()
        }
        $callbackReceived = $true

        $code = $query['code']
        $authError = $query['error']
        $errorDescription = $query['error_description']
        $returnedState = $query['state']
        $callbackResult = Get-HydrationOAuthCallbackResult `
            -Code $code `
            -AuthError $authError `
            -ErrorDescription $errorDescription `
            -ReturnedState $returnedState `
            -ExpectedState $state

        if ($callbackResult.ErrorMessage) {
            Send-BrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Error -Message $callbackResult.Message)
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
            Send-BrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Error)
            throw
        }
        Send-BrowserResponse -Context $context -Html (New-HydrationBrowserAuthResponseHtml -Status Success)
        $token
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
