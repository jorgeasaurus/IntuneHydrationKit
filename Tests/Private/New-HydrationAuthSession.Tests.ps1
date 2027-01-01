#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ManifestPath = Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1'
    Import-Module $script:ManifestPath -Force
}

Describe 'New-HydrationAuthSession' {
    Context 'Variant shapes and illegal-state prevention' {
        It 'Should construct a Disconnected session with no tenant or token properties' {
            $session = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession -Kind Disconnected
            }

            $session.Kind | Should -BeExactly 'Disconnected'
            $session.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.AuthSession'
            $session.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.AuthSession.Disconnected'
            $session.PSObject.Properties.Name | Should -Be @('Kind')
        }

        It 'Should construct an Interactive session with refresh metadata when present' {
            $expiresAt = [DateTimeOffset]::UtcNow.AddHours(1)
            $session = InModuleScope IntuneHydrationKit -Parameters @{ ExpiresAt = $expiresAt } {
                New-HydrationAuthSession `
                    -Kind Interactive `
                    -TenantId '12345678-1234-1234-1234-123456789abc' `
                    -Environment USGov `
                    -AccessTokenScopes @('Organization.Read.All', 'Group.ReadWrite.All') `
                    -HasRefreshToken $true `
                    -TokenExpiresAt $ExpiresAt `
                    -TokenAuthorityHost 'https://login.microsoftonline.us' `
                    -TokenClientId '14d82eec-204b-4c2f-b7e8-296a70dab67e'
            }

            $session.Kind | Should -BeExactly 'Interactive'
            $session.TenantId | Should -BeExactly '12345678-1234-1234-1234-123456789abc'
            $session.Environment | Should -BeExactly 'USGov'
            $session.AccessTokenScopes | Should -Be @('Organization.Read.All', 'Group.ReadWrite.All')
            $session.HasRefreshToken | Should -BeTrue
            $session.TokenExpiresAt | Should -Be $expiresAt
            $session.TokenAuthorityHost | Should -BeExactly 'https://login.microsoftonline.us'
            $session.TokenClientId | Should -BeExactly '14d82eec-204b-4c2f-b7e8-296a70dab67e'
            $session.PSObject.Properties['ClientId'] | Should -BeNullOrEmpty
        }

        It 'Should construct an AppOnly session without refresh-token properties' {
            $session = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession `
                    -Kind AppOnly `
                    -TenantId '12345678-1234-1234-1234-123456789abc' `
                    -Environment Global `
                    -ClientId 'app-client-id' `
                    -HasRefreshToken $true
            }

            $session.Kind | Should -BeExactly 'AppOnly'
            $session.TenantId | Should -BeExactly '12345678-1234-1234-1234-123456789abc'
            $session.ClientId | Should -BeExactly 'app-client-id'
            $session.PSObject.Properties['HasRefreshToken'] | Should -BeNullOrEmpty
            $session.PSObject.Properties['TokenExpiresAt'] | Should -BeNullOrEmpty
            $session.PSObject.Properties['TokenAuthorityHost'] | Should -BeNullOrEmpty
        }

        It 'Should construct a DelegatedToken session without ClientId or refresh properties' {
            $session = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession `
                    -Kind DelegatedToken `
                    -TenantId '12345678-1234-1234-1234-123456789abc' `
                    -AccessTokenScopes @('DeviceManagementConfiguration.ReadWrite.All')
            }

            $session.Kind | Should -BeExactly 'DelegatedToken'
            $session.Environment | Should -BeExactly 'Global'
            $session.AccessTokenScopes | Should -Be @('DeviceManagementConfiguration.ReadWrite.All')
            $session.PSObject.Properties['HasRefreshToken'] | Should -BeNullOrEmpty
            $session.PSObject.Properties['ClientId'] | Should -BeNullOrEmpty
        }

        It 'Should require TenantId for connected session kind <Kind>' -ForEach @(
            @{ Kind = 'Interactive' }
            @{ Kind = 'AppOnly' }
            @{ Kind = 'DelegatedToken' }
        ) {
            {
                InModuleScope IntuneHydrationKit -Parameters @{ SessionKind = $Kind } {
                    New-HydrationAuthSession -Kind $SessionKind
                }
            } | Should -Throw '*TenantId*'
        }

        It 'Should reject unknown AuthSession Kind values via ValidateSet' {
            {
                InModuleScope IntuneHydrationKit {
                    New-HydrationAuthSession -Kind 'ManagedIdentity'
                }
            } | Should -Throw
        }
    }

    Context 'PSTypeName binding, serialization, and double Import-Module -Force reload safety' {
        It 'Should bind to [PSTypeName] parameter and reject untyped PSCustomObjects' {
            function Test-AcceptAuthSession {
                param(
                    [Parameter(Mandatory)]
                    [PSTypeName('IntuneHydrationKit.AuthSession')]
                    [PSCustomObject]$Session
                )
                return $Session.Kind
            }

            $valid = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession -Kind DelegatedToken -TenantId '12345678-1234-1234-1234-123456789abc'
            }

            Test-AcceptAuthSession -Session $valid | Should -BeExactly 'DelegatedToken'
            { Test-AcceptAuthSession -Session ([pscustomobject]@{ Kind = 'DelegatedToken' }) } | Should -Throw
        }

        It 'Should survive double Import-Module -Force reload without type identity drift' {
            $beforeReload = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession -Kind Interactive -TenantId '12345678-1234-1234-1234-123456789abc' -Environment Global -HasRefreshToken $true
            }

            Import-Module $script:ManifestPath -Force
            Import-Module $script:ManifestPath -Force

            $dispatchResult = InModuleScope IntuneHydrationKit -Parameters @{ Session = $beforeReload } {
                function Test-PostReloadAuthSession {
                    param(
                        [Parameter(Mandatory)]
                        [PSTypeName('IntuneHydrationKit.AuthSession')]
                        [PSCustomObject]$InputSession
                    )
                    # exhaustive: AuthSession
                    switch ($InputSession.Kind) {
                        'Disconnected' { return 'disconnected' }
                        'Interactive' { return "interactive:$($InputSession.TenantId)" }
                        'AppOnly' { return "apponly:$($InputSession.TenantId)" }
                        'DelegatedToken' { return "delegated:$($InputSession.TenantId)" }
                    }
                }
                Test-PostReloadAuthSession -InputSession $Session
            }

            $dispatchResult | Should -BeExactly 'interactive:12345678-1234-1234-1234-123456789abc'
        }

        It 'Should serialize cleanly to JSON without leaking PSTypeName' {
            $session = InModuleScope IntuneHydrationKit {
                New-HydrationAuthSession -Kind AppOnly -TenantId '12345678-1234-1234-1234-123456789abc' -ClientId 'client-1'
            }

            $json = $session | ConvertTo-Json -Depth 5 -Compress
            $parsed = $json | ConvertFrom-Json -AsHashtable
            $parsed.ContainsKey('PSTypeName') | Should -BeFalse
            $parsed['Kind'] | Should -BeExactly 'AppOnly'
            $parsed['ClientId'] | Should -BeExactly 'client-1'
        }
    }

    Context 'State owner integration with Set-HydrationConnectionState' {
        It 'Should initialize module state with a Disconnected AuthSession and transition cleanly on connect/disconnect' {
            Import-Module $script:ManifestPath -Force

            $initial = InModuleScope IntuneHydrationKit { $script:HydrationState.AuthSession }
            $initial.Kind | Should -BeExactly 'Disconnected'
            $initial.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.AuthSession'

            $connected = InModuleScope IntuneHydrationKit {
                $null = Set-HydrationConnectionState `
                    -TenantId '12345678-1234-1234-1234-123456789abc' `
                    -Environment USGov `
                    -ClientId 'app-123'
                $script:HydrationState.AuthSession
            }
            $connected.Kind | Should -BeExactly 'AppOnly'
            $connected.ClientId | Should -BeExactly 'app-123'
            $connected.Environment | Should -BeExactly 'USGov'

            $disconnected = InModuleScope IntuneHydrationKit {
                $null = Set-HydrationConnectionState -Disconnect
                [pscustomobject]@{
                    Connected          = $script:HydrationState.Connected
                    TenantId           = $script:HydrationState.TenantId
                    Environment        = $script:HydrationState.Environment
                    AccessToken        = $script:HydrationState.AccessToken
                    AccessTokenAppOnly = $script:HydrationState.AccessTokenAppOnly
                    AccessTokenScopes  = @($script:HydrationState.AccessTokenScopes)
                    AuthSession        = $script:HydrationState.AuthSession
                }
            }
            $disconnected.Connected | Should -BeFalse
            $disconnected.TenantId | Should -BeNullOrEmpty
            $disconnected.Environment | Should -BeNullOrEmpty
            $disconnected.AccessToken | Should -BeFalse
            $disconnected.AccessTokenAppOnly | Should -BeFalse
            $disconnected.AccessTokenScopes | Should -BeNullOrEmpty
            $disconnected.AuthSession.Kind | Should -BeExactly 'Disconnected'
            $disconnected.AuthSession.PSObject.Properties['TenantId'] | Should -BeNullOrEmpty
        }

        It 'Should keep AuthSession synchronized across Update-HydrationGraphTokenIfNeeded refresh and invalid_grant failure' {
            Import-Module $script:ManifestPath -Force

            $initialExpiry = [DateTimeOffset]::UtcNow.AddMinutes(2)
            $refreshedExpiry = [DateTimeOffset]::UtcNow.AddMinutes(55)
            $refreshedExpiryUnix = $refreshedExpiry.ToUnixTimeSeconds()
            $header = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"alg":"none"}')).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("{`"exp`":$refreshedExpiryUnix}")).TrimEnd('=').Replace('+', '-').Replace('/', '_')
            $refreshedJwt = "$header.$payload."

            Mock Get-MgContext {
                [pscustomobject]@{
                    TenantId = '12345678-1234-1234-1234-123456789abc'
                    AuthType = 'UserProvidedAccessToken'
                }
            } -ModuleName IntuneHydrationKit
            Mock Connect-MgGraph { } -ModuleName IntuneHydrationKit
            Mock Invoke-HydrationOAuthTokenRequest {
                [pscustomobject]@{
                    access_token  = $refreshedJwt
                    refresh_token = 'rotated-refresh-token'
                }
            } -ModuleName IntuneHydrationKit

            $afterRefresh = InModuleScope IntuneHydrationKit -Parameters @{ InitialExpiry = $initialExpiry } {
                $initialRefresh = [System.Security.SecureString]::new()
                foreach ($char in 'initial-refresh'.ToCharArray()) {
                    $initialRefresh.AppendChar($char)
                }
                $initialRefresh.MakeReadOnly()
                $null = Set-HydrationConnectionState `
                    -TenantId '12345678-1234-1234-1234-123456789abc' `
                    -Environment Global `
                    -RefreshToken $initialRefresh `
                    -TokenExpiresAt $InitialExpiry `
                    -TokenAuthorityHost 'https://login.microsoftonline.com' `
                    -TokenClientId '14d82eec-204b-4c2f-b7e8-296a70dab67e' `
                    -TokenScopes @('https://graph.microsoft.com/User.Read', 'offline_access')

                $didRefresh = Update-HydrationGraphTokenIfNeeded -BufferSeconds 300
                [pscustomobject]@{
                    DidRefresh  = $didRefresh
                    AuthSession = $script:HydrationState.AuthSession
                }
            }

            $afterRefresh.DidRefresh | Should -BeTrue
            $afterRefresh.AuthSession.Kind | Should -BeExactly 'Interactive'
            $afterRefresh.AuthSession.HasRefreshToken | Should -BeTrue
            $afterRefresh.AuthSession.TokenExpiresAt.ToUnixTimeSeconds() | Should -Be $refreshedExpiryUnix

            Mock Invoke-HydrationOAuthTokenRequest {
                throw 'AADSTS70000: invalid_grant refresh token revoked'
            } -ModuleName IntuneHydrationKit

            $afterRevoke = InModuleScope IntuneHydrationKit {
                $didRefresh = Update-HydrationGraphTokenIfNeeded -Force -WarningAction SilentlyContinue
                [pscustomobject]@{
                    DidRefresh  = $didRefresh
                    AuthSession = $script:HydrationState.AuthSession
                }
            }

            $afterRevoke.DidRefresh | Should -BeFalse
            $afterRevoke.AuthSession.Kind | Should -BeExactly 'Interactive'
            $afterRevoke.AuthSession.HasRefreshToken | Should -BeFalse
        }
    }
}
