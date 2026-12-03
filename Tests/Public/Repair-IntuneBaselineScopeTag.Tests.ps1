#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Repair-IntuneBaselineScopeTag' {
    BeforeAll {
        $script:marker = 'Imported by Intune Hydration Kit'
        $script:policyListUri = 'beta/deviceManagement/configurationPolicies?*'
    }

    BeforeEach {
        Mock Get-MgContext { [PSCustomObject]@{ TenantId = '00000000-0000-0000-0000-000000000001' } } -ModuleName IntuneHydrationKit
        Mock Get-HydrationTenantScopeTagId { [string[]]@('0') } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest { throw 'Unexpected Graph call' } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'broken'; name = '[IHD] CISv3 - EDGE - L1 - A'; description = $marker; roleScopeTagIds = @('2') }
                @{ id = 'healthy'; name = '[IHD] Healthy'; description = $marker; roleScopeTagIds = @('0') }
                @{ id = 'unmanaged'; name = 'Admin policy'; description = 'Made by hand'; roleScopeTagIds = @('2') }
            )
        } -ModuleName IntuneHydrationKit -ParameterFilter { $Uri -like 'beta/deviceManagement/configurationPolicies?*' }
    }

    It 'Should be exported and support ShouldProcess' {
        $command = Get-Command Repair-IntuneBaselineScopeTag -Module IntuneHydrationKit
        $command | Should -Not -BeNullOrEmpty
        $command.Parameters.ContainsKey('WhatIf') | Should -BeTrue
    }

    It 'Should throw when not connected to Graph' {
        Mock Get-MgContext { $null } -ModuleName IntuneHydrationKit

        { Repair-IntuneBaselineScopeTag } | Should -Throw '*Not connected*'
        Should -Invoke Get-GraphPagedResults -ModuleName IntuneHydrationKit -Exactly 0
    }

    It 'Should stop before reading policies when scope tags cannot be read' {
        Mock Get-HydrationTenantScopeTagId { throw 'Forbidden' } -ModuleName IntuneHydrationKit

        { Repair-IntuneBaselineScopeTag } | Should -Throw '*DeviceManagementRBAC.Read.All*'
        Should -Invoke Get-GraphPagedResults -ModuleName IntuneHydrationKit -Exactly 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0
    }

    It 'Should pin the reconnect hint to the current tenant and cloud' {
        Mock Get-MgContext { [PSCustomObject]@{ TenantId = '11111111-1111-1111-1111-111111111111'; Environment = 'USGov' } } -ModuleName IntuneHydrationKit
        Mock Get-HydrationTenantScopeTagId { throw 'Forbidden' } -ModuleName IntuneHydrationKit

        { Repair-IntuneBaselineScopeTag } | Should -Throw '*-TenantId 11111111-1111-1111-1111-111111111111 *-Environment USGov*'
    }

    It 'Should omit the environment from the reconnect hint in the Global cloud' {
        Mock Get-MgContext { [PSCustomObject]@{ TenantId = '11111111-1111-1111-1111-111111111111'; Environment = 'Global' } } -ModuleName IntuneHydrationKit
        Mock Get-HydrationTenantScopeTagId { throw 'Forbidden' } -ModuleName IntuneHydrationKit

        $message = try { Repair-IntuneBaselineScopeTag } catch { $_.Exception.Message }

        $message | Should -Match '-TenantId 11111111-1111-1111-1111-111111111111 '
        $message | Should -Not -Match '-Environment'
    }

    It 'Should patch only roleScopeTagIds on managed policies that reference a missing tag' {
        Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'PATCH' }
        Mock Invoke-MgGraphRequest { @{ roleScopeTagIds = @('0') } } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' }

        $results = @(Repair-IntuneBaselineScopeTag)

        $results.Count | Should -Be 1
        $results[0].Id | Should -Be 'broken'
        $results[0].Before | Should -Be '2'
        $results[0].After | Should -Be '0'
        $results[0].Status | Should -Be 'Repaired'
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 1 -ParameterFilter {
            $Method -eq 'PATCH' -and
            $Uri -eq 'beta/deviceManagement/configurationPolicies/broken' -and
            (($Body | ConvertFrom-Json).PSObject.Properties.Name -join ',') -eq 'roleScopeTagIds' -and
            (@(($Body | ConvertFrom-Json).roleScopeTagIds) -join ',') -eq '0'
        }
    }

    It 'Should report planned changes without writing under WhatIf' {
        $results = @(Repair-IntuneBaselineScopeTag -WhatIf)

        $results.Count | Should -Be 1
        $results[0].Status | Should -Be 'WouldRepair'
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0
    }

    It 'Should include unmanaged policies only when asked' {
        (@(Repair-IntuneBaselineScopeTag -WhatIf -IncludeUnmanaged).Id | Sort-Object) | Should -Be @('broken', 'unmanaged')
        @(Repair-IntuneBaselineScopeTag -WhatIf -PolicyId 'unmanaged').Id | Should -Be 'unmanaged'
    }

    It 'Should leave an existing scope tag alone unless it is declared stale' {
        Mock Get-HydrationTenantScopeTagId { [string[]]@('0', '2') } -ModuleName IntuneHydrationKit
        Mock Write-Information { } -ModuleName IntuneHydrationKit

        @(Repair-IntuneBaselineScopeTag -WhatIf).Count | Should -Be 0
        @(Repair-IntuneBaselineScopeTag -WhatIf -StaleScopeTagId 2).Id | Should -Be 'broken'
    }

    It 'Should report a failed policy and continue with the rest' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'bad'; name = 'Broken B'; description = $marker; roleScopeTagIds = @('2') }
                @{ id = 'ok'; name = 'Broken A'; description = $marker; roleScopeTagIds = @('2') }
            )
        } -ModuleName IntuneHydrationKit -ParameterFilter { $Uri -like 'beta/deviceManagement/configurationPolicies?*' }
        Mock Invoke-MgGraphRequest { throw 'Forbidden' } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'PATCH' -and $Uri -like '*/bad' }
        Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'PATCH' -and $Uri -like '*/ok' }
        Mock Invoke-MgGraphRequest { @{ roleScopeTagIds = @('0') } } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' }

        $results = @(Repair-IntuneBaselineScopeTag)

        ($results | Where-Object Id -EQ 'bad').Status | Should -Be 'Failed'
        ($results | Where-Object Id -EQ 'bad').Reason | Should -Match 'Forbidden'
        ($results | Where-Object Id -EQ 'ok').Status | Should -Be 'Repaired'
    }

    It 'Should report Failed when the policy does not retain the repaired scope tags' {
        Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'PATCH' }
        Mock Invoke-MgGraphRequest { @{ roleScopeTagIds = @('2') } } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' }

        $results = @(Repair-IntuneBaselineScopeTag)

        $results[0].Status | Should -Be 'Failed'
        $results[0].Reason | Should -Match 'expected'
    }

    It 'Should write nothing when no policy references a missing scope tag' {
        Mock Get-HydrationTenantScopeTagId { [string[]]@('0', '2') } -ModuleName IntuneHydrationKit
        Mock Write-Information { } -ModuleName IntuneHydrationKit

        Repair-IntuneBaselineScopeTag | Should -BeNullOrEmpty

        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0
        Should -Invoke Write-Information -ModuleName IntuneHydrationKit -Exactly 1
    }
}
