#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Get-Module -Name IntuneHydrationKit -All | Remove-Module -Force -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
    $script:HydrationModule = Get-Module IntuneHydrationKit
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Get-HydrationTemplatePlaceholder' {
    It 'Detects angle-bracket YOUR placeholders in Settings Catalog simpleSettingValue and collections' {
        $policy = [PSCustomObject]@{
            name        = 'CISv4 - WIN - L1 - Logon Banner'
            description = 'Configure for your organization'
            settings    = @(
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        settingDefinitionId = 'device_vendor_msft_policy_config_localpoliciessecurityoptions_interactivelogon_messagetitleforusersattemptingtologon'
                        simpleSettingValue  = [PSCustomObject]@{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = '<YOURTITLE>'
                        }
                    }
                }
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        settingDefinitionId          = 'device_vendor_msft_policy_config_localpoliciessecurityoptions_interactivelogon_messagetextforusersattemptingtologon'
                        simpleSettingCollectionValue = @(
                            [PSCustomObject]@{
                                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                                value         = '<YOUROWENTEXT>'
                            }
                        )
                    }
                }
            )
        }

        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        @($found) | Should -Be @('<YOURTITLE>', '<YOUROWENTEXT>')
    }

    It 'Detects nested choice/group placeholders, Group Policy presentation values, and OMA-URI string values' {
        $policy = [PSCustomObject]@{
            settings         = @(
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        choiceSettingValue = [PSCustomObject]@{
                            value    = 'device_vendor_msft_passportforwork_{tenantid}_policies_requiresecuritydevice_true'
                            children = @(
                                [PSCustomObject]@{
                                    groupSettingCollectionValue = @(
                                        [PSCustomObject]@{
                                            children = @(
                                                [PSCustomObject]@{
                                                    simpleSettingValue = [PSCustomObject]@{ value = 'YOURKERBEROSREALM' }
                                                }
                                                [PSCustomObject]@{
                                                    simpleSettingValue = [PSCustomObject]@{ value = 'YOUR ICCID' }
                                                }
                                                [PSCustomObject]@{
                                                    simpleSettingValue = [PSCustomObject]@{ value = 'FolderName' }
                                                }
                                                [PSCustomObject]@{
                                                    simpleSettingValue = [PSCustomObject]@{ value = 'FolderID' }
                                                }
                                            )
                                        }
                                    )
                                }
                            )
                        }
                    }
                }
            )
            definitionValues = [PSCustomObject]@{
                presentationValues = @(
                    [PSCustomObject]@{ value = '%OrganizationId%' }
                    [PSCustomObject]@{ values = @('<YOURALLOWEDEXTENTIONS>') }
                )
            }
            omaSettings      = @(
                [PSCustomObject]@{
                    omaUri = './Device/Vendor/MSFT/PassportForWork/{TenantId}/Policies/RequireSecurityDevice'
                    value  = 'YOURDOMAIN'
                }
            )
        }

        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        @($found) | Should -Be @('YOURKERBEROSREALM', 'YOUR ICCID', 'FolderName', 'FolderID', '%OrganizationId%', '<YOURALLOWEDEXTENTIONS>', 'YOURDOMAIN')
    }

    It 'Does not flag customized prose, Intune CSP {TenantId} tokens, or WHfB XML rules' {
        $policy = [PSCustomObject]@{
            name        = 'CISv4 - WIN - L1 - Interactive logon Message title for users'
            description = 'Configure this setting for your organization and your network'
            settings    = @(
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        settingDefinitionId = 'device_vendor_msft_policy_config_localpoliciessecurityoptions_interactivelogon_messagetitleforusersattemptingtologon'
                        simpleSettingValue  = [PSCustomObject]@{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = 'Your Organization Security Notice'
                        }
                    }
                }
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        simpleSettingValue = [PSCustomObject]@{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = '<rule schemaVersion="1.0"><signal type="bluetooth" /></rule>'
                        }
                    }
                }
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        choiceSettingValue = [PSCustomObject]@{
                            value = 'device_vendor_msft_passportforwork_{tenantid}_policies_requiresecuritydevice_true'
                        }
                    }
                }
            )
            omaSettings = @(
                [PSCustomObject]@{
                    omaUri = './Device/Vendor/MSFT/PassportForWork/{TenantId}/Policies/RequireSecurityDevice'
                    value  = $true
                }
            )
        }

        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        @($found) | Should -BeNullOrEmpty
    }

    It 'Evaluates long non-matching YOUR-prefixed values in linear time without backtracking stalls' {
        $policy = [PSCustomObject]@{
            settings = @(
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        simpleSettingValue = [PSCustomObject]@{
                            value = 'YOUR_ORGANIZATION_SUPPORT_EMAIL_ADDRESS_GOES_HERE.'
                        }
                    }
                }
                [PSCustomObject]@{
                    settingInstance = [PSCustomObject]@{
                        simpleSettingValue = [PSCustomObject]@{
                            value = 'YOUR_ORGANIZATION_SUPPORT_EMAIL_ADDRESS'
                        }
                    }
                }
            )
        }

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        $stopwatch.Stop()

        $stopwatch.ElapsedMilliseconds | Should -BeLessThan 1000
        @($found) | Should -Be @('YOUR_ORGANIZATION_SUPPORT_EMAIL_ADDRESS')
    }

    It 'Does not flag the real value <Value>' -ForEach @(
        @{ Value = 'YOUR DEVICE IS MANAGED' }
        @{ Value = 'YOUR ORGANIZATION' }
        @{ Value = 'YOUR-PC' }
        @{ Value = 'YOURS' }
        @{ Value = 'YourPhoneId' }
        @{ Value = 'REPLACE_EXISTING' }
        @{ Value = '<rule><YourPhone model="x"/></rule>' }
        @{ Value = '<YourPhone>allowed</YourPhone>' }
    ) {
        $policy = [PSCustomObject]@{ omaSettings = @([PSCustomObject]@{ value = $Value }) }

        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        @($found) | Should -BeNullOrEmpty
    }

    It 'Flags the placeholder <Value>' -ForEach @(
        @{ Value = '<YOUR WIFI NETWORK>' }
        @{ Value = '<YourTenant>' }
        @{ Value = 'https://<YOURSITE>/start' }
        @{ Value = 'YOURDOMAIN' }
        @{ Value = 'YOUR_DOMAIN' }
        @{ Value = 'YOUR-DOMAIN' }
        @{ Value = 'YOUR ICCID' }
        @{ Value = 'YOUR TENANT ID' }
        @{ Value = 'YOUR WIFI NETWORK' }
        @{ Value = 'YOUR DEVICE' }
        @{ Value = 'https://<YourTenant>.sharepoint.com' }
        @{ Value = 'YourGroupId' }
        @{ Value = 'REPLACE_TENANT' }
        @{ Value = 'YourTenantID' }
        @{ Value = 'REPLACE_WITH_DOMAIN' }
    ) {
        $policy = [PSCustomObject]@{ omaSettings = @([PSCustomObject]@{ value = $Value }) }

        $found = & $script:HydrationModule { param($p) Get-HydrationTemplatePlaceholder -PolicyContent $p } $policy
        @($found) | Should -Be @($Value)
    }
}
