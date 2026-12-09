#Requires -Modules Pester

# The tenant guard (Assert-SmokeTenant.ps1), the OIDC token exchange (Get-SmokeGraphToken.ps1) and the two
# together (Get-SmokeGuardedToken.ps1). Graph and Entra are mocked; tokens are unsigned and made here.

BeforeAll {
    $script:ScriptDir = Join-Path $PSScriptRoot '../../scripts/smoke'
    Import-Module (Join-Path $script:ScriptDir 'SmokeTenant.psm1') -Force

    $script:TenantId = '0e3028c5-ada7-4d5d-b767-eea5ff7417b5'
    $script:ClientId = '11111111-2222-3333-4444-555555555555'
    $script:GuardTestRequestToken = [guid]::NewGuid().ToString('N')
    $script:Roles = @(Get-SmokeRequiredRole)

    function New-TestToken {
        param([hashtable]$Claims)

        $encode = { param($Text) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_') }
        $token = "$(& $encode '{"alg":"none","typ":"JWT"}').$(& $encode ($Claims | ConvertTo-Json -Compress)).signature"
        return ConvertTo-SecureString -String $token -AsPlainText -Force
    }

    function New-Claim {
        param([hashtable]$Change = @{}, [string[]]$Remove = @())

        $claims = @{ tid = $script:TenantId; appid = $script:ClientId; azp = $script:ClientId; roles = $script:Roles }
        foreach ($key in $Change.Keys) { $claims[$key] = $Change[$key] }
        foreach ($key in $Remove) { $claims.Remove($key) }
        return $claims
    }

    function Invoke-Guard {
        param($Token, [string]$Configured = $script:TenantId, [string]$Client = $script:ClientId)

        $parameters = @{ ExpectedTenantId = $script:TenantId; ConfiguredTenantId = $Configured; ClientId = $Client }
        if ($Token) { $parameters.AccessToken = $Token }
        $global:LASTEXITCODE = 0
        $output = & (Join-Path $script:ScriptDir 'Assert-SmokeTenant.ps1') @parameters 6>&1 | Out-String
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    # Mock bodies run in a child scope of the script under test, so they read these by unqualified names.
    $script:GuardTestOrganizations = @(@{ id = $script:TenantId })
    $script:GuardTestOrganizationError = $null
    $script:GuardTestOrganizationCalls = [System.Collections.Generic.List[string]]::new()
    Mock Invoke-RestMethod {
        Set-StrictMode -Off
        if ($GuardTestOrganizationError) { throw $GuardTestOrganizationError }
        $GuardTestOrganizationCalls.Add($Uri)
        [pscustomobject]@{ value = @($GuardTestOrganizations | ForEach-Object { [pscustomobject]$_ }) }
    } -ModuleName SmokeTenant
}

Describe 'Assert-SmokeTenant' {
    BeforeEach {
        $script:GuardTestOrganizations = @(@{ id = $script:TenantId })
        $script:GuardTestOrganizationError = $null
        $script:GuardTestOrganizationCalls = [System.Collections.Generic.List[string]]::new()
    }

    It 'Passes for the right tenant, client and permissions' {
        $result = Invoke-Guard -Token (New-TestToken -Claims (New-Claim))

        $result.ExitCode | Should -Be 0
        $GuardTestOrganizationCalls | Should -HaveCount 1
        Should -Invoke Invoke-RestMethod -ModuleName SmokeTenant -Times 1 -ParameterFilter { $Uri -eq 'https://graph.microsoft.com/v1.0/organization?$select=id' -and $Method -eq 'GET' }
    }

    It 'Checks only the tenant variable when no token is given' {
        (Invoke-Guard -Token $null).ExitCode | Should -Be 0
        (Invoke-Guard -Token $null -Configured '99999999-9999-9999-9999-999999999999').ExitCode | Should -Be 1
        $GuardTestOrganizationCalls | Should -HaveCount 0
    }

    It 'Fails when <Case>' -ForEach @(
        @{ Case = 'the tenant variable is empty'; Configured = ''; Claims = @{} ; Remove = @() }
        @{ Case = 'the tenant variable is another tenant'; Configured = '99999999-9999-9999-9999-999999999999'; Claims = @{}; Remove = @() }
        @{ Case = 'the token is for another tenant'; Claims = @{ tid = '99999999-9999-9999-9999-999999999999' }; Remove = @() }
        @{ Case = 'the token has no tid'; Claims = @{}; Remove = @('tid') }
        @{ Case = 'the appid is another app'; Claims = @{ appid = '99999999-9999-9999-9999-999999999999' }; Remove = @() }
        @{ Case = 'the azp is another app'; Claims = @{ azp = '99999999-9999-9999-9999-999999999999' }; Remove = @() }
        @{ Case = 'neither appid nor azp is present'; Claims = @{}; Remove = @('appid', 'azp') }
        @{ Case = 'roles is missing'; Claims = @{}; Remove = @('roles') }
        @{ Case = 'one role is missing'; Claims = @{ roles = @($script:Roles | Select-Object -Skip 1) }; Remove = @() }
    ) {
        $configured = if ($null -ne $Configured) { $Configured } else { $script:TenantId }
        $result = Invoke-Guard -Token (New-TestToken -Claims (New-Claim -Change $Claims -Remove $Remove)) -Configured $configured

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '::error title=Tenant guard::'
    }

    It 'Fails for a token that is not a JWT, without printing it' {
        $notAToken = "not-a-token-$([guid]::NewGuid().ToString('N'))"

        $result = Invoke-Guard -Token (ConvertTo-SecureString -String $notAToken -AsPlainText -Force)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Not -Match $notAToken
    }

    It 'Fails when /organization returns <Count> organizations' -ForEach @(
        @{ Count = 0; Organizations = @() }
        @{ Count = 2; Organizations = @(@{ id = '0e3028c5-ada7-4d5d-b767-eea5ff7417b5' }, @{ id = '99999999-9999-9999-9999-999999999999' }) }
    ) {
        $script:GuardTestOrganizations = $Organizations

        (Invoke-Guard -Token (New-TestToken -Claims (New-Claim))).ExitCode | Should -Be 1
    }

    It 'Fails when /organization is another tenant' {
        $script:GuardTestOrganizations = @(@{ id = '99999999-9999-9999-9999-999999999999' })

        (Invoke-Guard -Token (New-TestToken -Claims (New-Claim))).ExitCode | Should -Be 1
    }

    It 'Fails when /organization returns an HTTP error' {
        $exception = [System.Exception]::new('Response status code does not indicate success: 403 (Forbidden).')
        $exception | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::Forbidden })
        $script:GuardTestOrganizationError = [System.Management.Automation.ErrorRecord]::new($exception, 'Forbidden', 'NotSpecified', $null)

        $result = Invoke-Guard -Token (New-TestToken -Claims (New-Claim))

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'GET /organization failed'
    }

    It 'Passes with extra roles but warns' {
        $result = Invoke-Guard -Token (New-TestToken -Claims (New-Claim -Change @{ roles = $script:Roles + 'Directory.ReadWrite.All' }))

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match '::warning title=Tenant guard::.*Directory\.ReadWrite\.All'
    }
}

