#Requires -Modules Pester

BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '../..'
    Remove-Module -Name IntuneHydrationKit -Force -ErrorAction SilentlyContinue
    $script:TestModule = Import-Module (Join-Path $script:ModuleRoot 'IntuneHydrationKit.psd1') -Force -PassThru

    $script:TenantId = '11111111-2222-3333-4444-555555555555'
    $script:OtherTenantId = '99999999-8888-7777-6666-555555555555'
    $script:TestSignature = 'unsigned-test-signature-0f1e2d3c'

    function ConvertTo-TestBase64Url {
        param([string]$Text)

        [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }

    function New-TestJwt {
        param([hashtable]$Claims)

        $header = ConvertTo-TestBase64Url -Text '{"alg":"none","typ":"JWT"}'
        $payload = ConvertTo-TestBase64Url -Text ($Claims | ConvertTo-Json -Compress -Depth 5)
        return "$header.$payload.$script:TestSignature"
    }

    function ConvertTo-TestSecureString {
        param([string]$Value)

        ConvertTo-SecureString -String $Value -AsPlainText -Force
    }

    function ConvertFrom-TestSecureString {
        param([SecureString]$Value)

        [System.Net.NetworkCredential]::new('', $Value).Password
    }

    function Reset-TestConnectionState {
        & $script:TestModule {
            $script:HydrationState = @{
                Connected          = $false
                TenantId           = $null
                Environment        = $null
                AccessToken        = $false
                AccessTokenAppOnly = $false
                AccessTokenScopes  = @()
            }
            $script:GraphEndpoint = $null
        }
    }

    function Get-TestConnectionState {
        & $script:TestModule { $script:HydrationState }
    }

    function New-TestSettingsFile {
        param(
            [hashtable]$Authentication,
            [string]$TenantId = $script:TenantId,
            [string]$Name = 'settings.json'
        )

        $path = Join-Path $TestDrive $Name
        @{
            tenant         = @{ tenantId = $TenantId }
            authentication = $Authentication
            options        = @{ create = $true; delete = $false; verbose = $true }
            imports        = @{
                openIntuneBaseline    = $false
                complianceTemplates   = $false
                appProtection         = $false
                notificationTemplates = $false
                enrollmentProfiles    = $false
                dynamicGroups         = $false
                staticGroups          = $false
                deviceFilters         = $true
                conditionalAccess     = $false
                mobileApps            = $false
                cisBaselines          = $false
            }
            reporting      = @{
                outputPath = (Join-Path $TestDrive 'reports')
                formats    = @('markdown', 'json')
            }
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $path -Encoding utf8
        return $path
    }

    $script:AppOnlyToken = New-TestJwt -Claims @{
        tid   = $script:TenantId
        appid = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        roles = @('Organization.Read.All', 'DeviceManagementConfiguration.ReadWrite.All')
    }
}

Describe 'Connect-IntuneHydration with an access token' {
    BeforeEach {
        Reset-TestConnectionState
        Mock Connect-MgGraph { } -ModuleName IntuneHydrationKit
        Mock Disconnect-MgGraph { } -ModuleName IntuneHydrationKit
    }

    It 'connects once with the token when its tenant matches -TenantId' {
        Connect-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) 6>$null

        Should -Invoke Disconnect-MgGraph -ModuleName IntuneHydrationKit -Times 1 -Exactly
        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            (ConvertFrom-TestSecureString $AccessToken) -eq $script:AppOnlyToken -and
            $Environment -eq 'Global' -and
            $NoWelcome
        }
        $state = Get-TestConnectionState
        $state.Connected | Should -BeTrue
        $state.TenantId | Should -Be $script:TenantId
    }

    It 'matches the tenant ID without regard to case' {
        Connect-IntuneHydration -TenantId $script:TenantId.ToUpperInvariant() -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) -Environment USGov 6>$null

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $Environment -eq 'USGov' }
    }

    It 'throws AccessTokenTenantMismatch and connects nothing when the token is for another tenant' {
        $token = New-TestJwt -Claims @{ tid = $script:OtherTenantId; roles = @('Organization.Read.All') }

        $thrown = { Connect-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $token) 6>$null } |
            Should -Throw -ErrorId 'AccessTokenTenantMismatch,*' -PassThru

        $thrown.Exception.Message | Should -Not -BeLike "*$script:TestSignature*"
        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        Should -Invoke Disconnect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        (Get-TestConnectionState).Connected | Should -BeFalse
    }

    It 'throws AccessTokenTenantMismatch and connects nothing when the token <Case>' -ForEach @(
        @{ Case = 'has no tid claim'; Claims = @{ roles = @('Organization.Read.All') } }
        @{ Case = 'has a tid claim that is not a GUID'; Claims = @{ tid = 'contoso.onmicrosoft.com' } }
        @{ Case = 'is not a JWT'; Token = 'not-a-jwt' }
        @{ Case = 'has an undecodable payload'; Token = 'header.%%%.signature' }
    ) {
        $accessToken = if ($Claims) { New-TestJwt -Claims $Claims } else { $Token }

        { Connect-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $accessToken) 6>$null } |
            Should -Throw -ErrorId 'AccessTokenTenantMismatch,*'

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        Should -Invoke Disconnect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        (Get-TestConnectionState).Connected | Should -BeFalse
    }

    It 'reports GraphConnectionFailed and stays disconnected when Connect-MgGraph rejects the token' {
        Mock Connect-MgGraph { throw 'The access token has expired.' } -ModuleName IntuneHydrationKit

        { Connect-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) 6>$null } |
            Should -Throw -ErrorId 'GraphConnectionFailed,*'

        (Get-TestConnectionState).Connected | Should -BeFalse
    }
}

