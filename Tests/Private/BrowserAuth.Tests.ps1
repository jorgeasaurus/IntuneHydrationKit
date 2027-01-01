#Requires -Modules Pester

BeforeAll {
    $script:ModuleRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..')
    . (Join-Path $script:ModuleRoot 'Private/Auth/ConvertTo-HydrationOAuthScope.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationGraphEnvironmentInfo.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationBrowserAuthLogoDataUri.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/New-HydrationBrowserAuthResponseHtml.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationFreeTcpPort.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/New-HydrationCodeVerifier.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/New-HydrationCodeChallenge.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/New-HydrationOAuthAuthorizeUri.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Invoke-HydrationOAuthTokenRequest.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationOAuthCallbackResult.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/ConvertFrom-HydrationJwtPayload.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationTenantIdFromAccessToken.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Start-HydrationBrowser.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Get-HydrationTokenViaBrowser.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Connect-HydrationGraphViaBrowser.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/New-HydrationAuthSession.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Set-HydrationConnectionState.ps1')
    . (Join-Path $script:ModuleRoot 'Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1')

    if (-not (Get-Command Connect-MgGraph -ErrorAction SilentlyContinue)) {
        function Connect-MgGraph { }
    }
    if (-not (Get-Command Disconnect-MgGraph -ErrorAction SilentlyContinue)) {
        function Disconnect-MgGraph { }
    }
    if (-not (Get-Command Get-MgContext -ErrorAction SilentlyContinue)) {
        function Get-MgContext { }
    }
    if (-not (Get-Command Format-HydrationDisplayMessage -ErrorAction SilentlyContinue)) {
        function Format-HydrationDisplayMessage {
            param([string]$Message)
            return $Message
        }
    }
}

