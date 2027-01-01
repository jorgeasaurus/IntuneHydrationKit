#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
    $script:MaintenanceWindowsPath = Join-Path $script:RepoRoot 'Templates/MaintenanceWindows'
    $script:SettingsCatalogPath = Join-Path $script:MaintenanceWindowsPath 'WINDOWS/IntuneManagement/SettingsCatalog'
    $script:TenantGuid = '00000000-0000-0000-0000-000000000001'
    $script:DefinitionPrefix = 'device_vendor_msft_maintenancewindows_'

    function Get-MaintenanceWindowChild {
        param($ChoiceInstance, [string]$Name)
        @($ChoiceInstance.choiceSettingValue.children | Where-Object { $_.settingDefinitionId -eq "$script:DefinitionPrefix$Name" })
    }

    # Setting template IDs from configurationPolicyTemplates/376dba80-ed56-46a7-9975-a655e95ff24c_1/settingTemplates.
    # Graph rejects a template policy whose root settings omit these with "TemplateReference not found for SettingInstance".
    function Assert-MaintenanceWindowRootTemplateReference {
        param($Settings)
        $workload = $Settings[0].settingInstance
        $workload.settingDefinitionId | Should -BeExactly "${script:DefinitionPrefix}workloadtype"
        $workload.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly 'a582b4f4-3a25-474b-8425-4de7a0b4363d'
        @($workload.choiceSettingCollectionValue) | Should -HaveCount 1
        $workload.choiceSettingCollectionValue[0].settingValueTemplateReference.settingValueTemplateId | Should -BeExactly '66ab3b65-4c46-4380-aa60-b05250a86b4d'
        $workload.choiceSettingCollectionValue[0].settingValueTemplateReference.useTemplateDefault | Should -BeFalse

        $enabled = $Settings[1].settingInstance
        $enabled.settingDefinitionId | Should -BeExactly "${script:DefinitionPrefix}enablemaintenancewindows"
        $enabled.settingInstanceTemplateReference.settingInstanceTemplateId | Should -BeExactly '1604f223-5f9b-47f0-9906-4c624c2f3d06'
        $enabled.choiceSettingValue.settingValueTemplateReference.settingValueTemplateId | Should -BeExactly '32a09fc8-4de9-481b-b2f6-8ea8f8a1462f'
        $enabled.choiceSettingValue.settingValueTemplateReference.useTemplateDefault | Should -BeFalse

        foreach ($child in @($enabled.choiceSettingValue.children)) {
            $child.settingInstanceTemplateReference | Should -BeNullOrEmpty
        }
    }
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Windows update maintenance window templates' {
    BeforeAll {
        $script:TemplateFiles = @(Get-ChildItem -LiteralPath $script:MaintenanceWindowsPath -Filter '*.json' -File -Recurse)
        $script:Templates = @{}
        foreach ($file in $script:TemplateFiles) {
            $script:Templates[$file.BaseName] = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
        }
    }

    It 'Should bundle a weekly and a monthly maintenance window in the WINDOWS settings catalog folder' {
        $script:TemplateFiles | Should -HaveCount 2
        foreach ($file in $script:TemplateFiles) {
            $file.DirectoryName | Should -Be (Get-Item -LiteralPath $script:SettingsCatalogPath).FullName
        }
        @($script:Templates.Keys | Sort-Object) | Should -Be @(
            'Win - Maintenance Window - Monthly Fourth Saturday'
            'Win - Maintenance Window - Weekly Sunday Overnight'
        )
    }

    It 'Should make <_> a Maintenance windows template policy for Windows MDM' -ForEach @(
        'Win - Maintenance Window - Monthly Fourth Saturday'
        'Win - Maintenance Window - Weekly Sunday Overnight'
    ) {
        $template = $script:Templates[$_]
        $template.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceManagementConfigurationPolicy'
        $template.name | Should -BeExactly $_
        $template.platforms | Should -BeExactly 'windows10'
        $template.technologies | Should -BeExactly 'mdm'
        $template.templateReference.templateId | Should -BeExactly '376dba80-ed56-46a7-9975-a655e95ff24c_1'
        $template.templateReference.templateFamily | Should -BeExactly 'maintenanceWindows'
        $template.description | Should -Match 'Windows 11, version 24H2 with KB5077181 \(build 26100\.7840\)'
    }

    It 'Should set the Updates workload and turn maintenance windows on with a valid schedule in <_>' -ForEach @(
        'Win - Maintenance Window - Monthly Fourth Saturday'
        'Win - Maintenance Window - Weekly Sunday Overnight'
    ) {
        $settings = @($script:Templates[$_].settings)
        $settings | Should -HaveCount 2

        $workload = $settings[0].settingInstance
        $workload.settingDefinitionId | Should -BeExactly "${script:DefinitionPrefix}workloadtype"
        @($workload.choiceSettingCollectionValue.value) | Should -Be @("${script:DefinitionPrefix}workloadtype_1")

        $enabled = $settings[1].settingInstance
        $enabled.settingDefinitionId | Should -BeExactly "${script:DefinitionPrefix}enablemaintenancewindows"
        $enabled.choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}enablemaintenancewindows_1"

        @($enabled.choiceSettingValue.children | ForEach-Object { $_.settingDefinitionId -replace "^$script:DefinitionPrefix", '' }) | Sort-Object |
            Should -Be @('duration', 'repeatschedule', 'startdate', 'starttime', 'updateaction')

        $duration = (Get-MaintenanceWindowChild $enabled 'duration')[0].simpleSettingValue.value
        $duration | Should -BeGreaterOrEqual 2
        $duration | Should -BeLessOrEqual 24
        (Get-MaintenanceWindowChild $enabled 'startdate')[0].simpleSettingValue.value | Should -Match '^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$'
        (Get-MaintenanceWindowChild $enabled 'starttime')[0].simpleSettingValue.value | Should -Match '^([01]\d|2[0-3]):[0-5]\d$'
    }

    It 'Should carry the Maintenance windows setting template references on the root settings in <_>' -ForEach @(
        'Win - Maintenance Window - Monthly Fourth Saturday'
        'Win - Maintenance Window - Weekly Sunday Overnight'
    ) {
        Assert-MaintenanceWindowRootTemplateReference -Settings @($script:Templates[$_].settings)
    }

    It 'Should restrict installs and restarts to Sunday 23:00 for 4 hours in the weekly template' {
        $enabled = $script:Templates['Win - Maintenance Window - Weekly Sunday Overnight'].settings[1].settingInstance

        (Get-MaintenanceWindowChild $enabled 'updateaction')[0].choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}updateaction_2"
        $repeat = (Get-MaintenanceWindowChild $enabled 'repeatschedule')[0]
        $repeat.choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}repeatschedule_3"
        $days = @($repeat.choiceSettingValue.children)
        $days | Should -HaveCount 1
        $days[0].settingDefinitionId | Should -BeExactly "${script:DefinitionPrefix}weeklydayselection"
        @($days[0].choiceSettingCollectionValue.value) | Should -Be @("${script:DefinitionPrefix}weeklydayselection_1")
        (Get-MaintenanceWindowChild $enabled 'duration')[0].simpleSettingValue.value | Should -Be 4
        (Get-MaintenanceWindowChild $enabled 'starttime')[0].simpleSettingValue.value | Should -BeExactly '23:00'
    }

    It 'Should restrict all update actions to the fourth Saturday at 22:00 for 6 hours in the monthly template' {
        $enabled = $script:Templates['Win - Maintenance Window - Monthly Fourth Saturday'].settings[1].settingInstance

        (Get-MaintenanceWindowChild $enabled 'updateaction')[0].choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}updateaction_1"
        $repeat = (Get-MaintenanceWindowChild $enabled 'repeatschedule')[0]
        $repeat.choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}repeatschedule_4"
        $monthly = @($repeat.choiceSettingValue.children)
        $monthly | Should -HaveCount 1
        $monthly[0].choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}monthlyscheduletype_2"
        (Get-MaintenanceWindowChild $monthly[0] 'weekinmonth')[0].choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}weekinmonth_4"
        (Get-MaintenanceWindowChild $monthly[0] 'dayoftheweek')[0].choiceSettingValue.value | Should -BeExactly "${script:DefinitionPrefix}dayoftheweek_7"
        (Get-MaintenanceWindowChild $enabled 'duration')[0].simpleSettingValue.value | Should -Be 6
        (Get-MaintenanceWindowChild $enabled 'starttime')[0].simpleSettingValue.value | Should -BeExactly '22:00'
    }
}

