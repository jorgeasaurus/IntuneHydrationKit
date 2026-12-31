#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
    $script:EpmPath = Join-Path $script:RepoRoot 'Templates/EndpointPrivilegeManagement'
    $script:EpmSettingsCatalogPath = Join-Path $script:EpmPath 'WINDOWS/IntuneManagement/SettingsCatalog'
    $script:TenantGuid = '00000000-0000-0000-0000-000000000001'
    $script:SettingsName = 'Win - EPM - Elevation Settings - Deny Unmanaged Elevations'
    $script:RulesName = 'Win - EPM - Elevation Rules - User Confirmed Elevation'
    $script:RulePrefix = 'device_vendor_msft_policy_privilegemanagement_elevationrules_{elevationrulename}'
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Endpoint Privilege Management templates' {
    BeforeAll {
        $script:TemplateFiles = @(Get-ChildItem -LiteralPath $script:EpmPath -Filter '*.json' -File -Recurse)
    }

    It 'Should bundle an elevation settings and an elevation rules template for Windows' {
        $script:TemplateFiles | Should -HaveCount 2
        @($script:TemplateFiles | ForEach-Object { $_.BaseName }) | Sort-Object | Should -Be @($script:RulesName, $script:SettingsName)
        foreach ($file in $script:TemplateFiles) {
            $file.DirectoryName | Should -BeExactly $script:EpmSettingsCatalogPath
        }
    }

    It 'Should keep <Name> an EPM settings catalog policy on template <TemplateId>' -ForEach @(
        @{ Name = 'Win - EPM - Elevation Settings - Deny Unmanaged Elevations'; TemplateId = 'e7dcaba4-959b-46ed-88f0-16ba39b14fd8_1'; Technologies = 'mdm,endpointPrivilegeManagement' }
        @{ Name = 'Win - EPM - Elevation Rules - User Confirmed Elevation'; TemplateId = 'cff02aad-51b1-498d-83ad-81161a393f56_1'; Technologies = 'endpointPrivilegeManagement' }
    ) {
        $template = Get-Content -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$Name.json") -Raw | ConvertFrom-Json

        $template.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceManagementConfigurationPolicy'
        $template.name | Should -BeExactly $Name
        $template.platforms | Should -BeExactly 'windows10'
        $template.technologies | Should -BeExactly $Technologies
        $template.templateReference.templateId | Should -BeExactly $TemplateId
        $template.templateReference.templateFamily | Should -BeExactly 'endpointSecurityEndpointPrivilegeManagement'
        $template.PSObject.Properties.Name | Should -Not -Contain 'assignments'
        $template.settings | Should -HaveCount 1
    }

    It 'Should turn on EPM and deny elevation requests that match no rule' {
        $template = Get-Content -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$script:SettingsName.json") -Raw | ConvertFrom-Json
        $instance = $template.settings[0].settingInstance

        $instance.settingDefinitionId | Should -BeExactly 'device_vendor_msft_policy_elevationclientsettings_enableepm'
        $instance.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly '58a79a4b-ba9b-4923-a7a5-6dc1a9f638a4'
        $instance.choiceSettingValue.value | Should -BeExactly 'device_vendor_msft_policy_elevationclientsettings_enableepm_1'

        $children = @{}
        foreach ($child in $instance.choiceSettingValue.children) {
            $children[$child.settingDefinitionId] = $child
        }
        $children['device_vendor_msft_policy_elevationclientsettings_defaultelevationresponse'].choiceSettingValue.value |
            Should -BeExactly 'device_vendor_msft_policy_elevationclientsettings_defaultelevationresponse_0'
        @($children['device_vendor_msft_policy_elevationclientsettings_defaultelevationresponse'].choiceSettingValue.children) | Should -HaveCount 0
        $children['device_vendor_msft_policy_elevationclientsettings_senddata'].choiceSettingValue.value |
            Should -BeExactly 'device_vendor_msft_policy_elevationclientsettings_senddata_1'
    }

    It 'Should define one user-confirmed rule that never elevates automatically' {
        $template = Get-Content -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$script:RulesName.json") -Raw | ConvertFrom-Json
        $instance = $template.settings[0].settingInstance

        $instance.settingDefinitionId | Should -BeExactly $script:RulePrefix
        $instance.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly 'ee3d2e5f-6b3d-4cb1-af9b-37b02d3dbae2'
        $instance.groupSettingCollectionValue | Should -HaveCount 1

        $children = @{}
        foreach ($child in $instance.groupSettingCollectionValue[0].children) {
            $children[$child.settingDefinitionId] = $child
        }
        $ruleType = $children["$($script:RulePrefix)_ruletype"].choiceSettingValue
        $ruleType.value | Should -BeExactly "$($script:RulePrefix)_self"
        @($ruleType.children[0].choiceSettingCollectionValue | ForEach-Object { $_.value }) | Should -Be @(
            "$($script:RulePrefix)_ruletype_validation_0"
            "$($script:RulePrefix)_ruletype_validation_1"
        )
        $children["$($script:RulePrefix)_childprocessbehavior"].choiceSettingValue.value | Should -BeExactly "$($script:RulePrefix)_allowrunelevatedrulerequired"
        $children["$($script:RulePrefix)_filename"].simpleSettingValue.value | Should -BeExactly 'REPLACE_FILE_NAME'
        $children["$($script:RulePrefix)_filehash"].simpleSettingValue.value | Should -BeExactly 'REPLACE_FILE_SHA256_HASH'

        Get-Content -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$script:RulesName.json") -Raw | Should -Not -Match '_automatic"'
    }
}

