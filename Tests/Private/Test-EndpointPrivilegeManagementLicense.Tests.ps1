#Requires -Modules Pester

BeforeAll {
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Get-HydrationGraphEnvironmentInfo.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Update-HydrationGraphTokenIfNeeded.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphStatusCode.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Resolve-GraphErrorRecord.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Get-HydrationBatchRetryAfterSeconds.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Graph\Invoke-HydrationGraphRequest.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Get-HydrationEnabledServicePlan.ps1')
    . (Join-Path $PSScriptRoot '..\..\Private\Auth\Test-EndpointPrivilegeManagementLicense.ps1')

    function New-SubscribedSkuResponse {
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

Describe 'Test-EndpointPrivilegeManagementLicense' {
    It 'Should return $true for the Intune-EPM service plan in SKU <SkuPartNumber>' -ForEach @(
        @{ SkuPartNumber = 'Microsoft_Intune_Suite' }
        @{ SkuPartNumber = 'Microsoft_Intune_EPM_Standalone' }
    ) {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { New-SubscribedSkuResponse -SkuPartNumber $SkuPartNumber -ServicePlanName 'Intune-EPM' }

        Test-EndpointPrivilegeManagementLicense | Should -BeTrue
    }

    It 'Should return $true for the Microsoft 365 E5 SKU <SkuPartNumber>' -ForEach @(
        @{ SkuPartNumber = 'SPE_E5' }
        @{ SkuPartNumber = 'SPE_E5_NOPSTNCONF' }
        @{ SkuPartNumber = 'Microsoft_365_E5_(no_Teams)' }
    ) {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { New-SubscribedSkuResponse -SkuPartNumber $SkuPartNumber -ServicePlanName 'INTUNE_A' }

        Test-EndpointPrivilegeManagementLicense | Should -BeTrue
    }

    It 'Should return $false for Entra ID P1 and Intune Plan 1 only' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith {
            @{
                value = @(
                    @{
                        skuPartNumber    = 'AAD_PREMIUM'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(@{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'Success' })
                    }
                    @{
                        skuPartNumber    = 'INTUNE_A'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(@{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' })
                    }
                )
            }
        }

        Test-EndpointPrivilegeManagementLicense | Should -BeFalse
    }

    It 'Should return $false when the Intune-EPM plan is not provisioned' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { New-SubscribedSkuResponse -SkuPartNumber 'Microsoft_Intune_Suite' -ServicePlanName 'Intune-EPM' -ProvisioningStatus 'Disabled' }

        Test-EndpointPrivilegeManagementLicense | Should -BeFalse
    }

    It 'Should return $false when the Intune-EPM plan is <ProvisioningStatus> on SKU <SkuPartNumber> with other provisioned plans' -ForEach @(
        @{ SkuPartNumber = 'Microsoft_Intune_Suite'; ProvisioningStatus = 'Disabled' }
        @{ SkuPartNumber = 'Microsoft_Intune_Suite'; ProvisioningStatus = 'PendingActivation' }
        @{ SkuPartNumber = 'SPE_E5'; ProvisioningStatus = 'Disabled' }
    ) {
        Mock -CommandName Invoke-MgGraphRequest -MockWith {
            @{
                value = @(
                    @{
                        skuPartNumber    = $SkuPartNumber
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(
                            @{ servicePlanName = 'Intune-EPM'; provisioningStatus = $ProvisioningStatus }
                            @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                        )
                    }
                )
            }
        }

        Test-EndpointPrivilegeManagementLicense | Should -BeFalse
    }

    It 'Should return $true when a disabled Intune-EPM plan on one SKU is covered by an active EPM add-on' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith {
            @{
                value = @(
                    @{
                        skuPartNumber    = 'SPE_E5'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(
                            @{ servicePlanName = 'Intune-EPM'; provisioningStatus = 'Disabled' }
                            @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                        )
                    }
                    @{
                        skuPartNumber    = 'Microsoft_Intune_EPM_Standalone'
                        capabilityStatus = 'Enabled'
                        servicePlans     = @(@{ servicePlanName = 'Intune-EPM'; provisioningStatus = 'Success' })
                    }
                )
            }
        }

        Test-EndpointPrivilegeManagementLicense | Should -BeTrue
    }

    It 'Should return $false when the SKU is suspended' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { New-SubscribedSkuResponse -SkuPartNumber 'SPE_E5' -ServicePlanName 'INTUNE_A' -CapabilityStatus 'Suspended' }

        Test-EndpointPrivilegeManagementLicense | Should -BeFalse
    }

    It 'Should return $true with a warning when the license lookup fails' {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { throw 'Graph unavailable' }

        Test-EndpointPrivilegeManagementLicense -WarningVariable licenseWarning -WarningAction SilentlyContinue | Should -BeTrue
        $licenseWarning | Should -Not -BeNullOrEmpty
    }
}
