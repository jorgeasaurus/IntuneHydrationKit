#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../scripts/Repair-BaselineScopeTags.ps1
}

Describe 'Repair-BaselineScopeTags' {
    Context 'Connect-ScopeTagRepairGraph' {
        It 'Should connect with both required scopes when there is no context' {
            Mock Get-MgContext { $null }
            Mock Connect-MgGraph {}

            Connect-ScopeTagRepairGraph

            Should -Invoke Connect-MgGraph -Exactly 1 -ParameterFilter {
                $Scopes -contains 'DeviceManagementConfiguration.ReadWrite.All' -and
                $Scopes -contains 'DeviceManagementRBAC.Read.All' -and $NoWelcome
            }
        }

        It 'Should reconnect to the same tenant and cloud when a required scope is missing' {
            Mock Get-MgContext {
                [PSCustomObject]@{
                    Scopes      = @('DeviceManagementConfiguration.ReadWrite.All')
                    TenantId    = '11111111-1111-1111-1111-111111111111'
                    Environment = 'USGov'
                }
            }
            Mock Disconnect-MgGraph {}
            Mock Connect-MgGraph {}

            Connect-ScopeTagRepairGraph

            Should -Invoke Disconnect-MgGraph -Exactly 1
            Should -Invoke Connect-MgGraph -Exactly 1 -ParameterFilter {
                $TenantId -eq '11111111-1111-1111-1111-111111111111' -and
                $Environment -eq 'USGov' -and
                $Scopes -contains 'DeviceManagementRBAC.Read.All' -and $NoWelcome
            }
        }

        It 'Should stop without reconnecting when the session has no tenant to reconnect to' {
            Mock Get-MgContext { [PSCustomObject]@{ Scopes = @('DeviceManagementConfiguration.ReadWrite.All'); TenantId = $null } }
            Mock Disconnect-MgGraph {}
            Mock Connect-MgGraph {}

            { Connect-ScopeTagRepairGraph } | Should -Throw '*missing scopes*'

            Should -Invoke Disconnect-MgGraph -Exactly 0
            Should -Invoke Connect-MgGraph -Exactly 0
        }

        It 'Should reuse a context that already has the required scopes' {
            Mock Get-MgContext {
                [PSCustomObject]@{ Scopes = @('DeviceManagementConfiguration.ReadWrite.All', 'DeviceManagementRBAC.Read.All') }
            }
            Mock Disconnect-MgGraph {}
            Mock Connect-MgGraph {}

            Connect-ScopeTagRepairGraph

            Should -Invoke Connect-MgGraph -Exactly 0
            Should -Invoke Disconnect-MgGraph -Exactly 0
        }
    }

    Context 'Get-TenantScopeTagId' {
        It 'Should follow paging and return every scope tag ID' {
            Mock Invoke-MgGraphRequest {
                if ($Uri -eq 'next-page') {
                    return @{ value = @([PSCustomObject]@{ id = '5' }) }
                }

                return @{ value = @([PSCustomObject]@{ id = '0' }); '@odata.nextLink' = 'next-page' }
            }

            Get-TenantScopeTagId | Should -Be @('0', '5')
        }

        It 'Should throw when the Default scope tag is not in the list' {
            Mock Invoke-MgGraphRequest { @{ value = @() } }

            { Get-TenantScopeTagId } | Should -Throw '*Default scope tag*'
        }
    }

    Context 'Get-ScopeTagRepairCandidate' {
        BeforeEach {
            Mock Invoke-MgGraphRequest {
                @{
                    value = @(
                        [PSCustomObject]@{ id = 'managed'; name = '[IHD] CISv3 - EDGE - L1 - A'; description = 'Imported by Intune Hydration Kit'; roleScopeTagIds = @('2') }
                        [PSCustomObject]@{ id = 'legacy'; name = 'Custom prefix policy'; description = 'x - Imported by Intune-Hydration-Kit'; roleScopeTagIds = @('2') }
                        [PSCustomObject]@{ id = 'unmanaged'; name = 'Admin policy'; description = 'Made by hand'; roleScopeTagIds = @('2') }
                    )
                }
            }
        }

        It 'Should select only hydration kit policies by default' {
            (Get-ScopeTagRepairCandidate).id | Should -Be @('managed', 'legacy')
        }

        It 'Should include an explicitly selected unmanaged policy and nothing else' {
            (Get-ScopeTagRepairCandidate -PolicyId 'unmanaged').id | Should -Be 'unmanaged'
        }

        It 'Should include unmanaged policies when requested' {
            (Get-ScopeTagRepairCandidate -IncludeUnmanaged).Count | Should -Be 3
        }
    }

    Context 'Resolve-RepairedScopeTagId' {
        It 'Should fall back to the Default scope tag when every ID is missing' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @('2') -TenantScopeTagId @('0') | Should -Be @('0')
        }

        It 'Should keep valid IDs and drop missing ones' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @('0', '2', '5') -TenantScopeTagId @('0', '5') | Should -Be @('0', '5')
        }

        It 'Should return nothing when every ID exists in the tenant' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @('0', '2') -TenantScopeTagId @('0', '2') | Should -BeNullOrEmpty
        }

        It 'Should return nothing for a policy without scope tags' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @() -TenantScopeTagId @('0') | Should -BeNullOrEmpty
        }

        It 'Should remove an existing ID that is declared stale' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @('2') -TenantScopeTagId @('0', '2') -StaleScopeTagId @('2') | Should -Be @('0')
        }

        It 'Should never remove the Default scope tag' {
            Resolve-RepairedScopeTagId -CurrentScopeTagId @('0') -TenantScopeTagId @('0') -StaleScopeTagId @('0') | Should -BeNullOrEmpty
        }
    }

    Context 'Repair-ConfigurationPolicyScopeTag' {
        BeforeEach {
            $script:policy = [PSCustomObject]@{ id = 'p1'; name = '[IHD] CISv3 - EDGE - L1 - A'; roleScopeTagIds = @('2') }
        }

        It 'Should patch only roleScopeTagIds and verify the result' {
            Mock Invoke-MgGraphRequest { } -ParameterFilter { $Method -eq 'PATCH' }
            Mock Invoke-MgGraphRequest { @{ id = 'p1'; roleScopeTagIds = @('0') } } -ParameterFilter { $Method -eq 'GET' }

            $result = Repair-ConfigurationPolicyScopeTag -Policy $script:policy -TenantScopeTagId @('0')

            $result.Status | Should -Be 'Repaired'
            $result.Before | Should -Be '2'
            $result.After | Should -Be '0'
            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter {
                $Method -eq 'PATCH' -and
                $Uri -eq 'beta/deviceManagement/configurationPolicies/p1' -and
                (($Body | ConvertFrom-Json).PSObject.Properties.Name -join ',') -eq 'roleScopeTagIds' -and
                (@(($Body | ConvertFrom-Json).roleScopeTagIds) -join ',') -eq '0'
            }
        }

        It 'Should not call Graph for a policy that needs no repair' {
            Mock Invoke-MgGraphRequest { }
            $healthy = [PSCustomObject]@{ id = 'p2'; name = 'Healthy'; roleScopeTagIds = @('0') }

            Repair-ConfigurationPolicyScopeTag -Policy $healthy -TenantScopeTagId @('0') | Should -BeNullOrEmpty

            Should -Invoke Invoke-MgGraphRequest -Exactly 0
        }

        It 'Should report the planned change without writing under WhatIf' {
            Mock Invoke-MgGraphRequest { }

            $result = Repair-ConfigurationPolicyScopeTag -Policy $script:policy -TenantScopeTagId @('0') -WhatIf

            $result.Status | Should -Be 'WouldRepair'
            $result.After | Should -Be '0'
            Should -Invoke Invoke-MgGraphRequest -Exactly 0
        }

        It 'Should throw when the policy does not retain the repaired scope tags' {
            Mock Invoke-MgGraphRequest { } -ParameterFilter { $Method -eq 'PATCH' }
            Mock Invoke-MgGraphRequest { @{ id = 'p1'; roleScopeTagIds = @('2') } } -ParameterFilter { $Method -eq 'GET' }

            { Repair-ConfigurationPolicyScopeTag -Policy $script:policy -TenantScopeTagId @('0') } | Should -Throw '*expected*'
        }
    }

    Context 'Invoke-BaselineScopeTagRepair' {
        BeforeEach {
            Mock Connect-ScopeTagRepairGraph {}
            Mock Get-TenantScopeTagId { [string[]]@('0') }
        }

        It 'Should repair broken policies, skip healthy ones and report failures without stopping' {
            Mock Get-ScopeTagRepairCandidate {
                @(
                    [PSCustomObject]@{ id = 'ok'; name = 'Broken A'; roleScopeTagIds = @('2') }
                    [PSCustomObject]@{ id = 'healthy'; name = 'Healthy'; roleScopeTagIds = @('0') }
                    [PSCustomObject]@{ id = 'bad'; name = 'Broken B'; roleScopeTagIds = @('2') }
                )
            }
            Mock Invoke-MgGraphRequest { throw 'Forbidden' } -ParameterFilter { $Method -eq 'PATCH' -and $Uri -like '*/bad' }
            Mock Invoke-MgGraphRequest { } -ParameterFilter { $Method -eq 'PATCH' -and $Uri -like '*/ok' }
            Mock Invoke-MgGraphRequest { @{ roleScopeTagIds = @('0') } } -ParameterFilter { $Method -eq 'GET' }

            $results = @(Invoke-BaselineScopeTagRepair)

            $results.Count | Should -Be 2
            ($results | Where-Object Id -EQ 'ok').Status | Should -Be 'Repaired'
            ($results | Where-Object Id -EQ 'bad').Status | Should -Be 'Failed'
            ($results | Where-Object Id -EQ 'bad').Reason | Should -Match 'Forbidden'
        }

        It 'Should not write anything when no policy references a missing scope tag' {
            Mock Get-ScopeTagRepairCandidate { @([PSCustomObject]@{ id = 'healthy'; name = 'Healthy'; roleScopeTagIds = @('0') }) }
            Mock Invoke-MgGraphRequest { }
            Mock Write-Information { }

            Invoke-BaselineScopeTagRepair | Should -BeNullOrEmpty

            Should -Invoke Invoke-MgGraphRequest -Exactly 0
        }

        It 'Should not read policies when the scope tag list cannot be trusted' {
            Mock Get-TenantScopeTagId { throw 'incomplete list' }
            Mock Get-ScopeTagRepairCandidate { }

            { Invoke-BaselineScopeTagRepair } | Should -Throw '*incomplete list*'

            Should -Invoke Get-ScopeTagRepairCandidate -Exactly 0
        }
    }
}
