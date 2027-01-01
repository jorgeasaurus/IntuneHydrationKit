#Requires -Modules Pester

BeforeAll {
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Get-HydrationGraphEnvironmentInfo.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Update-HydrationGraphTokenIfNeeded.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphStatusCode.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Resolve-GraphErrorRecord.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Get-HydrationBatchRetryAfterSeconds.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Invoke-HydrationGraphRequest.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Get-HydrationEnabledServicePlan.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Test-HydrationLicenseEntitlement.ps1')

    function New-TestSubscribedSku {
        param(
            [string]$SkuPartNumber,
            [string]$ServicePlanName,
            [string]$CapabilityStatus = 'Enabled',
            [string]$ProvisioningStatus = 'Success'
        )
        @{
            value = @(
                @{
                    skuPartNumber    = $SkuPartNumber
                    capabilityStatus = $CapabilityStatus
                    servicePlans     = @(
                        @{
                            servicePlanName    = $ServicePlanName
                            provisioningStatus = $ProvisioningStatus
                        }
                    )
                }
            )
        }
    }
}

Describe 'Test-DefenderForEndpointLicense' {
    It 'Should return $true when the <ServicePlanName> service plan is enabled' -ForEach @(
        @{ SkuPartNumber = 'SPE_E5'; ServicePlanName = 'WINDEFATP' }
        @{ SkuPartNumber = 'DEFENDER_ENDPOINT_P1'; ServicePlanName = 'MDE_LITE' }
        @{ SkuPartNumber = 'SPB'; ServicePlanName = 'MDE_SMB' }
    ) {
        $sku = New-TestSubscribedSku -SkuPartNumber $SkuPartNumber -ServicePlanName $ServicePlanName
        Mock -CommandName Invoke-MgGraphRequest -MockWith { $sku }

        Test-DefenderForEndpointLicense | Should -BeTrue
    }

    It 'Should return $false for a tenant with only Entra ID P1 and Intune Plan 1' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith {
            @{
                value = @(
                    @{
                        skuPartNumber    = 'EMS'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(
                            @{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'Success' }
                            @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                        )
                    }
                )
            }
        }

        Test-DefenderForEndpointLicense | Should -BeFalse
    }

    It 'Should return $false when the Defender for Endpoint plan is not provisioned' {
        $sku = New-TestSubscribedSku -SkuPartNumber 'SPE_E5' -ServicePlanName 'WINDEFATP' -ProvisioningStatus 'Disabled'
        Mock -CommandName Invoke-MgGraphRequest -MockWith { $sku }

        Test-DefenderForEndpointLicense | Should -BeFalse
    }

    It 'Should return $false when the SKU is suspended' {
        $sku = New-TestSubscribedSku -SkuPartNumber 'SPE_E5' -ServicePlanName 'WINDEFATP' -CapabilityStatus 'Suspended'
        Mock -CommandName Invoke-MgGraphRequest -MockWith { $sku }

        Test-DefenderForEndpointLicense | Should -BeFalse
    }

    It 'Should return $true with a warning when the license lookup fails' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { throw 'Forbidden' }

        Test-DefenderForEndpointLicense -WarningVariable warnings -WarningAction SilentlyContinue | Should -BeTrue
        $warnings | Should -Not -BeNullOrEmpty
    }
}