Describe 'Browser authentication helpers' {
    BeforeAll {
        function New-TestJwt {
            param([string]$PayloadJson)

            $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($PayloadJson)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            return "header.$payload.signature"
        }

        function ConvertTo-TestSecureString {
            param([string]$Value)

            ConvertTo-SecureString -String $Value -AsPlainText -Force
        }
    }

    Context 'ConvertTo-HydrationOAuthScope' {
        It 'Should prefix bare Graph scopes with the selected Graph endpoint' {
            $result = ConvertTo-HydrationOAuthScope `
                -Scopes @('User.Read', 'DeviceManagementConfiguration.ReadWrite.All') `
                -GraphEndpoint 'https://graph.microsoft.us'

            $result | Should -Contain 'https://graph.microsoft.us/User.Read'
            $result | Should -Contain 'https://graph.microsoft.us/DeviceManagementConfiguration.ReadWrite.All'
        }

        It 'Should preserve fully qualified and OIDC scopes' {
            $result = ConvertTo-HydrationOAuthScope `
                -Scopes @('https://graph.microsoft.com/User.Read', 'openid', 'profile') `
                -GraphEndpoint 'https://graph.microsoft.com'

            $result | Should -Contain 'https://graph.microsoft.com/User.Read'
            $result | Should -Contain 'openid'
            $result | Should -Contain 'profile'
        }

        It 'Should not add refresh-token scopes implicitly' {
            $result = ConvertTo-HydrationOAuthScope `
                -Scopes @('User.Read') `
                -GraphEndpoint 'https://graph.microsoft.com'

            $result | Should -Not -Contain 'offline_access'
        }
    }

    Context 'Get-HydrationGraphEnvironmentInfo' {
        It 'Should include the US Gov authority host' {
            $result = Get-HydrationGraphEnvironmentInfo -Environment USGov

            $result.Endpoint | Should -Be 'https://graph.microsoft.us'
            $result.AuthorityHost | Should -Be 'https://login.microsoftonline.us'
        }

        It 'Should include the China authority host' {
            $result = Get-HydrationGraphEnvironmentInfo -Environment China

            $result.Endpoint | Should -Be 'https://microsoftgraph.chinacloudapi.cn'
            $result.AuthorityHost | Should -Be 'https://login.chinacloudapi.cn'
        }
    }

    Context 'New-HydrationOAuthAuthorizeUri' {
        BeforeAll {
            function ConvertFrom-TestQueryString {
                param([Parameter(Mandatory)][string]$Uri)

                $query = ([uri]$Uri).Query.TrimStart('?')
                $values = @{}
                foreach ($pair in ($query -split '&')) {
                    $parts = $pair -split '=', 2
                    $values[[uri]::UnescapeDataString($parts[0])] = [uri]::UnescapeDataString($parts[1])
                }

                return $values
            }
        }

        It 'Should request account selection by default' {
            $uri = New-HydrationOAuthAuthorizeUri `
                -ClientId 'client-id' `
                -TenantId 'organizations' `
                -AuthorityHost 'https://login.microsoftonline.com' `
                -RedirectUri 'http://localhost:12345/' `
                -Scopes @('https://graph.microsoft.com/DeviceManagementConfiguration.ReadWrite.All', 'https://graph.microsoft.com/Policy.ReadWrite.ConditionalAccess') `
                -State 'state-value' `
                -CodeChallenge 'challenge-value'

            $query = ConvertFrom-TestQueryString -Uri $uri

            $query.prompt | Should -Be 'select_account'
            $query.scope | Should -Be 'https://graph.microsoft.com/DeviceManagementConfiguration.ReadWrite.All https://graph.microsoft.com/Policy.ReadWrite.ConditionalAccess'
            $query.response_type | Should -Be 'code'
            $query.code_challenge_method | Should -Be 'S256'
        }

        It 'Should request an OAuth consent prompt when specified' {
            $uri = New-HydrationOAuthAuthorizeUri `
                -ClientId 'client-id' `
                -TenantId 'organizations' `
                -AuthorityHost 'https://login.microsoftonline.com' `
                -RedirectUri 'http://localhost:12345/' `
                -Scopes @('https://graph.microsoft.com/DeviceManagementConfiguration.ReadWrite.All') `
                -State 'state-value' `
                -CodeChallenge 'challenge-value' `
                -Prompt consent

            $query = ConvertFrom-TestQueryString -Uri $uri

            $query.prompt | Should -Be 'consent'
            $query.scope | Should -Be 'https://graph.microsoft.com/DeviceManagementConfiguration.ReadWrite.All'
            $query.response_type | Should -Be 'code'
            $query.code_challenge_method | Should -Be 'S256'
        }
    }

    Context 'New-HydrationBrowserAuthResponseHtml' {
        It 'Should render themed success HTML with the IHD logo' {
            $html = New-HydrationBrowserAuthResponseHtml -Status Success

            $html | Should -Match 'Intune Hydration Kit'
            $html | Should -Match 'Authentication complete'
            $html | Should -Match 'data:image/png;base64,'
            $html | Should -Match 'By <a href="https://github.com/jorgeasaurus"'
            $html | Should -Match '>Jorgeasaurus</a>'
            $html | Should -Not -Match '\{\{TITLE\}\}'
        }

        It 'Should HTML-encode error messages' {
            $html = New-HydrationBrowserAuthResponseHtml -Status Error -Message '<script>alert(1)</script>'

            $html | Should -Match '&lt;script&gt;alert\(1\)&lt;/script&gt;'
            $html | Should -Not -Match '<script>alert'
        }
    }

    Context 'Get-HydrationOAuthCallbackResult' {
        It 'Should reject callbacks with mismatched OAuth state before reporting success' {
            $result = Get-HydrationOAuthCallbackResult `
                -Code 'fake-code' `
                -AuthError '' `
                -ErrorDescription '' `
                -ReturnedState 'wrong-state' `
                -ExpectedState 'expected-state'

            $result.Status | Should -Be 'Error'
            $result.Message | Should -Match 'OAuth state mismatch'
            $result.ErrorMessage | Should -Be 'OAuth state mismatch. Aborting authentication.'
        }

        It 'Should accept callbacks with a code and matching OAuth state' {
            $result = Get-HydrationOAuthCallbackResult `
                -Code 'fake-code' `
                -AuthError '' `
                -ErrorDescription '' `
                -ReturnedState 'expected-state' `
                -ExpectedState 'expected-state'

            $result.Status | Should -Be 'Success'
            $result.ErrorMessage | Should -BeNullOrEmpty
        }
    }

    Context 'Get-HydrationTenantIdFromAccessToken' {
        It 'Should extract tenant ID from a JWT access token' {
            $token = New-TestJwt -PayloadJson '{"tid":"12345678-1234-1234-1234-123456789abc"}'

            Get-HydrationTenantIdFromAccessToken -AccessToken $token |
                Should -Be '12345678-1234-1234-1234-123456789abc'
        }

        It 'Should return null when the token is not a JWT with a tenant claim' {
            Get-HydrationTenantIdFromAccessToken -AccessToken 'opaque-token' |
                Should -BeNullOrEmpty
        }
    }

    Context 'Start-HydrationBrowser' {
        BeforeAll {
            function New-TestLauncherProcess {
                param(
                    [int]$ExitCode = 0,
                    [bool]$Exits = $true
                )

                $process = [pscustomobject]@{
                    ExitCode = $ExitCode
                    Exits    = $Exits
                }
                $process | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value {
                    param($Milliseconds)

                    # An unbounded wait would stall sign-in while the browser stays open.
                    if (-not $PSBoundParameters.ContainsKey('Milliseconds') -or $Milliseconds -le 0 -or $Milliseconds -gt 5000) {
                        Start-Sleep -Seconds 10
                    }
                    return [bool]$this.Exits
                }
                return $process
            }
        }

        BeforeEach {
            $script:capturedStartProcessParams = @{}
            Mock Start-Process {
                foreach ($key in $PesterBoundParameters.Keys) {
                    $script:capturedStartProcessParams[$key] = $PesterBoundParameters[$key]
                }
                New-TestLauncherProcess -ExitCode 0 -Exits $true
            }
        }

        It 'Should open the sign-in address with Start-Process on Windows' {
            Start-HydrationBrowser -Uri 'https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test' -Platform Windows

            $script:capturedStartProcessParams['FilePath'] | Should -Be 'https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test'
            [bool]$script:capturedStartProcessParams['WhatIf'] | Should -BeFalse
            [bool]$script:capturedStartProcessParams['Confirm'] | Should -BeFalse
            Should -Invoke Start-Process -Times 1 -Exactly
        }

        It 'Should open the sign-in address with open on macOS' {
            Start-HydrationBrowser -Uri 'https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test' -Platform macOS

            $script:capturedStartProcessParams['FilePath'] | Should -Be 'open'
            @($script:capturedStartProcessParams['ArgumentList']) | Should -Be @('https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test')
            [bool]$script:capturedStartProcessParams['Wait'] | Should -BeFalse
            Should -Invoke Start-Process -Times 1 -Exactly
        }

        It 'Should open the sign-in address with xdg-open on Linux' {
            Start-HydrationBrowser -Uri 'https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test' -Platform Linux

            $script:capturedStartProcessParams['FilePath'] | Should -Be 'xdg-open'
            @($script:capturedStartProcessParams['ArgumentList']) | Should -Be @('https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize?client_id=test')
            [bool]$script:capturedStartProcessParams['Wait'] | Should -BeFalse
            Should -Invoke Start-Process -Times 1 -Exactly
        }

        It 'Should return while the <Platform> launcher is still running' -ForEach @(
            @{ Platform = 'macOS' }
            @{ Platform = 'Linux' }
        ) {
            Mock Start-Process {
                foreach ($key in $PesterBoundParameters.Keys) {
                    $script:capturedStartProcessParams[$key] = $PesterBoundParameters[$key]
                }
                if ($Wait) {
                    Start-Sleep -Seconds 10
                }
                New-TestLauncherProcess -Exits $false
            }

            $elapsed = [System.Diagnostics.Stopwatch]::StartNew()
            Start-HydrationBrowser -Uri 'https://login.microsoftonline.com/authorize' -Platform $Platform
            $elapsed.Stop()

            $elapsed.Elapsed.TotalSeconds | Should -BeLessThan 2
            [bool]$script:capturedStartProcessParams['Wait'] | Should -BeFalse
        }

        It 'Should throw when the <Platform> launcher exits with a failure code' -ForEach @(
            @{ Platform = 'macOS'; Launcher = 'open' }
            @{ Platform = 'Linux'; Launcher = 'xdg-open' }
        ) {
            Mock Start-Process {
                New-TestLauncherProcess -ExitCode 3 -Exits $true
            }

            { Start-HydrationBrowser -Uri 'https://login.microsoftonline.com/authorize' -Platform $Platform } |
                Should -Throw "*$Launcher*"
        }
    }

    Context 'Get-HydrationTokenViaBrowser' {
        It 'Should launch the browser with WhatIf and Confirm disabled even when WhatIfPreference is active' {
            $script:capturedStartProcessParams = @{}
            Mock Start-Process {
                foreach ($key in $PesterBoundParameters.Keys) {
                    $script:capturedStartProcessParams[$key] = $PesterBoundParameters[$key]
                }
                throw 'no browser'
            }

            $originalWhatIfPreference = $WhatIfPreference
            $originalConfirmPreference = $ConfirmPreference
            try {
                $WhatIfPreference = $true
                $ConfirmPreference = 'Low'

                {
                    Get-HydrationTokenViaBrowser `
                        -ClientId '14d82eec-204b-4c2f-b7e8-296a70dab67e' `
                        -TenantId 'organizations' `
                        -AuthorityHost 'https://login.microsoftonline.com' `
                        -Scopes @('https://graph.microsoft.com/User.Read') `
                        -Timeout ([TimeSpan]::Zero)
                } | Should -Throw 'Authentication timed out*'
            } finally {
                $WhatIfPreference = $originalWhatIfPreference
                $ConfirmPreference = $originalConfirmPreference
            }

            $launchedUri = if ($script:capturedStartProcessParams['FilePath'] -like 'https://*') {
                [string]$script:capturedStartProcessParams['FilePath']
            } else {
                [string](@($script:capturedStartProcessParams['ArgumentList'])[0])
            }
            $launchedUri | Should -Match '^https://login\.microsoftonline\.com/organizations/oauth2/v2\.0/authorize\?'
            $script:capturedStartProcessParams.ContainsKey('WhatIf') | Should -BeTrue
            [bool]$script:capturedStartProcessParams['WhatIf'] | Should -BeFalse
            $script:capturedStartProcessParams.ContainsKey('Confirm') | Should -BeTrue
            [bool]$script:capturedStartProcessParams['Confirm'] | Should -BeFalse
        }

        It 'Should use the current platform browser launcher' {
            $script:capturedStartProcessParams = @{}
            Mock Start-Process {
                foreach ($key in $PesterBoundParameters.Keys) {
                    $script:capturedStartProcessParams[$key] = $PesterBoundParameters[$key]
                }
                throw 'no browser'
            }

            {
                Get-HydrationTokenViaBrowser `
                    -ClientId 'client-id' `
                    -TenantId 'organizations' `
                    -AuthorityHost 'https://login.microsoftonline.com' `
                    -Scopes @('https://graph.microsoft.com/User.Read') `
                    -Timeout ([TimeSpan]::Zero)
            } | Should -Throw 'Authentication timed out*'

            if ($IsWindows) {
                $script:capturedStartProcessParams['FilePath'] | Should -Match '^https://login\.microsoftonline\.com/'
            } elseif ($IsMacOS) {
                $script:capturedStartProcessParams['FilePath'] | Should -Be 'open'
            } else {
                $script:capturedStartProcessParams['FilePath'] | Should -Be 'xdg-open'
            }
        }
    }

    Context 'Invoke-HydrationOAuthTokenRequest' {
        BeforeAll {
            $script:tokenRequest = @{ AuthorityHost = 'https://login.microsoftonline.com'; TenantId = 'organizations'; Body = @{ code = 'fake' } }
            function New-TestTokenError {
                param([string]$ResponseBody)

                $record = [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('400 (Bad Request)'), 'TokenError', 'InvalidOperation', $null)
                if ($ResponseBody) { $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($ResponseBody) }
                return $record
            }
        }

        It 'Should report the reason from the response body' {
            Mock Invoke-RestMethod { throw (New-TestTokenError '{"error":"invalid_grant","error_description":"AADSTS9002313: Invalid request."}') }

            { Invoke-HydrationOAuthTokenRequest @script:tokenRequest } |
                Should -Throw 'Microsoft refused the token request: invalid_grant - AADSTS9002313: Invalid request.'
        }

        It 'Should keep the original error when the response body is <Case>' -ForEach @(
            @{ Case = 'empty'; ResponseBody = '' }
            @{ Case = 'not JSON'; ResponseBody = '<html>Bad gateway</html>' }
        ) {
            Mock Invoke-RestMethod { throw (New-TestTokenError $ResponseBody) }

            { Invoke-HydrationOAuthTokenRequest @script:tokenRequest } | Should -Throw '400 (Bad Request)'
        }
    }

    Context 'Get-HydrationTokenViaBrowser callback' {
        BeforeAll {
            # Plays the browser: sends the requests one after the other, once the module opens the sign-in page.
            # {0} in a path is the OAuth state.
            function Start-TestBrowser {
                param([string]$AuthUri, [string[]]$Path)

                $null = $AuthUri -match 'redirect_uri=([^&]+)'
                $redirectUri = [uri]::UnescapeDataString($Matches[1])
                $null = $AuthUri -match '[?&]state=([^&]+)'
                $state = $Matches[1]
                $script:browser = [powershell]::Create().AddScript({
                        param($Uris)
                        foreach ($uri in $Uris) {
                            $response = Invoke-WebRequest -Uri $uri -SkipHttpErrorCheck -NoProxy -TimeoutSec 20
                            [pscustomobject]@{ Status = [int]$response.StatusCode; Content = [string]$response.Content }
                        }
                    }).AddArgument(@($Path | ForEach-Object { $redirectUri + ($_ -f $state) }))
                $script:browserRun = $script:browser.BeginInvoke()
            }

            $script:signIn = @{
                ClientId      = 'client-id'
                TenantId      = 'organizations'
                AuthorityHost = 'https://login.microsoftonline.com'
                Scopes        = @('https://graph.microsoft.com/User.Read')
                Timeout       = [TimeSpan]::FromSeconds(20)
            }
        }

        BeforeEach {
            $script:browser = $null
            Mock Write-Information { }
            Mock Start-Process {
                $authUri = if ($FilePath -like 'https://*') { $FilePath } else { [string](@($ArgumentList)[0]) }
                Start-TestBrowser -AuthUri $authUri -Path $script:paths
            }
            Mock Invoke-HydrationOAuthTokenRequest { [pscustomobject]@{ access_token = "token-for-$($Body.code)" } }
        }

        AfterEach {
            if ($script:browser) { $script:browser.Dispose() }
        }

        It 'Should answer other requests with 404 and keep waiting for the callback' {
            $script:paths = 'favicon.ico', '', 'favicon.ico?code=wrong', '?code=abc&state={0}'

            (Get-HydrationTokenViaBrowser @script:signIn).access_token | Should -Be 'token-for-abc'

            $pages = $script:browser.EndInvoke($script:browserRun)
            $pages.Status | Should -Be @(404, 404, 404, 200)
            $pages[3].Content | Should -Match 'Authentication complete'
        }

        It 'Should keep the listener open until the browser has the last page when <Case>' -ForEach @(
            @{ Case = 'the sign-in works'; Path = '?code=abc&state={0}'; Page = 'Authentication complete' }
            @{ Case = 'the sign-in fails'; Path = '?error=access_denied&state={0}'; Page = 'Authentication failed' }
        ) {
            $script:paths = $Path
            $script:pageArrived = $false
            # The listener is still open during this wait
            Mock Start-Sleep { $script:pageArrived = $script:browserRun.AsyncWaitHandle.WaitOne(10000) }

            try { $null = Get-HydrationTokenViaBrowser @script:signIn } catch { $_ | Should -BeLike '*access_denied*' }

            $script:pageArrived | Should -BeTrue
            $script:browser.EndInvoke($script:browserRun).Content | Should -Match $Page
        }

        It 'Should show the error page when the token request fails' {
            $script:paths = '?code=abc&state={0}'
            Mock Invoke-HydrationOAuthTokenRequest { throw 'AADSTS50011: token refused' }

            { Get-HydrationTokenViaBrowser @script:signIn } | Should -Throw '*AADSTS50011*'

            $page = $script:browser.EndInvoke($script:browserRun)
            $page.Content | Should -Match 'Authentication failed'
            $page.Content | Should -Not -Match 'Authentication complete'
        }

        It 'Should stop without a token request when <Case>' -ForEach @(
            @{ Case = 'the state is wrong'; Path = '?code=abc&state=wrong'; Message = 'OAuth state mismatch*' }
            @{ Case = 'the user cancels'; Path = '?error=access_denied&error_description=cancelled&state={0}'; Message = 'Authorization failed: access_denied - cancelled' }
        ) {
            $script:paths = $Path

            { Get-HydrationTokenViaBrowser @script:signIn } | Should -Throw $Message

            $script:browser.EndInvoke($script:browserRun).Content | Should -Match 'Authentication failed'
            Should -Invoke Invoke-HydrationOAuthTokenRequest -Times 0
        }

        It 'Should show the sign-in address and keep waiting when no browser can be opened' {
            Mock Start-Process {
                $authUri = if ($FilePath -like 'https://*') { $FilePath } else { [string](@($ArgumentList)[0]) }
                Start-TestBrowser -AuthUri $authUri -Path '?code=abc&state={0}'
                throw 'No such file or directory'
            }

            (Get-HydrationTokenViaBrowser @script:signIn).access_token | Should -Be 'token-for-abc'

            Should -Invoke Write-Information -Times 1 -Exactly -ParameterFilter { "$MessageData" -like '*https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize*' }
        }
    }

    Context 'Connect-HydrationGraphViaBrowser' {
        BeforeEach {
            Mock Get-HydrationGraphEnvironmentInfo {
                @{
                    Endpoint      = 'https://graph.microsoft.com'
                    AuthorityHost = 'https://login.microsoftonline.com'
                }
            }
            Mock ConvertTo-HydrationOAuthScope { @('https://graph.microsoft.com/User.Read') }
            Mock Disconnect-MgGraph { }
        }

        It 'Should retry with a fresh browser sign-in when token connection fails' {
            $script:ConnectAttempts = 0
            $token = New-TestJwt -PayloadJson '{"tid":"12345678-1234-1234-1234-123456789abc"}'

            Mock Get-HydrationTokenViaBrowser { [pscustomobject]@{ access_token = $token } }
            Mock Connect-MgGraph {
                $script:ConnectAttempts++
                if ($script:ConnectAttempts -eq 1) {
                    throw 'browser token rejected'
                }
            }

            $result = Connect-HydrationGraphViaBrowser -TenantId 'organizations' -Scopes @('User.Read') -Environment Global

            $result.TenantId | Should -Be '12345678-1234-1234-1234-123456789abc'
            Should -Invoke Get-HydrationTokenViaBrowser -Times 2
            Should -Invoke Connect-MgGraph -Times 2
            Should -Invoke Disconnect-MgGraph -Times 2
        }

        It 'Should not retry indefinitely when fresh browser token connection fails' {
            Mock Get-HydrationTokenViaBrowser { [pscustomobject]@{ access_token = 'browser-access' } }
            Mock Connect-MgGraph { throw 'browser token rejected' }

            {
                Connect-HydrationGraphViaBrowser -TenantId '12345678-1234-1234-1234-123456789abc' -Scopes @('User.Read') -Environment Global
            } | Should -Throw

            Should -Invoke Get-HydrationTokenViaBrowser -Times 2
            Should -Invoke Connect-MgGraph -Times 2
            Should -Invoke Disconnect-MgGraph -Times 2
        }

        It 'Should fail tenantless browser auth when the connected token has no tenant claim' {
            Mock Get-HydrationTokenViaBrowser { [pscustomobject]@{ access_token = 'opaque-token' } }
            Mock Connect-MgGraph { }

            {
                Connect-HydrationGraphViaBrowser -TenantId 'organizations' -Scopes @('User.Read') -Environment Global
            } | Should -Throw '*Unable to determine the signed-in tenant ID*'

            Should -Invoke Get-HydrationTokenViaBrowser -Times 1
            Should -Invoke Connect-MgGraph -Times 1
            Should -Invoke Disconnect-MgGraph -Times 1
        }

        It 'Should pass forced consent to browser token acquisition when requested' {
            $token = New-TestJwt -PayloadJson '{"tid":"12345678-1234-1234-1234-123456789abc"}'
            Mock Get-HydrationTokenViaBrowser { [pscustomobject]@{ access_token = $token } }
            Mock Connect-MgGraph { }

            $result = Connect-HydrationGraphViaBrowser -TenantId 'organizations' -Scopes @('User.Read') -Environment Global -ForceConsent

            $result.TenantId | Should -Be '12345678-1234-1234-1234-123456789abc'
            Should -Invoke Get-HydrationTokenViaBrowser -Times 1 -ParameterFilter {
                $ForceConsent -eq $true
            }
        }

        It 'Should request offline_access and capture SecureString refresh token and expiry metadata' {
            $expUnix = [DateTimeOffset]::UtcNow.AddHours(1).ToUnixTimeSeconds()
            $token = New-TestJwt -PayloadJson "{`"tid`":`"12345678-1234-1234-1234-123456789abc`",`"exp`":$expUnix}"
            $script:capturedScopes = $null
            Mock Get-HydrationTokenViaBrowser {
                param($Scopes)
                $script:capturedScopes = $Scopes
                return [pscustomobject]@{
                    access_token  = $token
                    refresh_token = 'initial-refresh-token'
                    expires_in    = 3600
                }
            }
            Mock Connect-MgGraph { }

            $result = Connect-HydrationGraphViaBrowser -TenantId 'organizations' -Scopes @('User.Read') -Environment Global

            $script:capturedScopes | Should -Contain 'offline_access'
            $result.RefreshToken | Should -BeOfType [SecureString]
            ([System.Net.NetworkCredential]::new('', $result.RefreshToken).Password) | Should -Be 'initial-refresh-token'
            $result.TokenExpiresAt | Should -Be ([DateTimeOffset]::FromUnixTimeSeconds($expUnix))
            $result.TokenAuthorityHost | Should -Be 'https://login.microsoftonline.com'
            $result.TokenScopes | Should -Contain 'offline_access'
        }
    }

    Context 'Update-HydrationGraphTokenIfNeeded' {
        BeforeEach {
            Mock Disconnect-MgGraph { }
            Mock Connect-MgGraph { }
            Mock Get-MgContext {
                [pscustomobject]@{
                    TenantId    = '12345678-1234-1234-1234-123456789abc'
                    AuthType    = 'UserProvidedAccessToken'
                    Environment = 'Global'
                }
            }
            $script:HydrationState = @{
                Connected              = $true
                TenantId               = '12345678-1234-1234-1234-123456789abc'
                Environment            = 'Global'
                AccessToken            = $false
                AccessTokenAppOnly     = $false
                AccessTokenScopes      = @()
                RefreshToken           = (ConvertTo-TestSecureString -Value 'rt-1')
                TokenExpiresAt         = [DateTimeOffset]::UtcNow.AddMinutes(40)
                TokenRefreshRetryAfter = $null
                TokenAuthorityHost     = 'https://login.microsoftonline.com'
                TokenClientId          = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
                TokenScopes            = @('https://graph.microsoft.com/User.Read', 'offline_access')
            }
        }

        It 'Should do nothing when token is not within expiry buffer' {
            Mock Invoke-HydrationOAuthTokenRequest { throw 'Should not be called' }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300

            $refreshed | Should -BeFalse
            Should -Invoke Invoke-HydrationOAuthTokenRequest -Times 0
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should refresh access token, rotate refresh token, and reconnect Graph when nearing expiry' {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            $newExp = [DateTimeOffset]::UtcNow.AddMinutes(60).ToUnixTimeSeconds()
            $newJwt = New-TestJwt -PayloadJson "{`"tid`":`"12345678-1234-1234-1234-123456789abc`",`"exp`":$newExp}"
            $script:capturedRefreshBody = $null

            Mock Invoke-HydrationOAuthTokenRequest {
                param($Body)
                $script:capturedRefreshBody = $Body
                return [pscustomobject]@{
                    access_token  = $newJwt
                    refresh_token = 'rt-2'
                    expires_in    = 3600
                }
            }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300

            $refreshed | Should -BeTrue
            $script:capturedRefreshBody.grant_type | Should -Be 'refresh_token'
            $script:capturedRefreshBody.refresh_token | Should -Be 'rt-1'
            $script:capturedRefreshBody.scope | Should -Match 'offline_access'
            ([System.Net.NetworkCredential]::new('', $script:HydrationState.RefreshToken).Password) | Should -Be 'rt-2'
            $script:HydrationState.TokenExpiresAt | Should -Be ([DateTimeOffset]::FromUnixTimeSeconds($newExp))
            $script:HydrationState.TokenRefreshRetryAfter | Should -BeNullOrEmpty
            Should -Invoke Disconnect-MgGraph -Times 0
            Should -Invoke Connect-MgGraph -Times 1
        }

        It 'Should warn, back off briefly, and keep existing session intact on transient refresh failure' {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            Mock Invoke-HydrationOAuthTokenRequest { throw 'AADSTS70000: transient failure' }

            $first = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300 -WarningAction SilentlyContinue
            $second = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300 -WarningAction SilentlyContinue

            $first | Should -BeFalse
            $second | Should -BeFalse
            $script:HydrationState.RefreshToken | Should -Not -BeNullOrEmpty
            $script:HydrationState.TokenRefreshRetryAfter | Should -Not -BeNullOrEmpty
            Should -Invoke Invoke-HydrationOAuthTokenRequest -Times 1
            Should -Invoke Disconnect-MgGraph -Times 0
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should clear refresh token state when Entra returns invalid_grant in ErrorDetails' {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            Mock Invoke-HydrationOAuthTokenRequest {
                $err = [System.Management.Automation.ErrorRecord]::new(
                    [System.Net.Http.HttpRequestException]::new('Response status code does not indicate success: 400 (Bad Request).'),
                    'WebCmdletWebResponseException',
                    [System.Management.Automation.ErrorCategory]::InvalidOperation,
                    $null
                )
                $err.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":"invalid_grant","error_description":"AADSTS700082: The refresh token has expired due to inactivity."}')
                throw $err
            }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300 -WarningAction SilentlyContinue -WarningVariable refreshWarning

            "$refreshWarning" | Should -Match 'Sign in again'
            $refreshed | Should -BeFalse
            $script:HydrationState.RefreshToken | Should -BeNullOrEmpty
            $script:HydrationState.TokenRefreshRetryAfter | Should -BeNullOrEmpty
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should clear refresh token state when Entra returns invalid_grant in exception message' {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            Mock Invoke-HydrationOAuthTokenRequest { throw 'Token endpoint returned invalid_grant: token revoked' }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300 -WarningAction SilentlyContinue

            $refreshed | Should -BeFalse
            $script:HydrationState.RefreshToken | Should -BeNullOrEmpty
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should reject an already-expired refreshed token before reconnecting Graph' {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            $pastExp = [DateTimeOffset]::UtcNow.AddMinutes(-5).ToUnixTimeSeconds()
            $expiredJwt = New-TestJwt -PayloadJson "{`"tid`":`"12345678-1234-1234-1234-123456789abc`",`"exp`":$pastExp}"
            Mock Invoke-HydrationOAuthTokenRequest {
                return [pscustomobject]@{
                    access_token = $expiredJwt
                }
            }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300 -WarningAction SilentlyContinue

            $refreshed | Should -BeFalse
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should clear refresh state and skip refresh when live Graph context is missing or points to another tenant/auth type (<Case>)' -ForEach @(
            @{ Case = 'disconnected context'; Context = $null }
            @{ Case = 'different tenant'; Context = [pscustomobject]@{ TenantId = '99999999-9999-9999-9999-999999999999'; AuthType = 'UserProvidedAccessToken' } }
            @{ Case = 'different auth type'; Context = [pscustomobject]@{ TenantId = '12345678-1234-1234-1234-123456789abc'; AuthType = 'AppOnly' } }
        ) {
            $script:HydrationState.TokenExpiresAt = [DateTimeOffset]::UtcNow.AddMinutes(2)
            Mock Get-MgContext { $Context }
            Mock Invoke-HydrationOAuthTokenRequest { throw 'Should not be called' }

            $refreshed = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300

            $refreshed | Should -BeFalse
            $script:HydrationState.RefreshToken | Should -BeNullOrEmpty
            $script:HydrationState.TokenExpiresAt | Should -BeNullOrEmpty
            Should -Invoke Invoke-HydrationOAuthTokenRequest -Times 0
            Should -Invoke Connect-MgGraph -Times 0
        }

        It 'Should clear refresh token state when Set-HydrationConnectionState is called without a refresh token' {
            $null = Set-HydrationConnectionState -TenantId '12345678-1234-1234-1234-123456789abc' -Environment Global -AccessToken $true

            $script:HydrationState.RefreshToken | Should -BeNullOrEmpty
            $script:HydrationState.TokenExpiresAt | Should -BeNullOrEmpty
            $script:HydrationState.TokenRefreshRetryAfter | Should -BeNullOrEmpty
            Update-HydrationGraphTokenIfNeeded | Should -BeFalse
        }
    }
}