Describe 'Test-IntunePrerequisites after access token authentication' {
    BeforeAll {
        $script:RequiredScopes = @('Organization.Read.All', 'DeviceManagementConfiguration.ReadWrite.All')

        function Connect-TestAccessToken {
            param([hashtable]$Claims)

            $token = New-TestJwt -Claims $Claims
            Connect-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $token) 6>$null
        }

        function Invoke-TestPrerequisiteCheck {
            Test-IntunePrerequisites `
                -Imports @{ deviceFilters = $true; conditionalAccess = $false } `
                -RequiredScopes $script:RequiredScopes `
                -InformationVariable script:PrerequisiteMessages `
                -InformationAction SilentlyContinue `
                -WarningAction SilentlyContinue
        }
    }

    BeforeEach {
        Reset-TestConnectionState
        $script:PrerequisiteMessages = @()
        Mock Connect-MgGraph { } -ModuleName IntuneHydrationKit
        Mock Disconnect-MgGraph { } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            param($Uri)

            if ($Uri -like '*organization*') {
                return @{ value = @(@{ displayName = 'Contoso' }) }
            }
            if ($Uri -like '*subscribedSkus*') {
                return @{
                    value = @(@{
                            capabilityStatus = 'Enabled'
                            skuPartNumber    = 'EMS'
                            servicePlans     = @(@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' })
                        })
                }
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit
    }

    It 'skips delegated scope validation when Get-MgContext reports AuthType AppOnly' {
        Mock Get-MgContext { @{ AuthType = 'AppOnly'; Scopes = @() } } -ModuleName IntuneHydrationKit

        Invoke-TestPrerequisiteCheck | Should -BeTrue

        ($script:PrerequisiteMessages.MessageData -join "`n") | Should -Match 'App-only authentication detected'
    }

    It 'skips scope validation for a UserProvidedAccessToken context when the app-only token was recorded' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; Scopes = @() } } -ModuleName IntuneHydrationKit
        Connect-TestAccessToken -Claims @{ tid = $script:TenantId; roles = @('Organization.Read.All') }

        Invoke-TestPrerequisiteCheck | Should -BeTrue

        ($script:PrerequisiteMessages.MessageData -join "`n") | Should -Match 'App-only authentication detected'
    }

    It 'still validates scopes for the same context when no app-only token was recorded' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; Scopes = @() } } -ModuleName IntuneHydrationKit

        { Invoke-TestPrerequisiteCheck } | Should -Throw -ErrorId 'PrerequisiteCheckFailed,*'
    }

    It 'validates scopes again after a later interactive connection replaces the app-only token' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; Scopes = @() } } -ModuleName IntuneHydrationKit
        Mock Connect-HydrationGraphViaBrowser { [pscustomobject]@{ TenantId = $script:TenantId } } -ModuleName IntuneHydrationKit
        Connect-TestAccessToken -Claims @{ tid = $script:TenantId; roles = @('Organization.Read.All') }
        Connect-IntuneHydration -TenantId $script:TenantId -Interactive 6>$null

        { Invoke-TestPrerequisiteCheck } | Should -Throw -ErrorId 'PrerequisiteCheckFailed,*'
    }

    It 'uses the scp claim of a delegated token when Get-MgContext lists no scopes' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; Scopes = @() } } -ModuleName IntuneHydrationKit
        Connect-TestAccessToken -Claims @{ tid = $script:TenantId; scp = 'Organization.Read.All DeviceManagementConfiguration.ReadWrite.All' }

        Invoke-TestPrerequisiteCheck | Should -BeTrue
    }

    It 'validates the scopes of a delegated token even when the context has a client id and no account' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; ClientId = '11111111-1111-1111-1111-111111111111'; Account = $null; Scopes = @() } } -ModuleName IntuneHydrationKit
        Connect-TestAccessToken -Claims @{ tid = $script:TenantId; scp = 'Organization.Read.All' }

        { Invoke-TestPrerequisiteCheck } | Should -Throw -ErrorId 'PrerequisiteCheckFailed,*' -ExpectedMessage '*Missing required permission scopes*'
    }

    It 'raises the missing scope for a delegated token that lacks one' {
        Mock Get-MgContext { @{ AuthType = 'UserProvidedAccessToken'; Scopes = @() } } -ModuleName IntuneHydrationKit
        Connect-TestAccessToken -Claims @{ tid = $script:TenantId; scp = 'Organization.Read.All'; roles = @('SomeAppRole') }

        { Invoke-TestPrerequisiteCheck } | Should -Throw -ErrorId 'PrerequisiteCheckFailed,*' -ExpectedMessage '*Missing required permission scopes: DeviceManagementConfiguration.ReadWrite.All*'
    }
}