Describe 'Get-SmokeGraphToken' {
    BeforeAll {
        # Values made at run time, so the repository holds nothing shaped like a token.
        $script:GuardTestOidcToken = "oidc.$([guid]::NewGuid().ToString('N'))"
        $script:GuardTestGraphToken = "graph.$([guid]::NewGuid().ToString('N'))"
        Mock Invoke-RestMethod {
            Set-StrictMode -Off
            if ($Method -eq 'Get') { return [pscustomobject]@{ value = $GuardTestOidcToken } }
            return [pscustomobject]@{ access_token = $GuardTestGraphToken; expires_in = 3599 }
        }
    }

    BeforeEach {
        $env:ACTIONS_ID_TOKEN_REQUEST_URL = 'https://token.actions.example/request?api-version=2.0'
        $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN = $script:GuardTestRequestToken
    }

    AfterEach {
        Remove-Item env:ACTIONS_ID_TOKEN_REQUEST_URL, env:ACTIONS_ID_TOKEN_REQUEST_TOKEN -ErrorAction SilentlyContinue
    }

    It 'Exchanges the GitHub OIDC token for a Graph token in the expected tenant' {
        $output = & (Join-Path $script:ScriptDir 'Get-SmokeGraphToken.ps1') -TenantId $script:TenantId -ClientId $script:ClientId 6>&1
        $token = @($output | Where-Object { $_ -is [securestring] })
        $hostLines = @($output | Where-Object { $_ -isnot [securestring] } | ForEach-Object { "$_" })

        $token | Should -HaveCount 1
        [System.Net.NetworkCredential]::new('', $token[0]).Password | Should -BeExactly $script:GuardTestGraphToken
        Should -Invoke Invoke-RestMethod -Times 1 -ParameterFilter {
            $Method -eq 'Get' -and $Uri -eq 'https://token.actions.example/request?api-version=2.0&audience=api://AzureADTokenExchange' -and $Headers.Authorization -eq "bearer $($script:GuardTestRequestToken)"
        }
        Should -Invoke Invoke-RestMethod -Times 1 -ParameterFilter {
            $Method -eq 'Post' -and $Uri -eq "https://login.microsoftonline.com/$($script:TenantId)/oauth2/v2.0/token" -and
            $Body.client_id -eq $script:ClientId -and $Body.grant_type -eq 'client_credentials' -and $Body.scope -eq 'https://graph.microsoft.com/.default' -and
            $Body.client_assertion -eq $script:GuardTestOidcToken -and $Body.client_assertion_type -eq 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
        }
        $hostLines | Should -Contain "::add-mask::$($script:GuardTestOidcToken)"
        $hostLines | Should -Contain "::add-mask::$($script:GuardTestGraphToken)"
        @($hostLines | Where-Object { $_ -notlike '::add-mask::*' -and ($_ -match [regex]::Escape($script:GuardTestGraphToken) -or $_ -match [regex]::Escape($script:GuardTestOidcToken)) }) | Should -HaveCount 0
        $hostLines | Should -Contain 'Graph token minted for the smoke app, expires_in 3599 s.'
    }

    It 'Throws without the OIDC request variables of a job with id-token: write' {
        Remove-Item env:ACTIONS_ID_TOKEN_REQUEST_TOKEN

        { & (Join-Path $script:ScriptDir 'Get-SmokeGraphToken.ps1') -TenantId $script:TenantId -ClientId $script:ClientId } | Should -Throw '*id-token: write*'
        Should -Invoke Invoke-RestMethod -Times 0
    }
}

