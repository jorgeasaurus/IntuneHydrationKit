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
        @{ Name = 'Import-IntuneRemediation'; Parameters = @{} }
        @{ Name = 'Import-IntuneWindowsUpdatePolicy'; Parameters = @{} }
    )

    $deleteImporters = @(
        @{ Name = 'Import-IntuneBaseline'; Parameters = @{ TenantId = '11111111-1111-1111-1111-111111111111'; RemoveExisting = $true } }
        @{ Name = 'Import-CISBaseline'; Parameters = @{ TenantId = '11111111-1111-1111-1111-111111111111'; Platform = @('Linux'); RemoveExisting = $true } }
        @{ Name = 'Import-IntuneCompliancePolicy'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneAppProtectionPolicy'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneEnrollmentProfile'; Parameters = @{ Platform = @('Windows'); RemoveExisting = $true } }
        @{ Name = 'Import-IntuneDeviceFilter'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneMobileApp'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneConditionalAccessPolicy'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneNotificationTemplate'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneRemediation'; Parameters = @{ RemoveExisting = $true } }
        @{ Name = 'Import-IntuneWindowsUpdatePolicy'; Parameters = @{ RemoveExisting = $true } }
    )

    $null = $importers.Count
    $null = $deleteImporters.Count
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
        Mock Test-WindowsRemediationLicense { $true } -ModuleName IntuneHydrationKit
        Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
        Mock Get-HydrationEnabledServicePlan { @([pscustomobject]@{ ServicePlanName = 'AAD_PREMIUM_P2' }) } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            foreach ($item in $Items) { [pscustomobject]@{ Name = $item.Name; Action = 'Created'; Status = 'Success' } }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET') { throw 'Service unavailable' }
            return @{ id = 'new-id' }
        } -ModuleName IntuneHydrationKit
    }

    It '<Name> should read the list again after a transient error' -ForEach @(
        @{ Name = 'Import-IntuneCompliancePolicy' }
        @{ Name = 'Import-IntuneAppProtectionPolicy' }
        @{ Name = 'Import-IntuneDeviceFilter' }
        @{ Name = 'Import-IntuneMobileApp' }
        @{ Name = 'Import-IntuneWindowsUpdatePolicy' }
    ) {
        $script:failedOnce = @{}
        Mock Invoke-MgGraphRequest {
            if ($Method -ne 'GET') { return @{ id = 'new-id' } }
            if (-not $script:failedOnce[$Uri]) {
                $script:failedOnce[$Uri] = $true
                throw [System.Net.Http.HttpRequestException]::new('Service unavailable', $null, [System.Net.HttpStatusCode]::ServiceUnavailable)
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $result = @(& $Name -Confirm:$false -WarningAction SilentlyContinue)

        $script:failedOnce.Count | Should -BeGreaterThan 0
        $result.Action | Should -Contain 'Created'
        $result.Action | Should -Not -Contain 'Failed'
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
        @{ Name = 'Import-IntuneWindowsUpdatePolicy' }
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

    It 'Import-IntuneCompliancePolicy should not create a second compliance script when scripts cannot be listed (<Platform>)' -ForEach @(
        @{ Platform = 'Windows'; ExpectedName = '[IHD] Windows Custom Compliance' }
        @{ Platform = 'macOS'; ExpectedName = '[IHD] macOS Custom Compliance' }
    ) {
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET' -and $Uri -like '*deviceComplianceScripts*') { throw 'Service unavailable' }
            if ($Method -eq 'GET') { return @{ value = @() } }
            return @{ id = 'new-id' }
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneCompliancePolicy -Platform $Platform -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Be $ExpectedName
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }
}

Describe 'Delete mode when existing objects cannot be listed' {
    BeforeEach {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Start-Sleep -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            foreach ($item in $Items) { [pscustomobject]@{ Name = $item.Name; Type = $ResultType; Action = 'Deleted'; Status = 'Success' } }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'GET') { throw 'Service unavailable' }
            return @{}
        } -ModuleName IntuneHydrationKit
    }

    It '<Name> should report Failed instead of zero failures when listing fails in delete mode' -ForEach $deleteImporters {
        $result = @(& $Name @Parameters -Confirm:$false -WarningAction SilentlyContinue)

        $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
        $failed.Count | Should -BeGreaterThan 0
        foreach ($entry in $failed) {
            $entry.Status | Should -BeLike 'Existing objects could not be read; delete incomplete*'
        }
        $result.Action | Should -Not -Contain 'Deleted'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -eq 'DELETE' }
    }

    It '<Name> should still report Failed in WhatIf delete mode when listing fails' -ForEach $deleteImporters {
        $result = @(& $Name @Parameters -WhatIf -WarningAction SilentlyContinue)

        $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
        $failed.Count | Should -BeGreaterThan 0
        $result.Action | Should -Not -Contain 'WouldDelete'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'Import-IntuneBaseline should delete from healthy endpoints and report Failed for a failed endpoint' {
        Mock Invoke-MgGraphRequest {
            if ($Uri -like '*deviceConfigurations*') { throw 'Service unavailable' }
            if ($Uri -like '*configurationPolicies*') {
                return @{ value = @(@{ id = 'p1'; name = '[IHD] Win - OIB - SC - Microsoft OneDrive - D - Configuration - v3.2'; description = 'Imported by Intune Hydration Kit' }) }
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneBaseline -TenantId '11111111-1111-1111-1111-111111111111' -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Deleted' }).Name | Should -Contain '[IHD] Win - OIB - SC - Microsoft OneDrive - D - Configuration - v3.2'
        @($result | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Contain 'beta/deviceManagement/deviceConfigurations'
    }

    It 'Import-IntuneMobileApp should delete page-1 matches and report Failed when page 2 fails' {
        Mock Invoke-MgGraphRequest {
            if ($Uri -eq 'page2') { throw 'Service unavailable' }
            return @{
                value             = @(@{ id = 'app-1'; displayName = 'Microsoft 365 Apps for Windows - [IHD]'; notes = 'Imported by Intune Hydration Kit' })
                '@odata.nextLink' = 'page2'
            }
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneMobileApp -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Deleted' }).Name | Should -Be 'Microsoft 365 Apps for Windows - [IHD]'
        @($result | Where-Object { $_.Action -eq 'Failed' }).Count | Should -Be 1
    }

    It 'Import-IntuneConditionalAccessPolicy should report Failed when the follow-up list pass fails' {
        $script:CaListPass = 0
        Mock Invoke-MgGraphRequest {
            $script:CaListPass++
            if ($script:CaListPass -eq 1) {
                return @{ value = @(@{ id = 'ca-1'; displayName = '[IHD] Block access for unknown or unsupported device platform'; state = 'disabled' }) }
            }
            throw 'Service unavailable'
        } -ModuleName IntuneHydrationKit

        $result = @(Import-IntuneConditionalAccessPolicy -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)

        @($result | Where-Object { $_.Action -eq 'Deleted' }).Name | Should -Contain '[IHD] Block access for unknown or unsupported device platform'
        @($result | Where-Object { $_.Action -eq 'Failed' }).Count | Should -Be 1
    }

    It 'Import-IntuneEnrollmentProfile should report Failed when macOS DEP onboarding settings or token profiles cannot be listed' {
        $macTemplateDir = Join-Path $TestDrive 'MacOSEnrollment'
        New-Item -Path $macTemplateDir -ItemType Directory -Force | Out-Null
        @{
            '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'
            displayName   = 'macOS DEP Test Profile'
            description   = 'Imported by Intune Hydration Kit'
        } | ConvertTo-Json | Set-Content -Path (Join-Path $macTemplateDir 'macOS-DEP.json')

        # Case 1: depOnboardingSettings list fails
        $depSettingsFailure = @(Import-IntuneEnrollmentProfile -TemplatePath $macTemplateDir -Platform @('macOS') -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)
        @($depSettingsFailure | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Contain 'macOS DEP onboarding settings'

        # Case 2: depOnboardingSettings succeeds, per-token enrollmentProfiles list fails
        Mock Invoke-MgGraphRequest {
            if ($Uri -notlike '*enrollmentProfiles*') {
                return @{ value = @(@{ id = 'tok-1'; displayName = 'ABM Token 1' }) }
            }
            throw 'Service unavailable'
        } -ModuleName IntuneHydrationKit

        $tokenFailure = @(Import-IntuneEnrollmentProfile -TemplatePath $macTemplateDir -Platform @('macOS') -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)
        @($tokenFailure | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Contain 'macOS DEP enrollment profiles (ABM Token 1)'

        # Case 3: create mode does not read the failed list as "no profile exists". The mock returns nothing when
        # the caller silences the error, as Invoke-MgGraphRequest does with a non-terminating one.
        Mock Invoke-MgGraphRequest {
            if ($Uri -notlike '*enrollmentProfiles*') {
                return @{ value = @(@{ id = 'tok-1'; displayName = 'ABM Token 1' }) }
            }
            if ($Method -eq 'GET' -and $PesterBoundParameters['ErrorAction'] -ne 'Stop') { return }
            throw 'Service unavailable'
        } -ModuleName IntuneHydrationKit
        $createFailure = @(Import-IntuneEnrollmentProfile -TemplatePath $macTemplateDir -Platform @('macOS') -Confirm:$false -WarningAction SilentlyContinue)
        @($createFailure | Where-Object { $_.Action -eq 'Failed' }) | Should -HaveCount 1
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Import-IntuneEnrollmentProfile should report Failed when iOS DEP onboarding settings or token profiles cannot be listed' {
        $iosTemplateDir = Join-Path $TestDrive 'IOSEnrollment'
        New-Item -Path $iosTemplateDir -ItemType Directory -Force | Out-Null
        @{
            '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile'
            displayName   = 'iOS ADE Test Profile'
            description   = 'Imported by Intune Hydration Kit'
        } | ConvertTo-Json | Set-Content -Path (Join-Path $iosTemplateDir 'iOS-ADE.json')

        # Case 1: depOnboardingSettings list fails
        $depSettingsFailure = @(Import-IntuneEnrollmentProfile -TemplatePath $iosTemplateDir -Platform @('iOS') -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)
        @($depSettingsFailure | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Contain 'iOS DEP onboarding settings'

        # Case 2: depOnboardingSettings succeeds, per-token enrollmentProfiles list fails
        Mock Invoke-MgGraphRequest {
            if ($Uri -notlike '*enrollmentProfiles*') {
                return @{ value = @(@{ id = 'tok-1'; displayName = 'ABM Token 1' }) }
            }
            throw 'Service unavailable'
        } -ModuleName IntuneHydrationKit

        $tokenFailure = @(Import-IntuneEnrollmentProfile -TemplatePath $iosTemplateDir -Platform @('iOS') -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)
        @($tokenFailure | Where-Object { $_.Action -eq 'Failed' }).Name | Should -Contain 'iOS DEP enrollment profiles (ABM Token 1)'
    }
}
