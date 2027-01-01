#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
    $script:SecurityBaselinesPath = Join-Path $script:RepoRoot 'Templates/SecurityBaselines'
    $script:SettingsCatalogPath = Join-Path $script:SecurityBaselinesPath 'WINDOWS/IntuneManagement/SettingsCatalog'
    $script:TenantGuid = '00000000-0000-0000-0000-000000000001'
    $script:M365AppsName = 'Win - Security Baseline - Microsoft 365 Apps for Enterprise - Version 2512'
    $script:DefenderName = 'Win - Security Baseline - Microsoft Defender for Endpoint - Version 24H1'
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Microsoft security baseline templates' {
    BeforeAll {
        $script:TemplateFiles = @(Get-ChildItem -LiteralPath $script:SecurityBaselinesPath -Filter '*.json' -File -Recurse)
    }

    It 'Should bundle the Microsoft 365 Apps and Defender for Endpoint baselines' {
        $script:TemplateFiles | Should -HaveCount 2
        @($script:TemplateFiles | ForEach-Object { $_.BaseName }) | Sort-Object | Should -Be @($script:M365AppsName, $script:DefenderName)
        foreach ($file in $script:TemplateFiles) {
            $file.Directory.FullName | Should -Be (Get-Item -LiteralPath $script:SettingsCatalogPath).FullName
        }
    }

    It 'Should keep the <Name> baseline template reference' -ForEach @(
        @{ Name = 'Win - Security Baseline - Microsoft 365 Apps for Enterprise - Version 2512'; TemplateId = '90316f12-246d-44c6-a767-f87692e86083_3'; DisplayName = 'Microsoft 365 Apps for Enterprise Security Baseline'; Version = 'Version 2512'; SettingCount = 134 }
        @{ Name = 'Win - Security Baseline - Microsoft Defender for Endpoint - Version 24H1'; TemplateId = '49b8320f-e179-472e-8e2c-2fde00289ca2_1'; DisplayName = 'Microsoft Defender for Endpoint Security Baseline'; Version = 'Version 24H1'; SettingCount = 65 }
    ) {
        $template = Get-Content -LiteralPath (Join-Path $script:SettingsCatalogPath "$Name.json") -Raw | ConvertFrom-Json

        $template.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceManagementConfigurationPolicy'
        $template.name | Should -BeExactly $Name
        $template.platforms | Should -BeExactly 'windows10'
        $template.technologies | Should -BeExactly 'mdm'
        $template.templateReference.templateId | Should -BeExactly $TemplateId
        $template.templateReference.templateFamily | Should -BeExactly 'baseline'
        $template.templateReference.templateDisplayName | Should -BeExactly $DisplayName
        $template.templateReference.templateDisplayVersion | Should -BeExactly $Version
        $template.settings | Should -HaveCount $SettingCount

        foreach ($setting in $template.settings) {
            $setting.settingInstance.settingDefinitionId | Should -Not -BeNullOrEmpty
            $setting.settingInstance.settingInstanceTemplateReference.settingInstanceTemplateId | Should -Match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
        }
    }

    It 'Should set a value for every setting in <Name>' -ForEach @(
        @{ Name = 'Win - Security Baseline - Microsoft 365 Apps for Enterprise - Version 2512' }
        @{ Name = 'Win - Security Baseline - Microsoft Defender for Endpoint - Version 24H1' }
    ) {
        $json = Get-Content -LiteralPath (Join-Path $script:SettingsCatalogPath "$Name.json") -Raw
        $json | Should -Not -Match '"value":\s*(null|"")'
        $json | Should -Not -Match 'REPLACE_|%OrganizationId%'
    }

    It 'Should keep the Defender for Endpoint attack surface reduction rules as a group collection' {
        $template = Get-Content -LiteralPath (Join-Path $script:SettingsCatalogPath "$script:DefenderName.json") -Raw | ConvertFrom-Json
        $asr = ($template.settings | Where-Object { $_.settingInstance.settingDefinitionId -eq 'device_vendor_msft_policy_config_defender_attacksurfacereductionrules' }).settingInstance

        $asr.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceManagementConfigurationGroupSettingCollectionInstance'
        $asr.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly 'c1d89476-ce60-45a3-bdd7-eb378e54f826'
        $asr.groupSettingCollectionValue | Should -HaveCount 1
        $asr.groupSettingCollectionValue[0].children.Count | Should -BeGreaterThan 10
    }
}

