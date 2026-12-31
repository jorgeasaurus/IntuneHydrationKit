#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
    $script:AppleUpdatesPath = Join-Path $script:RepoRoot 'Templates/AppleUpdates'
    $script:TenantGuid = '00000000-0000-0000-0000-000000000001'
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Apple software update templates' {
    BeforeAll {
        $script:TemplateFiles = @(Get-ChildItem -LiteralPath $script:AppleUpdatesPath -Filter '*.json' -File -Recurse)
    }

    It 'Should bundle latest-version and targeted-version templates for macOS and iOS/iPadOS' {
        $script:TemplateFiles | Should -HaveCount 4
        @($script:TemplateFiles | ForEach-Object { $_.BaseName }) | Sort-Object | Should -Be @(
            'iOS - Software Update - DDM Enforce Latest Version'
            'iOS - Software Update - DDM Enforce Targeted Version'
            'macOS - Software Update - DDM Enforce Latest Version'
            'macOS - Software Update - DDM Enforce Targeted Version'
        )
    }

    It 'Should keep <Name> a settings catalog policy for the platform of its folder' -ForEach @(
        @{ Name = 'macOS - Software Update - DDM Enforce Latest Version'; Folder = 'MACOS'; Platform = 'macOS' }
        @{ Name = 'macOS - Software Update - DDM Enforce Targeted Version'; Folder = 'MACOS'; Platform = 'macOS' }
        @{ Name = 'iOS - Software Update - DDM Enforce Latest Version'; Folder = 'IOS'; Platform = 'iOS' }
        @{ Name = 'iOS - Software Update - DDM Enforce Targeted Version'; Folder = 'IOS'; Platform = 'iOS' }
    ) {
        $path = Join-Path $script:AppleUpdatesPath "$Folder/IntuneManagement/SettingsCatalog/$Name.json"
        $template = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json

        $template.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceManagementConfigurationPolicy'
        $template.name | Should -BeExactly $Name
        $template.platforms | Should -BeExactly $Platform
        $template.technologies | Should -BeExactly 'mdm,appleRemoteManagement'
        $template.settings | Should -HaveCount 1
    }

    It 'Should use the DDM enforce latest settings with a 7-day delay at 02:00' {
        foreach ($file in @($script:TemplateFiles | Where-Object { $_.BaseName -like '*Latest Version' })) {
            $instance = (Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json).settings[0].settingInstance
            $instance.settingDefinitionId | Should -BeExactly 'ddm-latestsoftwareupdate_ddm-latestsoftwareupdate'

            $choice = $instance.groupSettingCollectionValue[0].children[0]
            $choice.settingDefinitionId | Should -BeExactly 'ddm-latestsoftwareupdate_enforcelatestsoftwareupdateversion'
            $choice.choiceSettingValue.value | Should -BeExactly 'ddm-latestsoftwareupdate_enforcelatestsoftwareupdateversion_0'

            $values = @{}
            foreach ($child in $choice.choiceSettingValue.children) {
                $values[$child.settingDefinitionId] = $child.simpleSettingValue.value
            }
            $values['ddm-latestsoftwareupdate_delayindays'] | Should -Be 7
            $values['ddm-latestsoftwareupdate_installtime'] | Should -BeExactly '02:00'
        }
    }

    It 'Should leave the target OS version and deadline of the targeted templates as placeholders' {
        foreach ($file in @($script:TemplateFiles | Where-Object { $_.BaseName -like '*Targeted Version' })) {
            $instance = (Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json).settings[0].settingInstance
            $instance.settingDefinitionId | Should -BeExactly 'enforcement_enforcement'

            $values = @{}
            foreach ($child in $instance.groupSettingCollectionValue[0].children) {
                $values[$child.settingDefinitionId] = $child.simpleSettingValue.value
            }
            $values.Keys | Sort-Object | Should -Be @('enforcement_targetlocaldatetime', 'enforcement_targetosversion')
            $values['enforcement_targetosversion'] | Should -BeExactly 'REPLACE_TARGET_OS_VERSION'
            $values['enforcement_targetlocaldatetime'] | Should -BeExactly 'REPLACE_TARGET_LOCAL_DATETIME'
        }
    }
}