Describe 'Import-IntuneBaseline with the Endpoint Privilege Management templates' {
    BeforeAll {
        Mock Invoke-MgGraphRequest { throw 'No Graph calls are expected in this test.' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit {
            $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
            $script:ImportPrefix = '[IHD] '
        }
    }

    It 'Should skip every EPM template with a clear message and send nothing when the license is missing' {
        Mock Test-EndpointPrivilegeManagementLicense { $false } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -TenantId $script:TenantGuid -Confirm:$false)

        $results | Should -HaveCount 2
        foreach ($result in $results) {
            $result.Action | Should -Be 'Skipped'
            $result.Status | Should -BeExactly 'Missing Endpoint Privilege Management license (requires the Endpoint Privilege Management add-on, Microsoft Intune Suite, or Microsoft 365 E5)'
            $result.Type | Should -BeExactly 'EndpointPrivilegeManagement/WINDOWS/IntuneManagement'
        }
        Should -Invoke Test-EndpointPrivilegeManagementLicense -ModuleName IntuneHydrationKit -Times 1 -Exactly
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should plan the settings policy and skip the rule template under -WhatIf without writes' {
        Mock Test-EndpointPrivilegeManagementLicense { $true } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -TenantId $script:TenantGuid -WhatIf)

        $results | Should -HaveCount 2
        $wouldCreate = @($results | Where-Object { $_.Action -eq 'WouldCreate' })
        $wouldCreate | Should -HaveCount 1
        $wouldCreate[0].Name | Should -BeExactly "[IHD] $script:SettingsName"

        $skipped = @($results | Where-Object { $_.Action -eq 'Skipped' })
        $skipped | Should -HaveCount 1
        $skipped[0].Name | Should -BeExactly "[IHD] $script:RulesName"
        $skipped[0].Status | Should -BeExactly 'Requires customization: unfilled placeholder(s): REPLACE_FILE_NAME, REPLACE_FILE_SHA256_HASH'

        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should skip EPM templates under -Platform <Platform>' -ForEach @(
        @{ Platform = 'macOS' }
        @{ Platform = 'iOS' }
    ) {
        Mock Test-EndpointPrivilegeManagementLicense { $true } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -TenantId $script:TenantGuid -Platform $Platform -WhatIf -WarningAction SilentlyContinue)

        @($results | Where-Object { $_.Action -eq 'WouldCreate' }) | Should -HaveCount 0
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should send unassigned EPM policies with their template reference once the rule is filled in' {
        $customPath = Join-Path $TestDrive 'EndpointPrivilegeManagementCustom'
        $settingsDir = Join-Path $customPath 'WINDOWS/IntuneManagement/SettingsCatalog'
        [System.IO.Directory]::CreateDirectory($settingsDir) | Out-Null
        Copy-Item -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$script:SettingsName.json") -Destination $settingsDir
        $ruleContent = (Get-Content -LiteralPath (Join-Path $script:EpmSettingsCatalogPath "$script:RulesName.json") -Raw).
        Replace('REPLACE_FILE_NAME', 'approved-tool.exe').
        Replace('REPLACE_FILE_SHA256_HASH', ('a' * 64))
        [System.IO.File]::WriteAllText((Join-Path $settingsDir "$script:RulesName.json"), $ruleContent)

        Mock Test-EndpointPrivilegeManagementLicense { $true } -ModuleName IntuneHydrationKit
        $script:CapturedItems = @()
        Mock Invoke-GraphBatchOperation {
            param($Items, $ResultType)
            $script:CapturedItems = @($Items)
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Id 'new-id' -Type $ResultType -Action 'Created' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -BaselinePath $customPath -TenantId $script:TenantGuid -Platform Windows -Confirm:$false)

        $results | Should -HaveCount 2
        @($results | Where-Object { $_.Action -eq 'Created' }) | Should -HaveCount 2
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $ResultType -eq 'EndpointPrivilegeManagementPolicy' -and $Operation -eq 'POST' }

        $bodies = @{}
        foreach ($item in $script:CapturedItems) {
            $item.Url | Should -BeExactly '/deviceManagement/configurationPolicies'
            $item.Type | Should -BeExactly 'EndpointPrivilegeManagement/WINDOWS/IntuneManagement'
            $body = $item.BodyJson | ConvertFrom-Json
            $body.PSObject.Properties.Name | Should -Not -Contain 'assignments'
            $body.platforms | Should -BeExactly 'windows10'
            $body.description | Should -Match 'Imported by Intune Hydration Kit'
            $bodies[$body.name] = $body
        }
        $bodies["[IHD] $script:SettingsName"].templateReference.templateId | Should -BeExactly 'e7dcaba4-959b-46ed-88f0-16ba39b14fd8_1'
        $bodies["[IHD] $script:RulesName"].templateReference.templateId | Should -BeExactly 'cff02aad-51b1-498d-83ad-81161a393f56_1'
        $bodies["[IHD] $script:RulesName"].settings[0].settingInstance.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly 'ee3d2e5f-6b3d-4cb1-af9b-37b02d3dbae2'
    }

    It 'Should delete kit-tagged EPM policies without checking the license' {
        Mock Test-EndpointPrivilegeManagementLicense { $false } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults {
            param($Uri)
            if ($Uri -like '*configurationPolicies*') {
                return @(
                    @{ id = 'epm-settings'; name = '[IHD] Win - EPM - Elevation Settings - Deny Unmanaged Elevations'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'epm-rules'; name = '[IHD] Win - EPM - Elevation Rules - User Confirmed Elevation'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'other'; name = '[IHD] Win - OIB - ES - Defender Antivirus - D - Security Experience - v4.0'; description = 'Imported by Intune Hydration Kit' }
                )
            }
            return @()
        } -ModuleName IntuneHydrationKit

        $script:DeletedIds = @()
        Mock Invoke-GraphBatchOperation {
            param($Items, $ResultType)
            $script:DeletedIds = @($Items | ForEach-Object { $_.Id })
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Id $_.Id -Type $ResultType -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -TenantId $script:TenantGuid -RemoveExisting -Confirm:$false)

        @($script:DeletedIds | Sort-Object) | Should -Be @('epm-rules', 'epm-settings')
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('EndpointPrivilegeManagementPolicy')
        Should -Invoke Test-EndpointPrivilegeManagementLicense -ModuleName IntuneHydrationKit -Times 0
    }
}

Describe 'Invoke-IntuneHydration -EndpointPrivilegeManagement' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit
        Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit
    }

    It 'Should import the EndpointPrivilegeManagement template set through Import-IntuneBaseline for Windows' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -EndpointPrivilegeManagement -Platform Windows, macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            $TemplateSetName -eq 'EndpointPrivilegeManagement' -and -not $BaselinePath -and
            (@($Platform) -join ',') -eq 'Windows' -and
            $WhatIf
        }
    }

    It 'Should skip the EPM step when Windows is not selected' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -EndpointPrivilegeManagement -Platform macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }
}