Describe 'Import-IntuneBaseline with the maintenance window templates' {
    BeforeAll {
        Mock Invoke-MgGraphRequest { throw 'No Graph calls are expected in this test.' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
        Mock Test-WindowsDriverUpdateLicense { throw 'Maintenance windows must not need the driver update license.' } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit {
            $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
            $script:ImportPrefix = '[IHD] '
        }
    }

    It 'Should plan both policies under -WhatIf without writes' {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName MaintenanceWindows -TenantId $script:TenantGuid -WhatIf)

        $results | Should -HaveCount 2
        @($results | ForEach-Object { $_.Action }) | Sort-Object -Unique | Should -Be @('WouldCreate')
        @($results | ForEach-Object { $_.Name }) | Sort-Object | Should -Be @(
            '[IHD] Win - Maintenance Window - Monthly Fourth Saturday'
            '[IHD] Win - Maintenance Window - Weekly Sunday Overnight'
        )
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('MaintenanceWindows/WINDOWS/IntuneManagement')

        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should import nothing when -Platform <_>' -ForEach @('macOS', 'iOS', 'Android') {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName MaintenanceWindows -TenantId $script:TenantGuid -Platform $_ -WhatIf -WarningAction SilentlyContinue)

        @($results | Where-Object { $_.Action -eq 'WouldCreate' }) | Should -HaveCount 0
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should send the template reference and nested schedule to configurationPolicies' {
        $script:CapturedItems = @()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            $script:CapturedItems = @($Items)
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Id 'new-id' -Type 'MaintenanceWindowsPolicy' -Action 'Created' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName MaintenanceWindows -TenantId $script:TenantGuid -Platform Windows -Confirm:$false)

        $results | Should -HaveCount 2
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $ResultType -eq 'MaintenanceWindowsPolicy' }
        $script:CapturedItems | Should -HaveCount 2

        $weekly = $script:CapturedItems | Where-Object { $_.Name -eq '[IHD] Win - Maintenance Window - Weekly Sunday Overnight' }
        $weekly.Url | Should -BeExactly '/deviceManagement/configurationPolicies'
        $weekly.Type | Should -BeExactly 'MaintenanceWindows/WINDOWS/IntuneManagement'

        $body = $weekly.BodyJson | ConvertFrom-Json
        $body.name | Should -BeExactly '[IHD] Win - Maintenance Window - Weekly Sunday Overnight'
        $body.platforms | Should -BeExactly 'windows10'
        $body.technologies | Should -BeExactly 'mdm'
        $body.templateReference.templateId | Should -BeExactly '376dba80-ed56-46a7-9975-a655e95ff24c_1'
        $body.description | Should -Match 'Imported by Intune Hydration Kit'
        @($body.settings) | Should -HaveCount 2
        @($body.settings | Where-Object { $_.PSObject.Properties['id'] }) | Should -HaveCount 0
        $weekly.BodyJson | Should -Match '"value":"device_vendor_msft_maintenancewindows_weeklydayselection_1"'
        $weekly.BodyJson | Should -Match '"settingDefinitionId":"device_vendor_msft_maintenancewindows_startdate","settingInstanceTemplateReference":null,"simpleSettingValue":\{[^}]*"value":"2027-01-03"'
        Assert-MaintenanceWindowRootTemplateReference -Settings @($body.settings)

        $monthly = $script:CapturedItems | Where-Object { $_.Name -eq '[IHD] Win - Maintenance Window - Monthly Fourth Saturday' }
        $monthlyBody = $monthly.BodyJson | ConvertFrom-Json
        $monthlyBody.templateReference.templateId | Should -BeExactly '376dba80-ed56-46a7-9975-a655e95ff24c_1'
        Assert-MaintenanceWindowRootTemplateReference -Settings @($monthlyBody.settings)
    }

    It 'Should delete only kit-tagged maintenance window policies with a template name when -RemoveExisting' {
        Mock Get-GraphPagedResults {
            param($Uri)
            if ($Uri -like '*configurationPolicies*') {
                return @(
                    @{ id = 'weekly'; name = '[IHD] Win - Maintenance Window - Weekly Sunday Overnight'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'monthly'; name = '[IHD] Win - Maintenance Window - Monthly Fourth Saturday'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'other'; name = '[IHD] Win - Maintenance Window - Custom'; description = 'Imported by Intune Hydration Kit' }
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

        $results = @(Import-IntuneBaseline -TemplateSetName MaintenanceWindows -TenantId $script:TenantGuid -Platform Windows -RemoveExisting -Confirm:$false)

        @($script:DeletedIds | Sort-Object) | Should -Be @('monthly', 'weekly')
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('MaintenanceWindowsPolicy')
    }
}

Describe 'Invoke-IntuneHydration -MaintenanceWindows' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit
        Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit
    }

    It 'Should import the MaintenanceWindows template set through Import-IntuneBaseline for Windows' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -MaintenanceWindows -Platform Windows, macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            $TemplateSetName -eq 'MaintenanceWindows' -and -not $BaselinePath -and
            (@($Platform) -join ',') -eq 'Windows' -and
            $WhatIf
        }
    }

    It 'Should skip the maintenance window step when Windows is not selected' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -MaintenanceWindows -Platform macOS -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }
}
