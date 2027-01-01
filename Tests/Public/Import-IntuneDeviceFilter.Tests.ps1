#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Import-IntuneDeviceFilter' {
    BeforeAll {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
        Mock Start-Sleep -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should have TemplatePath parameter' {
            $command = Get-Command Import-IntuneDeviceFilter
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Platform parameter with ValidateSet' {
            $command = Get-Command Import-IntuneDeviceFilter
            $param = $command.Parameters['Platform']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'Windows'
            $validateSet.ValidValues | Should -Contain 'macOS'
            $validateSet.ValidValues | Should -Contain 'iOS'
            $validateSet.ValidValues | Should -Contain 'Android'
            $validateSet.ValidValues | Should -Contain 'All'
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneDeviceFilter
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneDeviceFilter
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Create Mode - Device Filters' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-Filters.json'
                        Name     = 'Windows-Filters.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "filters": [
        {
            "displayName": "Windows 11 Devices",
            "description": "Filter for Windows 11 devices",
            "platform": "windows10AndLater",
            "rule": "(device.osVersion -startsWith \"10.0.22000\")"
        }
    ]
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should prefetch existing filters' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                return @{ id = 'new-filter-id'; displayName = 'Windows 11 Devices' }
            } -ModuleName IntuneHydrationKit

            Import-IntuneDeviceFilter -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*assignmentFilters*'
            }
        }

        It 'Should skip filter if it already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = 'Windows 11 Devices'; description = 'Existing filter' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Skipped'
        }

        It 'Should create filter when existing object with same name is not tagged by kit' {
            Mock Test-HydrationKitObject { return $false } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = 'Windows 11 Devices'; description = 'Manually created filter' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
        }

        It 'Should create filter if it does not exist' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    # Batch creation response
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-filter-id'; displayName = 'Windows 11 Devices' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*$batch*'
            }
        }

        It 'Should append hydration marker to description' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    # Body may be a JSON string (from batch helper) or a hashtable
                    $parsed = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                    $parsed.requests[0].body.description | Should -BeLike '*Imported by Intune Hydration Kit*'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-filter-id'; displayName = 'Windows 11 Devices' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneDeviceFilter -Platform Windows
        }
    }

    Context 'Create Mode - Multiple Filters in Template' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-Filters.json'
                        Name     = 'Windows-Filters.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "filters": [
        {
            "displayName": "Windows 11 Devices",
            "platform": "windows10AndLater",
            "rule": "(device.osVersion -startsWith \"10.0.22000\")"
        },
        {
            "displayName": "Corporate Devices",
            "platform": "windows10AndLater",
            "rule": "(device.deviceOwnership -eq \"Corporate\")"
        }
    ]
}
'@
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    # Body may be a JSON string (from batch helper) or a hashtable
                    $parsed = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                    $responses = @()
                    foreach ($req in $parsed.requests) {
                        $responses += @{ id = $req.id; status = 201; body = @{ id = "filter-$($req.id)"; displayName = "Filter $($req.id)" } }
                    }
                    return @{ responses = $responses }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should create all filters from template in batch' {
            $result = Import-IntuneDeviceFilter -Platform Windows

            $result.Count | Should -Be 2
            ($result | Where-Object { $_.Action -eq 'Created' }).Count | Should -Be 2
            # Should be batched into a single request
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*$batch*'
            } -Times 1
        }
    }

    Context 'WhatIf Support' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Filters.json'; Name = 'Windows-Filters.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should not call POST when WhatIf is specified' {
            Import-IntuneDeviceFilter -Platform Windows -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST'
            } -Times 0
        }

        It 'Should return WouldCreate action when WhatIf is specified' {
            $result = Import-IntuneDeviceFilter -Platform Windows -WhatIf

            $result[0].Action | Should -Be 'WouldCreate'
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $script:deleteFilterTemplateDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-FilterDelete-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $script:deleteFilterTemplateDir -ItemType Directory -Force | Out-Null
            $script:deleteFilterTemplateFile = Join-Path $script:deleteFilterTemplateDir 'Windows-Filters.json'
            '{"filters":[]}' | Set-Content -Path $script:deleteFilterTemplateFile -Encoding utf8

            # Mock template path as existing but empty - RemoveExisting still needs to fetch existing filters
            Mock Test-Path { return $true } -ModuleName IntuneHydrationKit
            Mock Get-FilteredTemplates {
                @(Get-Item -Path $script:deleteFilterTemplateFile)
            } -ModuleName IntuneHydrationKit
            Mock Get-Content {
                '{"filters": []}'
            } -ModuleName IntuneHydrationKit
            # Return a HashSet that contains all test filter names
            Mock Get-TemplateDisplayNames {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                @('Filter 1', 'Hydration Filter', 'Manual Filter', 'Test Filter') | ForEach-Object { [void]$names.Add($_) }
                return $names
            } -ModuleName IntuneHydrationKit
        }

        AfterAll {
            Remove-Item -Path $script:deleteFilterTemplateDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Should list existing filters when RemoveExisting is specified' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = 'Filter 1'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneDeviceFilter -RemoveExisting -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*assignmentFilters*'
            }
        }

        It 'Should only delete filters with hydration marker' {
            Mock Test-HydrationKitObject {
                param($Description)
                return $Description -like '*Imported by Intune Hydration Kit*'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = 'Hydration Filter'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'filter-2'; displayName = 'Manual Filter'; description = 'Created manually' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -RemoveExisting -WhatIf

            $deletedFilters = $result | Where-Object { $_.Action -eq 'WouldDelete' }
            $deletedFilters.Count | Should -Be 1
            $deletedFilters[0].Name | Should -Be 'Hydration Filter'
        }

        It 'Should delete filters when RemoveExisting is specified' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = 'Test Filter'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    # Batch delete response
                    return @{
                        responses = @(
                            @{ id = '1'; status = 204 }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -RemoveExisting -Confirm:$false

            $result | Should -Not -BeNullOrEmpty
            # Filter out null entries that may appear in the results
            $deletedItems = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deletedItems.Count | Should -Be 1
            $deletedItems[0].Name | Should -Be 'Test Filter'
        }

        It 'Should skip a filter that assignments still use' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = 'Test Filter'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = '{ "_version": 3, "Message": "5001:An assignment filter is associated with existing assignments. Delete all the assignments for the filter and try again." }' } } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneDeviceFilter -RemoveExisting -Confirm:$false | Where-Object { $_ })

            $result | Should -HaveCount 1
            $result[0].Name | Should -Be 'Test Filter'
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly 'Device filter is used by one or more assignments. Remove the filter from those assignments, then delete it again.'
        }

        It 'Should verify the full filter object when the list response omits description' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/assignmentFilters/filter-1') {
                    return @{ id = 'filter-1'; displayName = 'Test Filter'; description = 'Imported by Intune Hydration Kit' }
                }
                if ($Method -eq 'GET' -and $Uri -like '*assignmentFilters?*') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = 'Test Filter' }
                        )
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 204 }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -RemoveExisting -Confirm:$false

            $deletedItems = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deletedItems | Should -HaveCount 1
            $deletedItems[0].Name | Should -Be 'Test Filter'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/assignmentFilters/filter-1'
            }
        }

        It 'Should only delete filters from platform-filtered templates' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
            Mock Get-TemplateDisplayNames {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                [void]$names.Add('Windows Filter')
                return $names
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'filter-1'; displayName = '[IHD] Windows Filter'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'filter-2'; displayName = '[IHD] iOS Filter'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows -RemoveExisting -WhatIf

            $wouldDelete = @($result | Where-Object { $_.Action -eq 'WouldDelete' })
            $wouldDelete.Count | Should -Be 1
            $wouldDelete[0].Name | Should -Be '[IHD] Windows Filter'
            Should -Invoke Get-TemplateDisplayNames -ModuleName IntuneHydrationKit -ParameterFilter {
                $TemplateFiles.Count -eq 1
            } -Times 1
        }
    }

    Context 'Error Handling' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Filters.json'; Name = 'Windows-Filters.json' })
            } -ModuleName IntuneHydrationKit
        }

        It 'Should handle API errors gracefully' {
            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST') { throw "API Error" }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result[0].Action | Should -Be 'Failed'
        }

        It 'Should return empty array when no templates found' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -BeNullOrEmpty
        }

        It 'Should handle missing filters array in template' {
            Mock Get-Content {
                '{"displayName": "Invalid Template"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike "*Missing 'filters' array*"
        }

        It 'Should skip filters missing displayName' {
            Mock Get-Content {
                '{"filters": [{"platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            # No result should be returned for invalid filter
            $result | Should -BeNullOrEmpty
        }

        It 'Should skip filters missing platform' {
            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -BeNullOrEmpty
        }

        It 'Should skip filters missing rule' {
            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "platform": "windows10AndLater"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'Pagination and throttle retry' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Filters.json'; Name = 'Windows-Filters.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"filters": [{"displayName": "Windows 11 Devices", "platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should skip a tagged filter that appears on a later page' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -notlike '*page=2*') {
                    return @{
                        value             = @()
                        '@odata.nextLink' = 'https://graph.microsoft.com/beta/deviceManagement/assignmentFilters?page=2'
                    }
                }
                if ($Method -eq 'GET') {
                    return @{
                        value             = @(@{ id = 'page-2-id'; displayName = '[IHD] Windows 11 Devices'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Id | Should -Be 'page-2-id'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 2 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*assignmentFilters*'
            }
        }

        It 'Should retry the existing-filter list after HTTP 429' {
            $script:listAttempts = 0
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    $script:listAttempts++
                    if ($script:listAttempts -eq 1) {
                        $exception = [System.Exception]::new('Too many requests')
                        $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                    }
                    return @{
                        value             = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 11 Devices'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $script:listAttempts | Should -Be 2
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 1 -Exactly
        }
    }

    Context 'Retry Logic' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Filters.json'; Name = 'Windows-Filters.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should handle batch API errors gracefully' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    throw "Batch API Error"
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneDeviceFilter -Platform Windows

            # Should return Failed result when batch fails
            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Failed'
        }
    }

    Context 'Platform Filtering' {
        It 'Should pass platform parameter to Get-FilteredTemplates' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            Import-IntuneDeviceFilter -Platform Windows

            Should -Invoke Get-FilteredTemplates -ModuleName IntuneHydrationKit -ParameterFilter {
                $Platform -contains 'Windows'
            }
        }
    }

    Context 'Result Structure' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Filters.json'; Name = 'Windows-Filters.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"filters": [{"displayName": "Test Filter", "platform": "windows10AndLater", "rule": "(device.osVersion -eq \"10.0\")"}]}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'filter-123'; displayName = 'Test Filter' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return results with correct structure' {
            $result = Import-IntuneDeviceFilter -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Test Filter'
            $result[0].Type | Should -Be 'DeviceFilter'
            $result[0].Id | Should -Be 'filter-123'
            $result[0].Action | Should -Be 'Created'
        }
    }
}
