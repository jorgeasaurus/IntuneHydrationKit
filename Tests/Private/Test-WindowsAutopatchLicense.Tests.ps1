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

Describe 'Test-WindowsAutopatchLicense' {
    BeforeEach {
        Mock -CommandName Invoke-MgGraphRequest -MockWith { }
    }

    Context 'Qualifying Windows Autopatch licenses' {
        It 'Should return $true when <ServicePlanName> (<SkuPartNumber>) is active' -ForEach @(
            @{ ServicePlanName = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'; SkuPartNumber = 'SPB' }
            @{ ServicePlanName = 'WIN10_PRO_ENT_SUB'; SkuPartNumber = 'ENTERPRISEPACK' }
            @{ ServicePlanName = 'WINBIZ'; SkuPartNumber = 'SPB' }
            @{ ServicePlanName = 'SPB'; SkuPartNumber = 'SPB' }
            @{ ServicePlanName = 'SPE_E3'; SkuPartNumber = 'SPE_E3' }
            @{ ServicePlanName = 'SPE_E5'; SkuPartNumber = 'SPE_E5' }
            @{ ServicePlanName = 'SPE_F1'; SkuPartNumber = 'SPE_F1' }
            @{ ServicePlanName = 'M365_F3'; SkuPartNumber = 'SPE_F1' }
            @{ ServicePlanName = 'WIN10_ENT_F3'; SkuPartNumber = 'SPE_F1' }
            @{ ServicePlanName = 'M365EDU_A3_FACULTY'; SkuPartNumber = 'M365EDU_A3_FACULTY' }
            @{ ServicePlanName = 'M365EDU_A5_STUDENT'; SkuPartNumber = 'M365EDU_A5_STUDENT' }
            @{ ServicePlanName = 'WIN10_VDA_E3'; SkuPartNumber = 'WIN10_VDA_E3' }
            @{ ServicePlanName = 'SPE_E3_USGOV_GCCHIGH'; SkuPartNumber = 'SPE_E3_USGOV_GCCHIGH' }
            @{ ServicePlanName = 'CPC_E_4C_16GB_128GB'; SkuPartNumber = 'CPC_E_4C_16GB_128GB' }
        ) {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = $SkuPartNumber
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = $ServicePlanName
                                    provisioningStatus = 'Success'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsAutopatchLicense | Should -BeTrue
        }

        It 'Should return $true for Warning (grace period) capabilityStatus' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPE_E3'
                            capabilityStatus = 'Warning'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'
                                    provisioningStatus = 'Success'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsAutopatchLicense | Should -BeTrue
        }

        It 'Should evaluate pre-fetched EnabledPlans without calling Microsoft Graph' {
            $plans = @(
                [PSCustomObject]@{ ServicePlanName = 'INTUNE_A'; SkuPartNumber = 'INTUNE_A' }
                [PSCustomObject]@{ ServicePlanName = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'; SkuPartNumber = 'SPE_F1' }
            )

            Test-WindowsAutopatchLicense -EnabledPlans $plans | Should -BeTrue
            Should -Invoke -CommandName Invoke-MgGraphRequest -Times 0 -Exactly
        }
    }

    Context 'Missing or inactive licenses' {
        It 'Should return $false when tenant only has Entra ID P1 and Intune Plan 1' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'INTUNE_A'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'INTUNE_A'
                                    provisioningStatus = 'Success'
                                }
                            )
                        },
                        @{
                            skuPartNumber    = 'AAD_PREMIUM'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'AAD_PREMIUM'
                                    provisioningStatus = 'Success'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsAutopatchLicense | Should -BeFalse
        }

        It 'Should return $false when qualifying SKU is Suspended or service plan is PendingInput' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                @{
                    value = @(
                        @{
                            skuPartNumber    = 'SPE_E3'
                            capabilityStatus = 'Suspended'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'
                                    provisioningStatus = 'Success'
                                }
                            )
                        },
                        @{
                            skuPartNumber    = 'SPB'
                            capabilityStatus = 'Enabled'
                            servicePlans     = @(
                                @{
                                    servicePlanName    = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'
                                    provisioningStatus = 'PendingInput'
                                }
                            )
                        }
                    )
                }
            }

            Test-WindowsAutopatchLicense | Should -BeFalse
        }

        It 'Should return $false when EnabledPlans is empty' {
            Test-WindowsAutopatchLicense -EnabledPlans @() | Should -BeFalse
            Should -Invoke -CommandName Invoke-MgGraphRequest -Times 0 -Exactly
        }
    }

    Context 'Graph API failure handling' {
        It 'Should return $true and emit a warning when Graph lookup fails' {
            Mock -CommandName Invoke-MgGraphRequest -MockWith {
                throw 'Graph error'
            }
            Mock -CommandName Write-Warning -MockWith { }

            Test-WindowsAutopatchLicense | Should -BeTrue
            Should -Invoke -CommandName Write-Warning -Times 1 -Exactly
        }
    }
}
