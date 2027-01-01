#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-IntuneAppProtectionPolicy' {
    BeforeAll {
        # Catch-all mock prevents real Graph API calls (which would hang on auth)
        Mock Invoke-MgGraphRequest { return @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should have TemplatePath parameter' {
            $command = Get-Command Import-IntuneAppProtectionPolicy
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Platform parameter with ValidateSet' {
            $command = Get-Command Import-IntuneAppProtectionPolicy
            $param = $command.Parameters['Platform']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'iOS'
            $validateSet.ValidValues | Should -Contain 'Android'
            $validateSet.ValidValues | Should -Contain 'All'
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneAppProtectionPolicy
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneAppProtectionPolicy
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Template Loading' {
        It 'Should return empty array when template directory does not exist' {
            $result = Import-IntuneAppProtectionPolicy -TemplatePath 'TestDrive:\NonExistent'

            $result | Should -BeNullOrEmpty
        }

        It 'Should return empty array when no templates found' {
            New-Item -Path 'TestDrive:\EmptyAppProtection' -ItemType Directory -Force | Out-Null

            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -TemplatePath 'TestDrive:\EmptyAppProtection'

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'Create Mode - Android Policy' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Android-AppProtection.json'
                        Name     = 'Android-AppProtection.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.androidManagedAppProtection",
    "displayName": "Android MAM Policy",
    "description": "Test Android app protection"
}
'@
            } -ModuleName IntuneHydrationKit

            Mock Copy-DeepObject {
                param($InputObject)
                return $InputObject
            } -ModuleName IntuneHydrationKit

            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
            Mock New-HydrationDescription { return "Imported by Intune Hydration Kit" } -ModuleName IntuneHydrationKit
        }

        It 'Should skip policy if it already exists and is tagged' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{
                                id          = 'existing-id'
                                displayName = '[IHD] Android MAM Policy'
                                description = 'Imported by Intune Hydration Kit'
                            }) 
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' })
            $skipped.Count | Should -BeGreaterOrEqual 1
        }

        It 'Should create policy when it does not exist' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                return @([PSCustomObject]@{ Name = '[IHD] Android MAM Policy'; Type = 'AppProtection'; Action = 'Created'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit
        }

        It 'Should preserve targeted apps in the create payload' {
            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.androidManagedAppProtection",
    "displayName": "Android MAM Policy",
    "description": "Test Android app protection",
    "apps": [
        {
            "mobileAppIdentifier": {
                "@odata.type": "#microsoft.graph.androidMobileAppIdentifier",
                "packageId": "com.microsoft.office.outlook"
            }
        }
    ]
}
'@
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                param($Items)
                $body = $Items[0].BodyJson | ConvertFrom-Json
                $body.apps | Should -Not -BeNullOrEmpty
                $body.apps[0].mobileAppIdentifier.packageId | Should -Be 'com.microsoft.office.outlook'
                return @([PSCustomObject]@{ Name = '[IHD] Android MAM Policy'; Type = 'AppProtection'; Action = 'Created'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            Import-IntuneAppProtectionPolicy | Out-Null

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1
        }
    }

    Context 'WhatIf Support' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\iOS-AppProtection.json'; Name = 'iOS-AppProtection.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.iosManagedAppProtection", "displayName": "iOS MAM Policy", "description": ""}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
            Mock New-HydrationDescription { return "Imported by Intune Hydration Kit" } -ModuleName IntuneHydrationKit
        }

        It 'Should return WouldCreate action when WhatIf is specified' {
            $result = Import-IntuneAppProtectionPolicy -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
        }

        It 'Should not call batch operation when WhatIf is specified' {
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

            Import-IntuneAppProtectionPolicy -WhatIf

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should prefetch only the selected platform endpoint' {
            Import-IntuneAppProtectionPolicy -Platform iOS -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*deviceAppManagement/iosManagedAppProtections*'
            } -Times 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Uri -like '*deviceAppManagement/androidManagedAppProtections*'
            }
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $script:deleteAppProtectionTemplateDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-AppProtectionDelete-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $script:deleteAppProtectionTemplateDir -ItemType Directory -Force | Out-Null
            $script:deleteAppProtectionTemplateFile = Join-Path $script:deleteAppProtectionTemplateDir 'Android-AppProtection.json'
            '{"@odata.type":"#microsoft.graph.androidManagedAppProtection","displayName":"Test Policy"}' | Set-Content -Path $script:deleteAppProtectionTemplateFile -Encoding utf8

            Mock Get-FilteredTemplates {
                @(Get-Item -Path $script:deleteAppProtectionTemplateFile)
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.androidManagedAppProtection", "displayName": "Test Policy"}'
            } -ModuleName IntuneHydrationKit
        }

        AfterAll {
            Remove-Item -Path $script:deleteAppProtectionTemplateDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Should only delete policies with hydration marker and matching template names' {
            Mock Test-HydrationKitObject {
                param($Description)
                return $Description -like '*Imported by Intune Hydration Kit*'
            } -ModuleName IntuneHydrationKit

            Mock Get-TemplateDisplayNames {
                $hashSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $hashSet.Add('Test Policy') | Out-Null
                return $hashSet
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'policy-2'; displayName = 'Manual Policy'; description = 'Created manually' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                return @([PSCustomObject]@{ Name = '[IHD] Test Policy'; Type = 'AppProtection'; Action = 'Deleted'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -RemoveExisting -Confirm:$false

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted.Count | Should -Be 1
            $deleted[0].Name | Should -Be '[IHD] Test Policy'
        }

        It 'Should return WouldDelete in WhatIf mode' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Get-TemplateDisplayNames {
                $hashSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $hashSet.Add('Test Policy') | Out-Null
                return $hashSet
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -RemoveExisting -WhatIf

            $wouldDelete = @($result | Where-Object { $_.Action -eq 'WouldDelete' })
            $wouldDelete.Count | Should -Be 1
        }

        It 'Should delete only from the selected platform endpoint' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Get-TemplateDisplayNames {
                $hashSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $hashSet.Add('Test Policy') | Out-Null
                return $hashSet
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*iosManagedAppProtections*') {
                    return @{
                        value = @(
                            @{ id = 'ios-policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*androidManagedAppProtections*') {
                    throw 'Android endpoint should not be queried'
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                return @([PSCustomObject]@{ Name = '[IHD] Test Policy'; Type = 'AppProtection'; Action = 'Deleted'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -Platform iOS -RemoveExisting -Confirm:$false

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted.Count | Should -Be 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*deviceAppManagement/iosManagedAppProtections*'
            } -Times 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Uri -like '*deviceAppManagement/androidManagedAppProtections*'
            }
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $BaseUrl -eq '/deviceAppManagement/iosManagedAppProtections'
            } -Times 1
        }
    }

    Context 'Error Handling' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Android-Bad.json'; Name = 'Android-Bad.json' })
            } -ModuleName IntuneHydrationKit
        }

        It 'Should handle template with missing displayName or @odata.type' {
            Mock Get-Content { '{"description": "missing required fields"}' } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy

            $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
            $failed.Count | Should -Be 1
            $failed[0].Status | Should -BeLike '*Missing displayName*'
        }
    }

    Context 'Pagination and throttle retry' {
        BeforeEach {
            Mock Start-Sleep -ModuleName IntuneHydrationKit
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Android-AppProtection.json'
                        Name     = 'Android-AppProtection.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.androidManagedAppProtection", "displayName": "Android MAM Policy", "description": "Test Android app protection"}'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should skip a tagged policy that appears on a later page' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*androidManagedAppProtections*' -and $Uri -notlike '*page=2*') {
                    return @{
                        value             = @()
                        '@odata.nextLink' = 'https://graph.microsoft.com/beta/deviceAppManagement/androidManagedAppProtections?page=2'
                    }
                }
                if ($Method -eq 'GET') {
                    return @{
                        value             = @(@{ id = 'page-2-id'; displayName = '[IHD] Android MAM Policy'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -Platform Android

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' })
            $skipped | Should -HaveCount 1
            $skipped[0].Id | Should -Be 'page-2-id'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 2 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*androidManagedAppProtections*'
            }
        }

        It 'Should retry the existing-policy list after HTTP 429' {
            $script:listAttempts = 0
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*androidManagedAppProtections*') {
                    $script:listAttempts++
                    if ($script:listAttempts -eq 1) {
                        $exception = [System.Exception]::new('Too many requests')
                        $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                    }
                    return @{
                        value             = @(@{ id = 'existing-id'; displayName = '[IHD] Android MAM Policy'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
                if ($Method -eq 'GET') {
                    return @{ value = @(); '@odata.nextLink' = $null }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneAppProtectionPolicy -Platform Android

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' })
            $skipped | Should -HaveCount 1
            $script:listAttempts | Should -Be 2
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 1 -Exactly
        }
    }
}
