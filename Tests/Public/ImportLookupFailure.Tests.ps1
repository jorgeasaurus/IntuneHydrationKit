#Requires -Modules Pester

# A failed list of existing objects must never read as an empty tenant: on a rerun that would create
# a second copy of everything the first run imported. Runs every importer over the bundled templates.

BeforeDiscovery {
    $importers = @(
        @{ Name = 'Import-IntuneBaseline'; Parameters = @{ TenantId = '11111111-1111-1111-1111-111111111111' } }
        @{ Name = 'Import-CISBaseline'; Parameters = @{ TenantId = '11111111-1111-1111-1111-111111111111'; Platform = @('Linux') } }
        @{ Name = 'Import-IntuneCompliancePolicy'; Parameters = @{} }
        @{ Name = 'Import-IntuneAppProtectionPolicy'; Parameters = @{} }
        @{ Name = 'Import-IntuneDeviceFilter'; Parameters = @{} }
        @{ Name = 'Import-IntuneMobileApp'; Parameters = @{} }
        @{ Name = 'Import-IntuneConditionalAccessPolicy'; Parameters = @{} }
        @{ Name = 'Import-IntuneNotificationTemplate'; Parameters = @{} }
    )
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import when existing objects cannot be listed' {
    BeforeEach {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Start-Sleep -ModuleName IntuneHydrationKit
        Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
        Mock Get-HydrationEnabledServicePlan { @([pscustomobject]@{ ServicePlanName = 'AAD_PREMIUM_P2' }) } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            foreach ($item in $Items) { [pscustomobject]@{ Name = $item.Name; Action = 'Created'; Status = 'Success' } }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET') { throw 'Service unavailable' }
            return @{ id = 'new-id' }
        } -ModuleName IntuneHydrationKit
    }

    It '<Name> should fail the items and create nothing' -ForEach $importers {
        $result = @(& $Name @Parameters -Confirm:$false -WarningAction SilentlyContinue)

        $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
        $failed.Count | Should -BeGreaterThan 0
        $failed.Status | Select-Object -Unique | Should -Be 'Existing objects could not be read; not created to avoid a duplicate'
        $result.Action | Should -Not -Contain 'Created'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Import-IntuneBaseline should still skip policies read before a later page failed' {
        Mock Invoke-MgGraphRequest {
            if ($Uri -eq 'beta/deviceManagement/configurationPolicies') {
                return @{ value = @(@{ id = 'p1'; name = '[IHD] Win - OIB - SC - Microsoft OneDrive - D - Configuration - v3.2' }); '@odata.nextLink' = 'page2' }
            }
            if ($Uri -eq 'page2') { throw 'Service unavailable' }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneBaseline -TenantId '11111111-1111-1111-1111-111111111111' -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Status -eq 'Already exists' }).Name | Should -Be '[IHD] Win - OIB - SC - Microsoft OneDrive - D - Configuration - v3.2'
        @($result | Where-Object { $_.Action -eq 'Failed' }).Count | Should -BeGreaterThan 0
        # Endpoints that listed normally are still imported.
        @($result | Where-Object { $_.Action -eq 'Created' }).Count | Should -BeGreaterThan 0
    }

    It '<Name> should skip an item read before a later page failed' -ForEach @(
        @{ Name = 'Import-IntuneDeviceFilter' }
        @{ Name = 'Import-IntuneNotificationTemplate' }
    ) {
        $script:SeenName = @(& $Name -Confirm:$false -WarningAction SilentlyContinue)[0].Name
        Mock Invoke-MgGraphRequest {
            if ($Uri -eq 'page2') { throw 'Service unavailable' }
            return @{ value = @(@{ id = 'seen-id'; displayName = $script:SeenName; description = 'Imported by Intune Hydration Kit' }); '@odata.nextLink' = 'page2' }
        } -ModuleName IntuneHydrationKit

        $result = @(& $Name -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Skipped' }).Name | Should -Be $script:SeenName
        @($result | Where-Object { $_.Action -eq 'Failed' }).Count | Should -Be ($result.Count - 1)
        $result.Action | Should -Not -Contain 'Created'
    }

    It 'Import-IntuneCompliancePolicy should not create a second compliance script when scripts cannot be listed' {
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET' -and $Uri -like '*deviceComplianceScripts*') { throw 'Service unavailable' }
            if ($Method -eq 'GET') { return @{ value = @() } }
            return @{ id = 'new-id' }
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneCompliancePolicy -Platform Windows -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Be '[IHD] Windows Custom Compliance'
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }
}
