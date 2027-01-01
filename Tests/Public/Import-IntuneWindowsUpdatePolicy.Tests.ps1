#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-IntuneWindowsUpdatePolicy' {
    Context 'Parameter Validation' {
        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneWindowsUpdatePolicy
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -BeTrue
        }

        It 'Should expose TemplatePath, Platform, and RemoveExisting parameters' {
            $command = Get-Command Import-IntuneWindowsUpdatePolicy
            $command.Parameters.ContainsKey('TemplatePath') | Should -BeTrue
            $command.Parameters.ContainsKey('Platform') | Should -BeTrue
            $command.Parameters.ContainsKey('RemoveExisting') | Should -BeTrue

            $validateSet = $command.Parameters['Platform'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'Windows'
            $validateSet.ValidValues | Should -Contain 'All'
        }
    }

    Context 'Bundled Templates - Create Mode' {
        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest { @{ value = @(); '@odata.nextLink' = $null } } -ModuleName IntuneHydrationKit
        }

        It 'Should report WouldCreate for all bundled feature and quality update templates under -WhatIf without Graph writes' {
            Mock Invoke-GraphBatchOperation {
                throw 'Batch operation must not run under -WhatIf'
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -WhatIf)

            $results | Should -HaveCount 4
            ($results.Name | Sort-Object) | Should -Be @(
                '[IHD] Windows 11 25H2 Feature Update'
                '[IHD] Windows 11 26H2 Feature Update'
                '[IHD] Windows Quality Updates - Hotpatch'
                '[IHD] Windows Quality Updates - Standard'
            )
            $results.Action | Sort-Object -Unique | Should -Be @('WouldCreate')
            $results.Status | Sort-Object -Unique | Should -Be @('DryRun')
            $results.Type | Sort-Object -Unique | Should -Be @('WindowsFeatureUpdateProfile', 'WindowsQualityUpdatePolicy')
            ($results.TemplatePath | Sort-Object) | Should -Be @(
                'WindowsUpdates/Windows-Feature-Update-25H2.json'
                'WindowsUpdates/Windows-Feature-Update-26H2.json'
                'WindowsUpdates/Windows-Quality-Update-Hotpatch.json'
                'WindowsUpdates/Windows-Quality-Update-Standard.json'
            )
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -ne 'GET' }
        }

        It 'Should create unassigned Windows feature update profiles and quality update policies with [IHD] prefix and hydration marker' {
            $script:capturedItemsByBaseUrl = @{}
            Mock Invoke-GraphBatchOperation {
                param($Items, $BaseUrl, $ResultType)
                $script:capturedItemsByBaseUrl[$BaseUrl] = @($Items)
                return @($Items | ForEach-Object {
                        New-HydrationResult -Name $_.Name -Path $_.Path -Platform $_.Platform -Type $ResultType -Action 'Created' -Status 'Success' -Id "id-$($_.Name)"
                    })
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -Confirm:$false)

            $results | Should -HaveCount 4
            $results.Action | Sort-Object -Unique | Should -Be @('Created')
            ($script:capturedItemsByBaseUrl.Keys | Sort-Object) | Should -Be @(
                '/deviceManagement/windowsFeatureUpdateProfiles'
                '/deviceManagement/windowsQualityUpdatePolicies'
            )
            $script:capturedItemsByBaseUrl['/deviceManagement/windowsFeatureUpdateProfiles'] | Should -HaveCount 2
            $script:capturedItemsByBaseUrl['/deviceManagement/windowsQualityUpdatePolicies'] | Should -HaveCount 2

            $qualityBodies = @($script:capturedItemsByBaseUrl['/deviceManagement/windowsQualityUpdatePolicies'] | ForEach-Object { $_.BodyJson | ConvertFrom-Json -AsHashtable })
            ($qualityBodies.displayName | Sort-Object) | Should -Be @(
                '[IHD] Windows Quality Updates - Hotpatch'
                '[IHD] Windows Quality Updates - Standard'
            )
            foreach ($body in $qualityBodies) {
                $body['@odata.type'] | Should -Be '#microsoft.graph.windowsQualityUpdatePolicy'
                $body['description'] | Should -Match 'Imported by Intune Hydration Kit'
                $body['roleScopeTagIds'] | Should -Be @('0')
                $body.ContainsKey('assignments') | Should -BeFalse
                @($body['approvalSettings']).Count | Should -BeGreaterThan 0
            }
            @($qualityBodies | Where-Object { $_['hotpatchEnabled'] -eq $true }) | Should -HaveCount 1
            @($qualityBodies | Where-Object { $_['hotpatchEnabled'] -eq $false }) | Should -HaveCount 1

            $bodies = @($script:capturedItemsByBaseUrl['/deviceManagement/windowsFeatureUpdateProfiles'] | ForEach-Object { $_.BodyJson | ConvertFrom-Json -AsHashtable })
            ($bodies.displayName | Sort-Object) | Should -Be @(
                '[IHD] Windows 11 25H2 Feature Update'
                '[IHD] Windows 11 26H2 Feature Update'
            )
            ($bodies.featureUpdateVersion | Sort-Object) | Should -Be @(
                'Windows 11, version 25H2'
                'Windows 11, version 26H2'
            )
            foreach ($body in $bodies) {
                $body['@odata.type'] | Should -Be '#microsoft.graph.windowsFeatureUpdateProfile'
                $body['description'] | Should -Match 'Imported by Intune Hydration Kit'
                $body['installFeatureUpdatesOptional'] | Should -BeFalse
                $body['installLatestWindows10OnWindows11IneligibleDevice'] | Should -BeFalse
                $body['roleScopeTagIds'] | Should -Be @('0')
                $body.ContainsKey('assignments') | Should -BeFalse
            }
        }

        It 'Should skip existing tagged policies (both prefixed and legacy unprefixed)' {
            Mock Invoke-MgGraphRequest {
                param($Uri)
                if ($Uri -like '*windowsQualityUpdatePolicies*') {
                    return @{
                        value             = @(
                            @{ id = 'existing-hotpatch'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'existing-standard'; displayName = 'Windows Quality Updates - Standard'; description = 'Imported by Intune Hydration Kit' }
                        )
                        '@odata.nextLink' = $null
                    }
                }
                @{
                    value             = @(
                        @{
                            id          = 'existing-25h2'
                            displayName = '[IHD] Windows 11 25H2 Feature Update'
                            description = 'Imported by Intune Hydration Kit'
                        }
                        @{
                            id          = 'existing-26h2'
                            displayName = 'Windows 11 26H2 Feature Update'
                            description = 'Imported by Intune Hydration Kit'
                        }
                    )
                    '@odata.nextLink' = $null
                }
            } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation {
                throw 'Should not batch create when all policies already exist'
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -Confirm:$false)

            $results | Should -HaveCount 4
            $results.Action | Sort-Object -Unique | Should -Be @('Skipped')
            $results.Status | Sort-Object -Unique | Should -Be @('Already exists')
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }

    Context 'Missing Windows Autopatch License' {
        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Test-WindowsAutopatchLicense { $false } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                throw 'Must not call windowsFeatureUpdateProfiles when license is missing'
            } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation {
                throw 'Must not batch POST when license is missing'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should skip all feature and quality update templates with a clear license message in live mode' {
            $results = @(Import-IntuneWindowsUpdatePolicy -Confirm:$false)

            $results | Should -HaveCount 4
            $results.Action | Sort-Object -Unique | Should -Be @('Skipped')
            foreach ($result in $results) {
                $result.Status | Should -Match 'Missing Windows Autopatch license'
                $result.Status | Should -Match 'Business Premium'
                $result.Type | Should -BeIn @('WindowsFeatureUpdateProfile', 'WindowsQualityUpdatePolicy')
                $result.TemplatePath | Should -BeLike 'WindowsUpdates/Windows-*-Update-*.json'
            }
            Should -Invoke Test-WindowsAutopatchLicense -ModuleName IntuneHydrationKit -Times 1 -Exactly
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should skip all feature and quality update templates with a clear license message under -WhatIf' {
            $results = @(Import-IntuneWindowsUpdatePolicy -WhatIf)

            $results | Should -HaveCount 4
            $results.Action | Sort-Object -Unique | Should -Be @('Skipped')
            $results[0].Status | Should -Match 'Missing Windows Autopatch license'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }

    Context 'Delete Mode (-RemoveExisting)' {
        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Uri)
                if ($Uri -like '*windowsQualityUpdatePolicies*') {
                    return @{
                        value             = @(
                            @{ id = 'kit-hotpatch'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Hotpatch on - Imported by Intune Hydration Kit' }
                            @{ id = 'admin-hotpatch'; displayName = '[IHD] Windows Quality Updates - Hotpatch'; description = 'Made by an admin' }
                            @{ id = 'other-quality'; displayName = '[IHD] Something Else'; description = 'Imported by Intune Hydration Kit' }
                        )
                        '@odata.nextLink' = $null
                    }
                }
                @{
                    value             = @(
                        @{
                            id          = 'kit-25h2'
                            displayName = '[IHD] Windows 11 25H2 Feature Update'
                            description = 'Pins targeted Windows devices - Imported by Intune Hydration Kit'
                        }
                        @{
                            id          = 'manual-26h2'
                            displayName = '[IHD] Windows 11 26H2 Feature Update'
                            description = 'Created manually by an admin'
                        }
                        @{
                            id          = 'unrelated-kit'
                            displayName = '[IHD] Unrelated Feature Update'
                            description = 'Imported by Intune Hydration Kit'
                        }
                    )
                    '@odata.nextLink' = $null
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should report WouldDelete only for kit-marked policies matching bundled templates under -WhatIf' {
            Mock Invoke-GraphBatchOperation {
                throw 'Should not batch delete under -WhatIf'
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -RemoveExisting -WhatIf)

            $results | Should -HaveCount 2
            ($results.Name | Sort-Object) | Should -Be @(
                '[IHD] Windows 11 25H2 Feature Update'
                '[IHD] Windows Quality Updates - Hotpatch'
            )
            $results.Action | Sort-Object -Unique | Should -Be @('WouldDelete')
            $results.Status | Sort-Object -Unique | Should -Be @('DryRun')
            ($results.Type | Sort-Object) | Should -Be @('WindowsFeatureUpdateProfile', 'WindowsQualityUpdatePolicy')
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should batch delete only kit-marked policies matching bundled templates' {
            $script:deletedItems = [System.Collections.Generic.List[object]]::new()
            $script:deleteBaseUrls = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-GraphBatchOperation {
                param($Items, $BaseUrl, $ResultType)
                foreach ($item in $Items) { $script:deletedItems.Add($item) }
                $script:deleteBaseUrls.Add($BaseUrl)
                return @($Items | ForEach-Object {
                        New-HydrationResult -Name $_.Name -Id $_.Id -Type $ResultType -Action 'Deleted' -Status 'Success'
                    })
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -RemoveExisting -Confirm:$false)

            $results | Should -HaveCount 2
            $results.Action | Sort-Object -Unique | Should -Be @('Deleted')
            ($script:deletedItems.Id | Sort-Object) | Should -Be @('kit-25h2', 'kit-hotpatch')
            ($script:deleteBaseUrls | Sort-Object) | Should -Be @(
                '/deviceManagement/windowsFeatureUpdateProfiles'
                '/deviceManagement/windowsQualityUpdatePolicies'
            )
        }

        It 'Should be a clean no-op without listing feature or quality update policies when the Autopatch license is missing' {
            Mock Test-WindowsAutopatchLicense { $false } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                throw 'Response status code does not indicate success: Forbidden (403)'
            } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation {
                throw 'Must not batch delete when license is missing'
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -RemoveExisting -Confirm:$false)

            $results | Should -HaveCount 0
            Should -Invoke Test-WindowsAutopatchLicense -ModuleName IntuneHydrationKit -Times 1 -Exactly
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should return zero deletes without throwing when templates lack displayName' {
            $emptyNameDir = Join-Path $TestDrive 'WindowsUpdatesEmptyNames'
            New-Item -Path $emptyNameDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $emptyNameDir 'Windows-Unnamed.json') -Value '{"@odata.type":"#microsoft.graph.windowsFeatureUpdateProfile"}' -Encoding utf8

            Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                return @{ value = @(@{ id = 'fu-1'; displayName = '[IHD] Feature'; description = 'Imported by Intune Hydration Kit' }); '@odata.nextLink' = $null }
            } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation { throw 'Should not delete when template name set is empty' } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $emptyNameDir -RemoveExisting -Confirm:$false)

            $results | Should -BeNullOrEmpty
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }

    Context 'Edge Cases and Invalid Templates' {
        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
        }

        It 'Should return empty array and warn when TemplatePath does not exist' {
            $missingPath = Join-Path $TestDrive 'DoesNotExist'

            $results = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $missingPath -WarningAction SilentlyContinue)

            $results | Should -BeNullOrEmpty
        }

        It 'Should report Failed for templates missing displayName or @odata.type and Skipped for unsupported @odata.type' {
            $customDir = Join-Path $TestDrive 'InvalidWinUpdates'
            New-Item -Path $customDir -ItemType Directory -Force | Out-Null
            '{"displayName":"Missing OData"}' | Set-Content -Path (Join-Path $customDir 'Windows-Missing-OData.json') -Encoding utf8
            '{"@odata.type":"#microsoft.graph.unknownUpdatePolicy","displayName":"Unknown Update"}' | Set-Content -Path (Join-Path $customDir 'Windows-Unknown.json') -Encoding utf8

            $results = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $customDir -WarningAction SilentlyContinue)

            $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
            $skipped = @($results | Where-Object { $_.Action -eq 'Skipped' })
            $failed | Should -HaveCount 1
            $failed[0].Status | Should -Be 'Missing displayName or @odata.type'
            $skipped | Should -HaveCount 1
            $skipped[0].Status | Should -Be 'Unsupported @odata.type: #microsoft.graph.unknownUpdatePolicy'
        }
    }

    Context 'Bundled Quality Update Templates' {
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

    Context 'Quality Update Policy Create' {
        BeforeAll {
            $script:QualityTemplateDir = Join-Path $TestDrive 'QualityWindowsUpdates'
            New-Item -Path $script:QualityTemplateDir -ItemType Directory -Force | Out-Null
            @{
                '@odata.type'    = '#microsoft.graph.windowsQualityUpdatePolicy'
                displayName      = 'Windows Quality Updates - Hotpatch'
                description      = 'Hotpatch on'
                roleScopeTagIds  = @('0')
                hotpatchEnabled  = $true
                approvalSettings = @(
                    @{
                        '@odata.type'                = '#microsoft.graph.windowsQualityUpdateApprovalSetting'
                        windowsQualityUpdateCadence  = 'monthly'
                        windowsQualityUpdateCategory = 'security'
                        approvalMethodType           = 'automatic'
                        deferredDeploymentInDay      = 0
                    }
                )
            } | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $script:QualityTemplateDir 'Windows-Quality-Update-Hotpatch.json') -Encoding utf8
        }

        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit
        }

        It 'Lists and creates at the quality update endpoint only' {
            $script:qualityBatch = $null
            Mock Invoke-MgGraphRequest { @{ value = @(); '@odata.nextLink' = $null } } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation {
                param($Items, $BaseUrl, $ResultType)
                $script:qualityBatch = @{ Items = @($Items); BaseUrl = $BaseUrl; ResultType = $ResultType }
                return @($Items | ForEach-Object { New-HydrationResult -Name $_.Name -Type $ResultType -Action 'Created' -Status 'Success' -Id 'new-id' })
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:QualityTemplateDir -Confirm:$false)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Name | Should -Be '[IHD] Windows Quality Updates - Hotpatch'
            $result[0].Type | Should -Be 'WindowsQualityUpdatePolicy'
            $script:qualityBatch.BaseUrl | Should -Be '/deviceManagement/windowsQualityUpdatePolicies'
            $body = $script:qualityBatch.Items[0].BodyJson | ConvertFrom-Json -AsHashtable
            $body['hotpatchEnabled'] | Should -BeTrue
            $body['description'] | Should -Match 'Imported by Intune Hydration Kit'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/windowsQualityUpdatePolicies*'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Uri -like '*windowsFeatureUpdateProfiles*' }
        }

        It 'Reports a lookup failure and makes no write when existing quality update policies cannot be listed' {
            Mock Invoke-MgGraphRequest { throw 'list failed' } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation { throw 'Must not create when the lookup failed' } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $script:QualityTemplateDir -Confirm:$false -WarningAction SilentlyContinue)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }
}