Describe 'Invoke-IntuneHydration with an access token' {
    BeforeEach {
        Reset-TestConnectionState
        $script:LogMessages = [System.Collections.Generic.List[string]]::new()
        Mock Initialize-HydrationLogging { } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog { $script:LogMessages.Add([string]$Message) } -ModuleName IntuneHydrationKit
        Mock Connect-MgGraph { } -ModuleName IntuneHydrationKit
        Mock Disconnect-MgGraph { } -ModuleName IntuneHydrationKit
        Mock Connect-HydrationGraphViaBrowser { throw 'Browser sign-in must not run in this test.' } -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites { $true } -ModuleName IntuneHydrationKit
        Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit
    }

    It 'runs a settings file in accessToken mode without writing the token to logs, output or reports' {
        $settingsPath = New-TestSettingsFile -Authentication @{ mode = 'accessToken'; environment = 'Global' }

        $output = Invoke-IntuneHydration -SettingsPath $settingsPath -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) *>&1

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            (ConvertFrom-TestSecureString $AccessToken) -eq $script:AppOnlyToken
        }
        $reports = @(Get-ChildItem -Path (Join-Path $TestDrive 'reports') -File)
        @($reports.Name | Sort-Object) | Should -Be @('Hydration-Summary.json', 'Hydration-Summary.md')
        $script:LogMessages.Count | Should -BeGreaterThan 0

        $written = @($script:LogMessages) + ($output | Out-String) + @($reports | ForEach-Object { Get-Content -Path $_.FullName -Raw })
        $written -join "`n" | Should -Not -BeLike "*$script:TestSignature*"
    }

    It 'stops before connecting when the token is for another tenant and keeps it out of the fatal-error log' {
        $settingsPath = New-TestSettingsFile -Authentication @{ mode = 'accessToken' }
        $token = New-TestJwt -Claims @{ tid = $script:OtherTenantId; roles = @('Organization.Read.All') }

        { Invoke-IntuneHydration -SettingsPath $settingsPath -AccessToken (ConvertTo-TestSecureString $token) 6>$null } |
            Should -Throw -ErrorId 'AccessTokenTenantMismatch,*'

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        @($script:LogMessages | Where-Object { $_ -like 'Fatal error:*' }).Count | Should -Be 1
        $script:LogMessages -join "`n" | Should -Not -BeLike "*$script:TestSignature*"
    }

    It 'keeps the token out of the fatal-error log when Connect-MgGraph fails' {
        Mock Connect-MgGraph { throw 'Connect-MgGraph rejected the token.' } -ModuleName IntuneHydrationKit
        $settingsPath = New-TestSettingsFile -Authentication @{ mode = 'accessToken' }

        { Invoke-IntuneHydration -SettingsPath $settingsPath -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) 6>$null } |
            Should -Throw -ErrorId 'GraphConnectionFailed,*'

        @($script:LogMessages | Where-Object { $_ -like 'Fatal error:*' }).Count | Should -Be 1
        $script:LogMessages -join "`n" | Should -Not -BeLike "*$script:TestSignature*"
    }

    It 'rejects a token in the settings file without repeating it' {
        $settingsPath = New-TestSettingsFile -Authentication @{ mode = 'accessToken'; accessToken = $script:AppOnlyToken }

        $thrown = try { Invoke-IntuneHydration -SettingsPath $settingsPath 6>$null } catch { $_ }

        $thrown.Exception.Message | Should -BeLike '*Unknown setting(s): root.authentication.accessToken.*'
        $thrown.Exception.Message | Should -Not -BeLike "*$script:AppOnlyToken*"
        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'requires -AccessToken for accessToken mode' {
        $settingsPath = New-TestSettingsFile -Authentication @{ mode = 'accessToken' }

        { Invoke-IntuneHydration -SettingsPath $settingsPath 6>$null } | Should -Throw -ErrorId 'AccessTokenRequired,*'

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'rejects -AccessToken with a <Mode> settings file' -ForEach @(
        @{ Mode = 'clientSecret'; Authentication = @{ mode = 'clientSecret'; clientId = 'app-id'; clientSecret = 'secret-value' } }
        @{ Mode = 'interactive'; Authentication = @{ mode = 'interactive' } }
    ) {
        $settingsPath = New-TestSettingsFile -Authentication $Authentication

        { Invoke-IntuneHydration -SettingsPath $settingsPath -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) 6>$null } |
            Should -Throw -ErrorId 'AccessTokenModeMismatch,*'

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 0 -Exactly
        Should -Invoke Connect-HydrationGraphViaBrowser -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'connects with the token in the AccessToken parameter set' {
        Invoke-IntuneHydration -TenantId $script:TenantId -AccessToken (ConvertTo-TestSecureString $script:AppOnlyToken) `
            -Create -DeviceFilters -ReportOutputPath (Join-Path $TestDrive 'parameter-reports') 6>$null | Out-Null

        Should -Invoke Connect-MgGraph -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            (ConvertFrom-TestSecureString $AccessToken) -eq $script:AppOnlyToken
        }
        Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -Times 1 -Exactly
    }
}

Describe 'Invoke-IntuneHydration.ps1 wrapper' {
    It 'accepts -AccessToken as a SecureString in the same parameter sets as the module function' {
        $wrapperParameter = (Get-Command (Join-Path $script:ModuleRoot 'Invoke-IntuneHydration.ps1')).Parameters['AccessToken']
        $moduleParameter = (Get-Command Invoke-IntuneHydration).Parameters['AccessToken']

        foreach ($parameter in @($wrapperParameter, $moduleParameter)) {
            $parameter.ParameterType | Should -Be ([SecureString])
            $setAttributes = @($parameter.Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] })
            @($setAttributes.ParameterSetName | Sort-Object) | Should -Be @('AccessToken', 'SettingsFile')
            ($setAttributes | Where-Object ParameterSetName -EQ 'AccessToken').Mandatory | Should -BeTrue
            ($setAttributes | Where-Object ParameterSetName -EQ 'SettingsFile').Mandatory | Should -BeFalse
        }
    }
}
