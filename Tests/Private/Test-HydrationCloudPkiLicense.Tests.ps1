#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Test-HydrationCloudPkiLicense' {
    It 'Should be licensed when an enabled SKU carries the CLOUD_PKI service plan' {
        Mock Get-HydrationEnabledServicePlan {
            return , @(
                [pscustomobject]@{ ServicePlanName = 'INTUNE_A'; SkuPartNumber = 'SPE_E5' }
                [pscustomobject]@{ ServicePlanName = 'CLOUD_PKI'; SkuPartNumber = 'SPE_E5' }
            )
        } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit { Test-HydrationCloudPkiLicense }

        $result.IsLicensed | Should -BeTrue
        $result.SkuPartNumber | Should -BeExactly 'SPE_E5'
        $result.Error | Should -BeNullOrEmpty
    }

    It 'Should not be licensed with Intune Plan 1 and Entra ID P1 only' {
        Mock Get-HydrationEnabledServicePlan {
            return , @(
                [pscustomobject]@{ ServicePlanName = 'INTUNE_A'; SkuPartNumber = 'EMS' }
                [pscustomobject]@{ ServicePlanName = 'AAD_PREMIUM'; SkuPartNumber = 'EMS' }
            )
        } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit { Test-HydrationCloudPkiLicense }

        $result.IsLicensed | Should -BeFalse
        $result.Error | Should -BeNullOrEmpty
    }

    It 'Should fail closed and report the error when the service plans cannot be read' {
        Mock Get-HydrationEnabledServicePlan { throw 'Forbidden' } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit { Test-HydrationCloudPkiLicense }

        $result.IsLicensed | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
    }
}