Describe 'Import-IntuneBaseline with the Apple software update templates' {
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

    It 'Should plan the latest-version policies and skip the targeted ones under -WhatIf without writes' {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName AppleUpdates -BaselinePath $script:AppleUpdatesPath -TenantId $script:TenantGuid -WhatIf)

        $wouldCreate = @($results | Where-Object { $_.Action -eq 'WouldCreate' } | ForEach-Object { $_.Name }) | Sort-Object
        $wouldCreate | Should -Be @(
            '[IHD] iOS - Software Update - DDM Enforce Latest Version'
            '[IHD] macOS - Software Update - DDM Enforce Latest Version'
        )

        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('AppleUpdates/IOS/IntuneManagement', 'AppleUpdates/MACOS/IntuneManagement')

        $skipped = @($results | Where-Object { $_.Action -eq 'Skipped' })
        $skipped | Should -HaveCount 2
        foreach ($result in $skipped) {
            $result.Name | Should -BeLike '*Targeted Version'
            $result.Status | Should -BeExactly 'Requires customization: unfilled placeholder(s): REPLACE_TARGET_OS_VERSION, REPLACE_TARGET_LOCAL_DATETIME'
        }

        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should load the bundled AppleUpdates folder by default for -TemplateSetName AppleUpdates' {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName AppleUpdates -TenantId $script:TenantGuid -WhatIf)

        $results | Should -HaveCount 4
        @($results | Where-Object { $_.Name -like '*OIB*' }) | Should -HaveCount 0
    }

    It 'Should keep the OpenIntuneBaseline result types when no template set is given' {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TenantId $script:TenantGuid -Platform macOS -WhatIf)

        $results | Should -Not -BeNullOrEmpty
        @($results | Where-Object { $_.Type -like 'AppleUpdates/*' -or $_.Name -like '*Software Update - DDM*' }) | Should -HaveCount 0
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('MACOS/IntuneManagement')
    }

    It 'Should process only the <Platform> folder when -Platform <Platform>' -ForEach @(
        @{ Platform = 'iOS'; Prefix = 'iOS - ' }
        @{ Platform = 'macOS'; Prefix = 'macOS - ' }
    ) {
        Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName AppleUpdates -BaselinePath $script:AppleUpdatesPath -TenantId $script:TenantGuid -Platform $Platform -WhatIf)

        $results | Should -HaveCount 2
        foreach ($result in $results) {
            $result.Name | Should -BeLike "``[IHD``] $Prefix*"
        }
    }

    It 'Should send a targeted policy once its placeholders are filled in' {
        $customPath = Join-Path $TestDrive 'AppleUpdatesCustom'
        $settingsDir = Join-Path $customPath 'IOS/IntuneManagement/SettingsCatalog'
        [System.IO.Directory]::CreateDirectory($settingsDir) | Out-Null
        $sourcePath = Join-Path $script:AppleUpdatesPath 'IOS/IntuneManagement/SettingsCatalog/iOS - Software Update - DDM Enforce Targeted Version.json'
        $content = (Get-Content -LiteralPath $sourcePath -Raw).
        Replace('REPLACE_TARGET_OS_VERSION', '26.2').
        Replace('REPLACE_TARGET_LOCAL_DATETIME', '2027-01-31T02:00:00')
        [System.IO.File]::WriteAllText((Join-Path $settingsDir 'iOS - Software Update - DDM Enforce Targeted Version.json'), $content)

        $script:CapturedItems = @()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            $script:CapturedItems = @($Items)
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Id 'new-id' -Type 'BaselinePolicy' -Action 'Created' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneBaseline -TemplateSetName AppleUpdates -BaselinePath $customPath -TenantId $script:TenantGuid -Platform iOS -Confirm:$false)

        $results | Should -HaveCount 1
        $results[0].Action | Should -Be 'Created'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $ResultType -eq 'AppleUpdatesPolicy' }
        $script:CapturedItems | Should -HaveCount 1
        $script:CapturedItems[0].Type | Should -BeExactly 'AppleUpdates/IOS/IntuneManagement'
        $script:CapturedItems[0].Url | Should -BeExactly '/deviceManagement/configurationPolicies'

        $body = $script:CapturedItems[0].BodyJson | ConvertFrom-Json
        $body.name | Should -BeExactly '[IHD] iOS - Software Update - DDM Enforce Targeted Version'
        $body.platforms | Should -BeExactly 'iOS'
        $body.technologies | Should -BeExactly 'mdm,appleRemoteManagement'
        $children = $body.settings[0].settingInstance.groupSettingCollectionValue[0].children
        ($children | Where-Object settingDefinitionId -EQ 'enforcement_targetosversion').simpleSettingValue.value | Should -BeExactly '26.2'
        @($children | Where-Object settingDefinitionId -EQ 'enforcement_targetlocaldatetime') | Should -HaveCount 1
        # ConvertFrom-Json turns the deadline into a DateTime, so check the string that goes over the wire
        $script:CapturedItems[0].BodyJson | Should -Match '"settingDefinitionId":"enforcement_targetlocaldatetime","settingInstanceTemplateReference":null,"simpleSettingValue":\{[^}]*"value":"2027-01-31T02:00:00"'
    }

    It 'Should delete only kit-tagged iOS update policies when -Platform iOS -RemoveExisting' {
        Mock Get-GraphPagedResults {
            param($Uri)
            if ($Uri -like '*configurationPolicies*') {
                return @(
                    @{ id = 'ios-latest'; name = '[IHD] iOS - Software Update - DDM Enforce Latest Version'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'ios-targeted'; name = '[IHD] iOS - Software Update - DDM Enforce Targeted Version'; description = 'Imported by Intune Hydration Kit' }
                    @{ id = 'mac-latest'; name = '[IHD] macOS - Software Update - DDM Enforce Latest Version'; description = 'Imported by Intune Hydration Kit' }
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

        $results = @(Import-IntuneBaseline -TemplateSetName AppleUpdates -BaselinePath $script:AppleUpdatesPath -TenantId $script:TenantGuid -Platform iOS -RemoveExisting -Confirm:$false)

        @($script:DeletedIds | Sort-Object) | Should -Be @('ios-latest', 'ios-targeted')
        @($results | ForEach-Object { $_.Type }) | Sort-Object -Unique | Should -Be @('AppleUpdatesPolicy')
    }
}

Describe 'Invoke-IntuneHydration -AppleUpdates' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit
        Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit
    }

    It 'Should import the AppleUpdates template set through Import-IntuneBaseline for the selected Apple platforms' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -AppleUpdates -Platform macOS, Windows -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            $TemplateSetName -eq 'AppleUpdates' -and -not $BaselinePath -and
            (@($Platform) -join ',') -eq 'macOS' -and
            $WhatIf
        }
    }

    It 'Should skip the Apple update step when no Apple platform is selected' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -AppleUpdates -Platform Windows -WhatIf

        Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }
}
