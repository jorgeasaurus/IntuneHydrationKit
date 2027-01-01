#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:BundledTemplatesPath = Join-Path $script:RepoRoot 'Templates'
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-IntuneRemediation' {
    BeforeEach {
        InModuleScope IntuneHydrationKit -Parameters @{ TemplatesRoot = $script:BundledTemplatesPath } {
            param($TemplatesRoot)
            $script:TemplatesPath = $TemplatesRoot
            $script:ImportPrefix = '[IHD] '
            $script:StrictImportPrefix = $false
        }

        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Test-WindowsRemediationLicense { $true } -ModuleName IntuneHydrationKit
        Mock Get-IntuneProactiveRemediationAvailability {
            [pscustomobject]@{
                IsAvailable = $true
                Status      = 'Available'
                Message     = 'Proactive remediations are available.'
            }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Invoke-HydrationGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should support ShouldProcess and expose expected parameters' {
            $command = Get-Command Import-IntuneRemediation
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -BeTrue
            $command.Parameters.ContainsKey('TemplatePath') | Should -BeTrue
            $command.Parameters.ContainsKey('Platform') | Should -BeTrue
            $command.Parameters.ContainsKey('RemoveExisting') | Should -BeTrue
            $command.Parameters['RemoveExisting'].ParameterType | Should -Be ([switch])

            $validateSet = $command.Parameters['Platform'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Be @('Windows', 'All')
        }

        It 'Should return empty array when template directory does not exist' {
            $result = @(Import-IntuneRemediation -TemplatePath (Join-Path $TestDrive 'MissingRemediations') -WarningAction SilentlyContinue)

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'License and feature gating' {
        It 'Should skip all bundled templates with a clear message when Windows Remediations license is missing' {
            Mock Test-WindowsRemediationLicense { $false } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -Confirm:$false)

            $results | Should -HaveCount 2
            foreach ($result in $results) {
                $result.Action | Should -BeExactly 'Skipped'
                $result.Type | Should -BeExactly 'Remediation'
                $result.Status | Should -BeLike '*Missing Windows Remediations license*Windows Enterprise E3/E5*'
            }
            @($results.Name | Sort-Object) | Should -Be @(
                '[IHD] Windows - Disk Cleanup'
                '[IHD] Windows - Time Synchronization'
            )
            @($results.TemplatePath | Sort-Object) | Should -Be @(
                'Remediations/Windows-Disk-Cleanup/Windows-Disk-Cleanup.json'
                'Remediations/Windows-Time-Sync/Windows-Time-Sync.json'
            )

            Should -Invoke Get-IntuneProactiveRemediationAvailability -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should also skip under -WhatIf when license is missing without touching Graph' {
            Mock Test-WindowsRemediationLicense { $false } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -WhatIf)

            $results | Should -HaveCount 2
            @($results | Where-Object { $_.Action -eq 'Skipped' }) | Should -HaveCount 2
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should skip all templates when deviceHealthScripts endpoint is unavailable' {
            Mock Get-IntuneProactiveRemediationAvailability {
                [pscustomobject]@{
                    IsAvailable = $false
                    Status      = 'FeatureUnavailable'
                    Message     = 'Device health scripts are not available in this tenant.'
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -Confirm:$false)

            $results | Should -HaveCount 2
            foreach ($result in $results) {
                $result.Action | Should -BeExactly 'Skipped'
                $result.Status | Should -BeExactly 'Device health scripts are not available in this tenant.'
            }
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }

        It 'Should skip delete mode cleanly when deviceHealthScripts endpoint is unavailable' {
            Mock Get-IntuneProactiveRemediationAvailability {
                [pscustomobject]@{
                    IsAvailable = $false
                    Status      = 'FeatureUnavailable'
                    Message     = 'Device health scripts are not available in this tenant.'
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -RemoveExisting -Confirm:$false)

            $results | Should -HaveCount 1
            $results[0].Action | Should -BeExactly 'Skipped'
            $results[0].Status | Should -BeExactly 'Device health scripts are not available in this tenant.'
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'DELETE' }
        }
    }

    Context 'Bundled Templates - WhatIf and Create Mode' {
        It 'Should preview all bundled remediation templates with -WhatIf and make no tenant writes' {
            $results = @(Import-IntuneRemediation -WhatIf)

            $results | Should -HaveCount 2
            foreach ($result in $results) {
                $result.Action | Should -BeExactly 'WouldCreate'
                $result.Status | Should -BeExactly 'DryRun'
                $result.Type | Should -BeExactly 'Remediation'
            }
            @($results.Name | Sort-Object) | Should -Be @(
                '[IHD] Windows - Disk Cleanup'
                '[IHD] Windows - Time Synchronization'
            )
            @($results.TemplatePath | Sort-Object) | Should -Be @(
                'Remediations/Windows-Disk-Cleanup/Windows-Disk-Cleanup.json'
                'Remediations/Windows-Time-Sync/Windows-Time-Sync.json'
            )

            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -in @('POST', 'PATCH', 'PUT', 'DELETE')
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -in @('POST', 'PATCH', 'PUT', 'DELETE')
            }
        }

        It 'Should create bundled remediations unassigned with base64-encoded detection and remediation scripts' {
            $script:PostedBodies = [System.Collections.Generic.List[object]]::new()
            $script:PostIndex = 0
            Mock Invoke-HydrationGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceHealthScripts') {
                    $script:PostIndex++
                    $parsed = $Body | ConvertFrom-Json
                    $script:PostedBodies.Add($parsed)
                    return @{ id = "rem-$($script:PostIndex)"; displayName = $parsed.displayName }
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -Platform Windows -Confirm:$false)

            $results | Should -HaveCount 2
            @($results | Where-Object { $_.Action -eq 'Created' -and $_.Status -eq 'Success' }) | Should -HaveCount 2
            $script:PostedBodies | Should -HaveCount 2

            foreach ($body in $script:PostedBodies) {
                $body.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceHealthScript'
                $body.displayName | Should -BeLike '`[IHD`] Windows - *'
                $body.description | Should -BeLike '*Imported by Intune Hydration Kit*'
                $body.runAsAccount | Should -BeExactly 'system'
                $body.runAs32Bit | Should -BeFalse
                $body.enforceSignatureCheck | Should -BeFalse
                $body.isGlobalScript | Should -BeFalse
                @($body.roleScopeTagIds) | Should -Be @('0')
                $body.PSObject.Properties['assignments'] | Should -BeNullOrEmpty
                $body.PSObject.Properties['detectionScriptFile'] | Should -BeNullOrEmpty
                $body.PSObject.Properties['remediationScriptFile'] | Should -BeNullOrEmpty

                $decodedDetect = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$body.detectionScriptContent))
                $decodedRemediate = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$body.remediationScriptContent))
                [string]::IsNullOrWhiteSpace($decodedDetect) | Should -BeFalse
                [string]::IsNullOrWhiteSpace($decodedRemediate) | Should -BeFalse
            }

            $diskBody = $script:PostedBodies | Where-Object { $_.displayName -eq '[IHD] Windows - Disk Cleanup' }
            $diskDetect = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$diskBody.detectionScriptContent))
            $diskRemediate = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$diskBody.remediationScriptContent))
            $diskDetect | Should -Match 'AvailableFreeSpace'
            $diskRemediate | Should -Match 'Test-PathChainSafe'
            $diskRemediate | Should -Match 'wuauserv'
            $diskRemediate | Should -Match 'wuRestartError'

            $timeBody = $script:PostedBodies | Where-Object { $_.displayName -eq '[IHD] Windows - Time Synchronization' }
            $timeDetect = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$timeBody.detectionScriptContent))
            $timeRemediate = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String([string]$timeBody.remediationScriptContent))
            $timeDetect | Should -Match 'W32Time'
            $timeDetect | Should -Match '4C4F434C'
            $timeDetect | Should -Not -Match 'Local CMOS Clock|Free-running System Clock'
            $timeRemediate | Should -Match 'w32tm\.exe'

            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Uri -like '*/assign*' }
        }

        It 'Should skip existing kit-tagged remediations and recreate when targeted GET returns 404' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                $uriText = [string]$Uri
                if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceManagement/deviceHealthScripts/existing-disk') {
                    return @{ id = 'existing-disk'; displayName = '[IHD] Windows - Disk Cleanup' }
                }
                if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceManagement/deviceHealthScripts/stale-time') {
                    $ex = [System.Exception]::new('Not found')
                    $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 404 -Force
                    throw $ex
                }
                if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceManagement/deviceHealthScripts?')) {
                    return @{
                        value = @(
                            @{ id = 'existing-disk'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'stale-time'; displayName = 'Windows - Time Synchronization'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-HydrationGraphRequest {
                param($Method)
                if ($Method -eq 'POST') {
                    return @{ id = 'created-time' }
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -Confirm:$false)

            $disk = $results | Where-Object { $_.Name -eq '[IHD] Windows - Disk Cleanup' }
            $time = $results | Where-Object { $_.Name -eq '[IHD] Windows - Time Synchronization' }
            $disk.Action | Should -BeExactly 'Skipped'
            $disk.Status | Should -BeExactly 'Already exists'
            $disk.Id | Should -BeExactly 'existing-disk'
            $time.Action | Should -BeExactly 'Created'
            $time.Id | Should -BeExactly 'created-time'
        }

        It 'Should isolate strict custom prefix runs from [IHD] and bare remediations' {
            InModuleScope IntuneHydrationKit {
                $script:ImportPrefix = '[smokeps] '
                $script:StrictImportPrefix = $true
            }

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                $uriText = [string]$Uri
                if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceManagement/deviceHealthScripts?')) {
                    return @{
                        value = @(
                            @{ id = 'ihd-disk'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'bare-time'; displayName = 'Windows - Time Synchronization'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $script:StrictCreatedNames = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-HydrationGraphRequest {
                param($Method, $Body)
                if ($Method -eq 'POST') {
                    $parsed = $Body | ConvertFrom-Json
                    $script:StrictCreatedNames.Add($parsed.displayName)
                    return @{ id = "strict-$($script:StrictCreatedNames.Count)" }
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -Confirm:$false)

            @($results | Where-Object { $_.Action -eq 'Created' }) | Should -HaveCount 2
            @($script:StrictCreatedNames | Sort-Object) | Should -Be @(
                '[smokeps] Windows - Disk Cleanup'
                '[smokeps] Windows - Time Synchronization'
            )
        }

        It 'Should reject script paths that traverse outside the template folder' {
            $badRoot = Join-Path $TestDrive 'BadRemediationTraversal'
            $subDir = Join-Path $badRoot 'Windows-Bad'
            New-Item -Path $subDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $badRoot 'outside.ps1') -Value 'Write-Output "outside"' -Encoding utf8
            @{
                '@odata.type'       = '#microsoft.graph.deviceHealthScript'
                displayName         = 'Windows - Bad Path'
                description         = 'Traversal test'
                detectionScriptFile = '../outside.ps1'
            } | ConvertTo-Json | Set-Content -Path (Join-Path $subDir 'Windows-Bad.json') -Encoding utf8

            $results = @(Import-IntuneRemediation -TemplatePath $badRoot -Confirm:$false)

            $results | Should -HaveCount 1
            $results[0].Action | Should -BeExactly 'Failed'
            $results[0].Status | Should -Match 'resolves outside template root'
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }
    }

    Context 'Delete Mode' {
        It 'Should delete only kit-tagged remediations matching bundled templates and ignore WinGet or untagged scripts' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceHealthScripts?*') {
                    return @{
                        value = @(
                            @{ id = 'disk-1'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Disk cleanup - Imported by Intune Hydration Kit' }
                            @{ id = 'disk-2'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Duplicate - Imported by Intune Hydration Kit' }
                            @{ id = 'disk-admin'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Admin created manually' }
                            @{ id = 'winget-sys'; displayName = 'WinGet App Updates (System)'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $script:DeletedUris = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-HydrationGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'DELETE') {
                    $script:DeletedUris.Add($Uri)
                    return @{}
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -RemoveExisting -Confirm:$false)

            @($script:DeletedUris | Sort-Object) | Should -Be @(
                'beta/deviceManagement/deviceHealthScripts/disk-1'
                'beta/deviceManagement/deviceHealthScripts/disk-2'
            )
            @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
        }

        It 'Should report WouldDelete under -RemoveExisting -WhatIf without calling DELETE' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceHealthScripts?*') {
                    return @{
                        value = @(
                            @{ id = 'time-1'; displayName = '[IHD] Windows - Time Synchronization'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -RemoveExisting -WhatIf)

            $results | Should -HaveCount 1
            $results[0].Action | Should -BeExactly 'WouldDelete'
            $results[0].Id | Should -BeExactly 'time-1'
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'DELETE' }
        }

        It 'Should record structured 403 Failed result when marker verification fails in delete mode' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                $uriText = [string]$Uri
                if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceManagement/deviceHealthScripts?')) {
                    return @{
                        value = @(
                            @{ id = 'rem-403'; displayName = '[IHD] Windows - Disk Cleanup' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-HydrationGraphRequest {
                param($Method, $Uri)
                $uriText = [string]$Uri
                if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceManagement/deviceHealthScripts/rem-403') {
                    $ex = [System.Exception]::new('Access denied')
                    $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 403 -Force
                    $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphForbidden', 'PermissionDenied', $null)
                    $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"Forbidden","message":"Insufficient privileges"}}')
                    throw $rec
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -RemoveExisting -Confirm:$false -WarningAction SilentlyContinue)

            $results | Should -HaveCount 1
            $results[0].Action | Should -BeExactly 'Failed'
            $results[0].Id | Should -BeExactly 'rem-403'
            $results[0].HttpStatus | Should -Be 403
            $results[0].ErrorCode | Should -BeExactly 'Forbidden'
            Should -Invoke Invoke-HydrationGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'DELETE' }
        }

        It 'Should report Skipped Already deleted when DELETE returns 404' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceHealthScripts?*') {
                    return @{
                        value = @(
                            @{ id = 'gone-1'; displayName = '[IHD] Windows - Disk Cleanup'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-HydrationGraphRequest {
                param($Method)
                if ($Method -eq 'DELETE') {
                    $ex = [System.Exception]::new('Not found')
                    $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 404 -Force
                    $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'NotFound', 'ObjectNotFound', $null)
                    $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"NotFound","message":"Not found"}}')
                    throw $rec
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneRemediation -RemoveExisting -Confirm:$false)

            $results | Should -HaveCount 1
            $results[0].Action | Should -BeExactly 'Skipped'
            $results[0].Status | Should -BeExactly 'Already deleted'
            $results[0].HttpStatus | Should -Be 404
        }
    }
}

Describe 'Invoke-IntuneHydration -Remediations' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit
        Mock Import-IntuneRemediation {
            New-HydrationResult -Name '[IHD] Windows - Disk Cleanup' -Type 'Remediation' -Action 'WouldCreate' -Status 'DryRun'
        } -ModuleName IntuneHydrationKit
    }

    It 'Should invoke Import-IntuneRemediation and stamp ImportKey remediations for Windows' {
        $run = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -Remediations -Platform Windows, macOS -WhatIf

        Should -Invoke Import-IntuneRemediation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
            (@($Platform) -join ',') -eq 'Windows' -and
            $WhatIf
        }
        $run.Results | Should -HaveCount 1
        $run.Results[0].ImportKey | Should -BeExactly 'remediations'
    }

    It 'Should skip Import-IntuneRemediation when Windows is not in the selected platforms' {
        $null = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -Remediations -Platform macOS -WhatIf

        Should -Invoke Import-IntuneRemediation -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }
}
