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
}

Describe 'Test-WindowsRemediationLicense' {
    BeforeEach {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { @{ value = @() } }
    }

    Context 'Qualifying licenses' {
        It 'Should return $true when qualifying service plan <PlanName> is provisioned' -ForEach @(
            @{ Sku = 'ENTERPRISEPACK'; PlanName = 'WIN10_PRO_ENT_SUB' }
            @{ Sku = 'WIN_ENT_E5'; PlanName = 'WIN10_ENT_E5' }
            @{ Sku = 'WIN10_VDA_E3'; PlanName = 'WIN10_VDA_E3' }
            @{ Sku = 'WIN10_VDA_E5'; PlanName = 'WIN10_VDA_E5' }
            @{ Sku = 'SPE_E3'; PlanName = 'SPE_E3' }
            @{ Sku = 'SPE_E5'; PlanName = 'SPE_E5' }
            @{ Sku = 'SPE_F1'; PlanName = 'SPE_F1' }
            @{ Sku = 'M365EDU_A3_FACULTY'; PlanName = 'M365EDU_A3_FACULTY' }
            @{ Sku = 'M365EDU_A5_STUDENT'; PlanName = 'M365EDU_A5_STUDENT' }
            @{ Sku = 'SPE_E3_USGOV_GCCHIGH'; PlanName = 'SPE_E3_USGOV_GCCHIGH' }
        ) {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = $Sku
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = $PlanName
                                    provisioningStatus = 'Success'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeTrue
        }

        It 'Should recognize Microsoft 365 F3 from its Windows Enterprise local-only service plan' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPE_F1'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{ servicePlanName = 'EXCHANGE_S_DESKLESS'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'WIN10_ENT_LOC_F1'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'Windows_Autopatch'; provisioningStatus = 'Success' }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeTrue
        }

        It 'Should accept a qualifying SKU in Warning grace period' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPE_E3'
                            capabilityStatus = 'Warning'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'WIN10_PRO_ENT_SUB'
                                    provisioningStatus = 'Success'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeTrue
        }
    }

    Context 'Non-qualifying licenses' {
        It 'Should return $false when tenant only has Entra ID P1 and Intune Plan 1' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'INTUNE_A'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'Success' }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeFalse
        }

        It 'Should return $false for Microsoft 365 Business Premium which does not include Remediations' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPB'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{ servicePlanName = 'SPB'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'SMB_BUSINESS_PREMIUM'; provisioningStatus = 'Success' }
                                @{ servicePlanName = 'INTUNE_A'; provisioningStatus = 'Success' }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeFalse
        }

        It 'Should return $false when qualifying SKU is Suspended or service plan is Disabled' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPE_E3'
                            capabilityStatus = 'Suspended'
                            servicePlans     = @(
                                @{ servicePlanName = 'WIN10_PRO_ENT_SUB'; provisioningStatus = 'Success' }
                            )
                        },
                        @{
                            skuPartNumber    = 'SPE_E5'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{ servicePlanName = 'WIN10_PRO_ENT_SUB'; provisioningStatus = 'Disabled' }
                            )
                        }
                    )
                }
            }

            Test-WindowsRemediationLicense | Should -BeFalse
        }

        It 'Should return $false when tenant has no subscribed SKUs' {
            Test-WindowsRemediationLicense | Should -BeFalse
        }
    }

    Context 'Error fallback' {
        It 'Should warn and return $true when subscribedSkus lookup fails' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith { throw 'Graph unavailable' }
            Mock -CommandName Write-Warning -MockWith { }

            Test-WindowsRemediationLicense | Should -BeTrue
            Should -Invoke -CommandName Write-Warning -Times 1
        }
    }
}
