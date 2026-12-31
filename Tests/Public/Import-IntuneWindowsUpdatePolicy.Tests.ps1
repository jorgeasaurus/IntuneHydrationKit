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

        It 'Should report WouldCreate for bundled 25H2 and 26H2 templates under -WhatIf without Graph writes' {
            Mock Invoke-GraphBatchOperation {
                throw 'Batch operation must not run under -WhatIf'
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -WhatIf)

            $results | Should -HaveCount 2
            ($results.Name | Sort-Object) | Should -Be @(
                '[IHD] Windows 11 25H2 Feature Update'
                '[IHD] Windows 11 26H2 Feature Update'
            )
            $results.Action | Sort-Object -Unique | Should -Be @('WouldCreate')
            $results.Status | Sort-Object -Unique | Should -Be @('DryRun')
            $results.Type | Sort-Object -Unique | Should -Be @('WindowsFeatureUpdateProfile')
            ($results.TemplatePath | Sort-Object) | Should -Be @(
                'WindowsUpdates/Windows-Feature-Update-25H2.json'
                'WindowsUpdates/Windows-Feature-Update-26H2.json'
            )
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Method -ne 'GET' }
        }

        It 'Should create unassigned Windows feature update profiles with [IHD] prefix and hydration marker' {
            $script:capturedItems = @()
            $script:capturedBaseUrl = $null
            Mock Invoke-GraphBatchOperation {
                param($Items, $BaseUrl, $ResultType)
                $script:capturedItems = @($Items)
                $script:capturedBaseUrl = $BaseUrl
                return @($Items | ForEach-Object {
                        New-HydrationResult -Name $_.Name -Path $_.Path -Platform $_.Platform -Type $ResultType -Action 'Created' -Status 'Success' -Id "id-$($_.Name)"
                    })
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -Confirm:$false)

            $results | Should -HaveCount 2
            $results.Action | Sort-Object -Unique | Should -Be @('Created')
            $script:capturedBaseUrl | Should -Be '/deviceManagement/windowsFeatureUpdateProfiles'
            $script:capturedItems | Should -HaveCount 2

            $bodies = @($script:capturedItems | ForEach-Object { $_.BodyJson | ConvertFrom-Json -AsHashtable })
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

            $results | Should -HaveCount 2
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

        It 'Should skip all feature update templates with a clear license message in live mode' {
            $results = @(Import-IntuneWindowsUpdatePolicy -Confirm:$false)

            $results | Should -HaveCount 2
            $results.Action | Sort-Object -Unique | Should -Be @('Skipped')
            foreach ($result in $results) {
                $result.Status | Should -Match 'Missing Windows Autopatch license'
                $result.Status | Should -Match 'Business Premium'
                $result.Type | Should -Be 'WindowsFeatureUpdateProfile'
                $result.TemplatePath | Should -BeLike 'WindowsUpdates/Windows-Feature-Update-*.json'
            }
            Should -Invoke Test-WindowsAutopatchLicense -ModuleName IntuneHydrationKit -Times 1 -Exactly
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should skip all feature update templates with a clear license message under -WhatIf' {
            $results = @(Import-IntuneWindowsUpdatePolicy -WhatIf)

            $results | Should -HaveCount 2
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

            $results | Should -HaveCount 1
            $results[0].Name | Should -Be '[IHD] Windows 11 25H2 Feature Update'
            $results[0].Action | Should -Be 'WouldDelete'
            $results[0].Status | Should -Be 'DryRun'
            $results[0].Type | Should -Be 'WindowsFeatureUpdateProfile'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should batch delete only kit-marked policies matching bundled templates' {
            $script:deletedItems = @()
            Mock Invoke-GraphBatchOperation {
                param($Items, $ResultType)
                $script:deletedItems = @($Items)
                return @($Items | ForEach-Object {
                        New-HydrationResult -Name $_.Name -Id $_.Id -Type $ResultType -Action 'Deleted' -Status 'Success'
                    })
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneWindowsUpdatePolicy -RemoveExisting -Confirm:$false)

            $results | Should -HaveCount 1
            $results[0].Action | Should -Be 'Deleted'
            $script:deletedItems | Should -HaveCount 1
            $script:deletedItems[0].Id | Should -Be 'kit-25h2'
        }

        It 'Should be a clean no-op without listing feature update profiles when the Autopatch license is missing' {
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
}
