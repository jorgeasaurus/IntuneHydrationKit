#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Import-IntuneWindowsUpdatePolicy' {
    BeforeAll {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Start-Sleep -ModuleName IntuneHydrationKit

        $script:TemplateDir = Join-Path $TestDrive 'WindowsUpdates'
        New-Item -Path $script:TemplateDir -ItemType Directory -Force | Out-Null
        @{
            '@odata.type'    = '#microsoft.graph.windowsQualityUpdatePolicy'
            displayName      = 'Windows Quality Updates - Hotpatch'
            description      = 'Hotpatch on'
            roleScopeTagIds  = @('0')
            hotpatchEnabled  = $true
            approvalSettings = @(
                @{
                    '@odata.type'                 = '#microsoft.graph.windowsQualityUpdateApprovalSetting'
                    windowsQualityUpdateCadence  = 'monthly'
                    windowsQualityUpdateCategory = 'security'
                    approvalMethodType           = 'automatic'
                    deferredDeploymentInDay      = 0
                }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $script:TemplateDir 'Windows-Quality-Update-Hotpatch.json') -Encoding utf8
    }

    Context 'Bundled templates' {
        It 'Ships a standard and a hotpatch quality update policy, unassigned' {
            $bundledDir = Join-Path $PSScriptRoot '..\..\Templates\WindowsUpdates'
            $templates = @(Get-ChildItem -Path $bundledDir -Filter '*.json' -File | ForEach-Object { Get-Content -Path $_.FullName -Raw | ConvertFrom-Json })

            $quality = @($templates | Where-Object { $_.'@odata.type' -eq '#microsoft.graph.windowsQualityUpdatePolicy' })
            $quality.Count | Should -Be 2
            @($quality | Where-Object { $_.hotpatchEnabled -eq $true }).Count | Should -Be 1
            @($quality | Where-Object { $_.hotpatchEnabled -eq $false }).Count | Should -Be 1
            foreach ($template in $quality) {
                $template.PSObject.Properties['assignments'] | Should -BeNullOrEmpty
                @($template.approvalSettings).Count | Should -BeLessOrEqual 6
                foreach ($setting in $template.approvalSettings) {
                    $setting.windowsQualityUpdateCadence | Should -BeIn @('monthly', 'outOfBand')
                    $setting.windowsQualityUpdateCategory | Should -BeIn @('all', 'security', 'nonSecurity')
                    $setting.approvalMethodType | Should -BeIn @('manual', 'automatic')
                }
            }
        }

        It 'Documents the VBS and Windows 11 24H2 requirements on the hotpatch template' {
            $hotpatch = Get-Content -Path (Join-Path $PSScriptRoot '..\..\Templates\WindowsUpdates\Windows-Quality-Update-Hotpatch.json') -Raw | ConvertFrom-Json
            $hotpatch.description | Should -Match 'VBS'
            $hotpatch.description | Should -Match '24H2'
        }
    }

    Context 'Create' {
        It 'Creates the policy at the quality update endpoint with the marker and import prefix' {
            Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                return @{ id = 'new-policy-id' }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir)

            $result.Count | Should -Be 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Name | Should -Be '[IHD] Windows Quality Updates - Hotpatch'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/windowsQualityUpdatePolicies' -and
                ($Body | ConvertFrom-Json).displayName -eq '[IHD] Windows Quality Updates - Hotpatch' -and
                ($Body | ConvertFrom-Json).description -match 'Imported by Intune Hydration Kit' -and
                ($Body | ConvertFrom-Json).hotpatchEnabled -eq $true -and
                -not ($Body | ConvertFrom-Json).PSObject.Properties['assignments']
            }
        }

        It 'Makes no write under -WhatIf' {
            Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir -WhatIf)

            $result[0].Action | Should -Be 'WouldCreate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -ne 'GET' }
        }

        It 'Skips a policy the kit already created' {
            Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                @{ value = @(@{ id = 'existing-id'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Hotpatch on - Imported by Intune Hydration Kit' }) }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir)

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already exists'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }

        It 'Skips with a license status and makes no write when the tenant lacks the Autopatch entitlement' {
            Mock Test-WindowsDriverUpdateLicense { $false } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir)

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Match 'Windows Autopatch license'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }

        It 'Skips with a license status before listing when the tenant lacks the Autopatch entitlement' {
            Mock Test-WindowsDriverUpdateLicense { $false } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest { throw 'Forbidden' } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir)

            $result.Count | Should -Be 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Match 'Windows Autopatch license'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Reports a lookup failure and makes no write when existing policies cannot be listed' {
            Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { throw 'list failed' }
                return @{ id = 'unexpected' }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir -WarningAction SilentlyContinue)

            $result[0].Action | Should -Be 'Failed'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }
    }

    Context 'Delete' {
        BeforeEach {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(
                            @{ id = 'kit-id'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Hotpatch on - Imported by Intune Hydration Kit' }
                            @{ id = 'admin-id'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Made by an admin' }
                            @{ id = 'other-id'; displayName = '[IHD] Something Else'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Deletes only policies with the marker and a template name' {
            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir -RemoveExisting -Confirm:$false)

            @($result | Where-Object Action -eq 'Deleted').Count | Should -Be 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'DELETE' -and $Uri -eq 'beta/deviceManagement/windowsQualityUpdatePolicies/kit-id'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter { $Method -eq 'DELETE' }
        }

        It 'Reports WouldDelete and deletes nothing under -WhatIf' {
            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:TemplateDir -RemoveExisting -WhatIf)

            @($result | Where-Object Action -eq 'WouldDelete').Count | Should -Be 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'DELETE' }
        }
    }
}