Describe 'Get-SmokeGuardedToken' {
    BeforeEach {
        $env:EXPECTED_TENANT_ID = $script:TenantId
        $env:SMOKE_TENANT_ID = $script:TenantId
        $env:SMOKE_CLIENT_ID = $script:ClientId
        $env:ACTIONS_ID_TOKEN_REQUEST_URL = 'https://token.actions.example/request'
        $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN = $script:GuardTestRequestToken
        $script:GuardTestOrganizations = @(@{ id = $script:TenantId })
        $script:GuardTestOrganizationError = $null
        Mock Invoke-RestMethod { [pscustomobject]@{ value = 'oidc' } } -ParameterFilter { $Method -eq 'Get' }
        Mock Invoke-RestMethod { [pscustomobject]@{ access_token = [System.Net.NetworkCredential]::new('', $GuardTestMintedToken).Password; expires_in = 60 } } -ParameterFilter { $Method -eq 'Post' }
    }

    AfterEach {
        Remove-Item env:EXPECTED_TENANT_ID, env:SMOKE_TENANT_ID, env:SMOKE_CLIENT_ID, env:ACTIONS_ID_TOKEN_REQUEST_URL, env:ACTIONS_ID_TOKEN_REQUEST_TOKEN -ErrorAction SilentlyContinue
    }

    It 'Returns the token when the guard passes' {
        $script:GuardTestMintedToken = New-TestToken -Claims (New-Claim)

        $guarded = & (Join-Path $script:ScriptDir 'Get-SmokeGuardedToken.ps1') 6>$null

        [System.Net.NetworkCredential]::new('', $guarded).Password | Should -BeExactly ([System.Net.NetworkCredential]::new('', $script:GuardTestMintedToken).Password)
    }

    It 'Throws when the guard fails, so no step can use the token' {
        $script:GuardTestMintedToken = New-TestToken -Claims (New-Claim -Change @{ tid = '99999999-9999-9999-9999-999999999999' })

        { & (Join-Path $script:ScriptDir 'Get-SmokeGuardedToken.ps1') 6>$null } | Should -Throw '*tenant guard failed*'
    }
}