Describe 'Import-IntuneBaseline with the Microsoft security baseline templates' {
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

    It 'Should plan both baselines under -WhatIf without writes when Defender for Endpoint is licensed' {
        Mock Test-DefenderForEndpointLicense { $true } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName SecurityBaselines -TenantId $script:TenantGuid -WhatIf)

        @($results | Where-Object { $_.Action -eq 'WouldCreate' } | ForEach-Object { $_.Name }) | Sort-Object | Should -Be @(
            "[IHD] $script:M365AppsName"
            "[IHD] $script:DefenderName"
        )
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('SecurityBaselines/WINDOWS/IntuneManagement')
        Should -Invoke Test-DefenderForEndpointLicense -ModuleName IntuneHydrationKit -Times 1 -Exactly
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should skip only the Defender for Endpoint baseline with a clear message when its license is missing' {
        Mock Test-DefenderForEndpointLicense { $false } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName SecurityBaselines -TenantId $script:TenantGuid -WhatIf)

        $results | Should -HaveCount 2
        $skipped = @($results | Where-Object { $_.Action -eq 'Skipped' })
        $skipped | Should -HaveCount 1
        $skipped[0].Name | Should -BeExactly $script:DefenderName
        $skipped[0].Status | Should -BeLike 'Missing Microsoft Defender for Endpoint license*'
        @($results | Where-Object { $_.Action -eq 'WouldCreate' } | ForEach-Object { $_.Name }) | Should -Be @("[IHD] $script:M365AppsName")
        Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*requires a Microsoft Defender for Endpoint license*' }
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should send the baseline template reference and setting template references to Graph' {
        Mock Test-DefenderForEndpointLicense { $false } -ModuleName IntuneHydrationKit
        $script:CapturedItems = @()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            $script:CapturedItems = @($Items)
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Id 'new-id' -Type 'SecurityBaselinesPolicy' -Action 'Created' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName SecurityBaselines -TenantId $script:TenantGuid -Confirm:$false)

        @($results | Where-Object { $_.Action -eq 'Created' }) | Should -HaveCount 1
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $ResultType -eq 'SecurityBaselinesPolicy' }
        $script:CapturedItems | Should -HaveCount 1
        $script:CapturedItems[0].Url | Should -BeExactly '/deviceManagement/configurationPolicies'

        $body = $script:CapturedItems[0].BodyJson | ConvertFrom-Json
        $body.name | Should -BeExactly "[IHD] $script:M365AppsName"
        $body.description | Should -BeLike '*Imported by Intune Hydration Kit*'
        $body.templateReference.templateId | Should -BeExactly '90316f12-246d-44c6-a767-f87692e86083_3'
        $body.settings | Should -HaveCount 134
        $body.settings[0].settingInstance.settingInstanceTemplateReference.settingInstanceTemplateId | Should -Not -BeNullOrEmpty
        $body.settings[0].settingInstance.choiceSettingValue.settingValueTemplateReference.settingValueTemplateId | Should -Not -BeNullOrEmpty
    }

    It 'Should skip the security baselines when -Platform excludes Windows' {
        Mock Test-DefenderForEndpointLicense { $true } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName SecurityBaselines -TenantId $script:TenantGuid -Platform macOS -WhatIf)

        @($results | Where-Object { $_.Action -in @('WouldCreate', 'Created') }) | Should -HaveCount 0
        Should -Invoke Test-DefenderForEndpointLicense -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should delete kit-tagged baseline policies without a license check when -RemoveExisting' {
        Mock Test-DefenderForEndpointLicense { $false } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults {
            param($Uri)
            if ($Uri -like '*configurationPolicies*') {
                return @(
                    @{ id = 'm365'; name = "[IHD] Win - Security Baseline - Microsoft 365 Apps for Enterprise - Version 2512"; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'mde'; name = "[IHD] Win - Security Baseline - Microsoft Defender for Endpoint - Version 24H1"; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'other'; name = '[IHD] Win - OIB - Something Else'; description = 'Imported by Intune Hydration Kit' }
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

        $results = @(Import-IntuneBaseline -TemplateSetName SecurityBaselines -TenantId $script:TenantGuid -RemoveExisting -Confirm:$false)

        @($script:DeletedIds | Sort-Object) | Should -Be @('m365', 'mde')
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('SecurityBaselinesPolicy')
        Should -Invoke Test-DefenderForEndpointLicense -ModuleName IntuneHydrationKit -Times 0
    }
}

Describe 'Invoke-IntuneHydration -SecurityBaselines' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit
        Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit
    }

    It 'Should import the SecurityBaselines template set through Import-IntuneBaseline for Windows' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -SecurityBaselines -Platform Windows, macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            $TemplateSetName -eq 'SecurityBaselines' -and -not $BaselinePath -and
            (@($Platform) -join ',') -eq 'Windows' -and
            $WhatIf
        }
    }

    It 'Should skip the security baseline step when Windows is not selected' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -SecurityBaselines -Platform macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }
}
