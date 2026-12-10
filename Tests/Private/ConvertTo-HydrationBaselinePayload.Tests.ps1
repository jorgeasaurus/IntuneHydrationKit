#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Utilities/Copy-DeepObject.ps1
    . $PSScriptRoot/../../Private/Utilities/Remove-ReadOnlyGraphProperties.ps1
    . $PSScriptRoot/../../Private/Baselines/Reset-BaselineScopeTag.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationDescription.ps1
    . $PSScriptRoot/../../Private/Baselines/ConvertTo-HydrationBaselinePayload.ps1
}

Describe 'ConvertTo-HydrationBaselinePayload' {
    BeforeEach {
        $script:HydrationMarker = 'Imported by Intune Hydration Kit'
        $script:HydrationMarkerAlt = 'Imported by Intune-Hydration-Kit'
    }

    It 'Should rebuild Settings Catalog body and sanitize scheduledActionsForRule by default' {
        $policy = [PSCustomObject]@{
            id                      = 'source-id'
            name                    = 'Baseline Policy'
            description             = 'Original description'
            platforms               = 'windows10'
            technologies            = 'mdm'
            extraRootField          = 'should-be-dropped'
            roleScopeTagIds         = @('7')
            templateReference       = [PSCustomObject]@{
                templateId     = 'tpl-1'
                templateFamily = 'endpointSecurityAntivirus'
            }
            settings                = @(
                [PSCustomObject]@{
                    id              = '0'
                    '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                    settingInstance = [PSCustomObject]@{ settingDefinitionId = 'def-1' }
                }
            )
            scheduledActionsForRule = @(
                [PSCustomObject]@{
                    ruleName                      = 'PasswordRequired'
                    extraRuleField                = 'dropped'
                    scheduledActionConfigurations = @(
                        [PSCustomObject]@{
                            actionType                = 'block'
                            gracePeriodHours          = '24'
                            notificationTemplateId    = $null
                            notificationMessageCCList = $null
                            extraConfigField          = 'dropped'
                        }
                    )
                }
            )
        }

        $result = ConvertTo-HydrationBaselinePayload `
            -PolicyContent $policy `
            -DisplayName '[IHD] Baseline Policy' `
            -Endpoint 'deviceManagement/configurationPolicies'

        $result.name | Should -Be '[IHD] Baseline Policy'
        $result.description | Should -Match 'Imported by Intune Hydration Kit'
        $result.roleScopeTagIds | Should -Be @('0')
        $result.PSObject.Properties['extraRootField'] | Should -BeNullOrEmpty
        $result.templateReference.templateId | Should -Be 'tpl-1'
        $result.templateReference.ContainsKey('templateFamily') | Should -BeFalse
        $result.settings | Should -HaveCount 1
        $result.settings[0].PSObject.Properties['id'] | Should -BeNullOrEmpty
    }

    It 'Should preserve root fields, templateReference members, and scheduledActionsForRule when -PreserveRawStructure is set' {
        $policy = [PSCustomObject]@{
            id                      = 'source-id'
            name                    = 'Folder Mapped Policy'
            description             = 'Original description'
            platforms               = 'windows10'
            technologies            = 'mdm'
            extraRootField          = 'keep-me'
            roleScopeTagIds         = @('5')
            templateReference       = [PSCustomObject]@{
                templateId     = 'tpl-1'
                templateFamily = 'endpointSecurityAntivirus'
            }
            scheduledActionsForRule = @(
                [PSCustomObject]@{
                    ruleName                      = 'PasswordRequired'
                    extraRuleField                = 'keep-rule-field'
                    scheduledActionConfigurations = @(
                        [PSCustomObject]@{
                            actionType       = 'block'
                            gracePeriodHours = 24
                            extraConfigField = 'keep-config-field'
                        }
                    )
                }
            )
        }

        $result = ConvertTo-HydrationBaselinePayload `
            -PolicyContent $policy `
            -DisplayName '[IHD] Folder Mapped Policy' `
            -Endpoint 'deviceManagement/configurationPolicies' `
            -PreserveRawStructure

        $result.name | Should -Be '[IHD] Folder Mapped Policy'
        $result.description | Should -Match 'Imported by Intune Hydration Kit'
        $result.roleScopeTagIds | Should -Be @('0')
        $result.PSObject.Properties['id'] | Should -BeNullOrEmpty
        $result.extraRootField | Should -Be 'keep-me'
        $result.templateReference.templateId | Should -Be 'tpl-1'
        $result.templateReference.templateFamily | Should -Be 'endpointSecurityAntivirus'
        $result.scheduledActionsForRule[0].extraRuleField | Should -Be 'keep-rule-field'
        $result.scheduledActionsForRule[0].scheduledActionConfigurations[0].extraConfigField | Should -Be 'keep-config-field'
    }

    It 'Should strip root-level @odata.bind properties while preserving root @odata.type and nested definitionValues @odata.bind' {
        $policy = [PSCustomObject]@{
            id                          = 'source-id'
            '@odata.type'               = '#microsoft.graph.groupPolicyConfiguration'
            'parentPolicy@odata.bind'   = "https://graph.microsoft.com/beta/deviceManagement/groupPolicyConfigurations('source-parent')"
            displayName                 = 'CIS Group Policy'
            description                 = 'Original description'
            definitionValues            = @(
                [PSCustomObject]@{
                    enabled                 = $true
                    'definition@odata.bind' = "https://graph.microsoft.com/beta/deviceManagement/groupPolicyDefinitions('def-1')"
                }
            )
        }

        $result = ConvertTo-HydrationBaselinePayload `
            -PolicyContent $policy `
            -DisplayName '[IHD] CIS Group Policy' `
            -Endpoint 'deviceManagement/groupPolicyConfigurations'

        $result.'@odata.type' | Should -Be '#microsoft.graph.groupPolicyConfiguration'
        $result.PSObject.Properties['parentPolicy@odata.bind'] | Should -BeNullOrEmpty
        $result.definitionValues | Should -HaveCount 1
        $result.definitionValues[0].'definition@odata.bind' | Should -Be "https://graph.microsoft.com/beta/deviceManagement/groupPolicyDefinitions('def-1')"
    }
}
