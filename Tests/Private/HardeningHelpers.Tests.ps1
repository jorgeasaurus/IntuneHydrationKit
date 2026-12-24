#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    function script:New-TestJwt {
        param([hashtable]$Claims)
        $h = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"alg":"none","typ":"JWT"}')).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        $p = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Claims | ConvertTo-Json -Compress -Depth 5))).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        return "$h.$p.sig"
    }
}

Describe 'Hardening tests for previously uncovered private helpers' {
    Context 'Invoke-HydrationDeleteCandidates' {
        BeforeEach {
            Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        }

        It 'Should return empty immediately when Candidates is empty' {
            Mock Invoke-GraphBatchOperation { throw 'Should not be called' } -ModuleName IntuneHydrationKit

            $result = @(InModuleScope IntuneHydrationKit {
                    Invoke-HydrationDeleteCandidates -Candidates @() -ResultType 'BaselinePolicy' -Label 'policies'
                })

            $result | Should -BeNullOrEmpty
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should return WouldDelete results without calling Graph in WhatIf mode' {
            Mock Invoke-GraphBatchOperation { throw 'Should not be called in WhatIf' } -ModuleName IntuneHydrationKit

            $candidates = @(@{ Name = '[IHD] Policy A'; Id = 'id-1'; Url = '/deviceManagement/configurationPolicies/id-1' })
            $result = @(InModuleScope IntuneHydrationKit -Parameters @{ Items = $candidates } {
                    Invoke-HydrationDeleteCandidates -Candidates $Items -ResultType 'BaselinePolicy' -Label 'policies' -WhatIf
                })

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldDelete'
            $result[0].Name | Should -Be '[IHD] Policy A'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should delegate to Invoke-GraphBatchOperation DELETE when confirmed' {
            Mock Invoke-GraphBatchOperation {
                @([pscustomobject]@{ Name = $Items[0].Name; Action = 'Deleted'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $candidates = @(@{ Name = '[IHD] Policy A'; Id = 'id-1'; Url = '/deviceManagement/configurationPolicies/id-1' })
            $result = @(InModuleScope IntuneHydrationKit -Parameters @{ Items = $candidates } {
                    Invoke-HydrationDeleteCandidates -Candidates $Items -ResultType 'BaselinePolicy' -Label 'policies' -Confirm:$false
                })

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Deleted'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter { $Operation -eq 'DELETE' }
        }
    }

    Context 'New-HydrationLookupFailedResult' {
        BeforeEach {
            Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        }

        It 'Should emit create-mode duplicate-avoidance message by default' {
            $result = InModuleScope IntuneHydrationKit {
                New-HydrationLookupFailedResult -Name '[IHD] Test Policy' -Type 'BaselinePolicy'
            }

            $result.Action | Should -Be 'Failed'
            $result.Status | Should -Be 'Existing objects could not be read; not created to avoid a duplicate'
        }

        It 'Should emit delete-mode message with structured HttpStatus and ErrorCode from ErrorRecord' {
            $ex = [System.Exception]::new('Too many requests')
            $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
            $err = [System.Management.Automation.ErrorRecord]::new($ex, 'Throttle', 'LimitsExceeded', $null)
            $err.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"TooManyRequests","message":"Slow down"}}')

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRec = $err } {
                New-HydrationLookupFailedResult -Name 'Device filters' -Type 'DeviceFilter' -Delete -ErrorRecord $ErrorRec
            }

            $result.Action | Should -Be 'Failed'
            $result.HttpStatus | Should -Be 429
            $result.ErrorCode | Should -Be 'TooManyRequests'
            $result.Status | Should -BeLike 'Existing objects could not be read; delete incomplete*'
        }
    }

    Context 'Get-HydrationAccessTokenPermission' {
        It 'Should identify app-only tokens with roles and no scp claim' {
            $jwt = New-TestJwt -Claims @{ roles = @('DeviceManagementConfiguration.ReadWrite.All') }
            $perm = InModuleScope IntuneHydrationKit -Parameters @{ Token = $jwt } {
                Get-HydrationAccessTokenPermission -AccessToken $Token
            }

            $perm.AppOnly | Should -BeTrue
            @($perm.Scopes) | Should -BeNullOrEmpty
        }

        It 'Should extract delegated scopes and mark AppOnly false' {
            $jwt = New-TestJwt -Claims @{ scp = 'User.Read Group.ReadWrite.All' }
            $perm = InModuleScope IntuneHydrationKit -Parameters @{ Token = $jwt } {
                Get-HydrationAccessTokenPermission -AccessToken $Token
            }

            $perm.AppOnly | Should -BeFalse
            $perm.Scopes | Should -Contain 'User.Read'
            $perm.Scopes | Should -Contain 'Group.ReadWrite.All'
        }

        It 'Should return non-app-only empty scopes for opaque non-JWT tokens' {
            $perm = InModuleScope IntuneHydrationKit {
                Get-HydrationAccessTokenPermission -AccessToken 'opaque-not-a-jwt'
            }

            $perm.AppOnly | Should -BeFalse
            @($perm.Scopes) | Should -BeNullOrEmpty
        }
    }

    Context 'Test-HydrationGraphWorkloadAccess' {
        It 'Should return no issues when all workload probes succeed' {
            Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit

            $issues = @(InModuleScope IntuneHydrationKit {
                    Test-HydrationGraphWorkloadAccess -Imports @{ deviceFilters = $true }
                })

            $issues | Should -BeNullOrEmpty
        }

        It 'Should report actionable access issues when a workload probe returns 403' {
            Mock Invoke-MgGraphRequest {
                $ex = [System.Exception]::new('Forbidden')
                $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 403 -Force
                throw [System.Management.Automation.ErrorRecord]::new($ex, 'Forbidden', 'PermissionDenied', $null)
            } -ModuleName IntuneHydrationKit

            $issues = @(InModuleScope IntuneHydrationKit {
                    Test-HydrationGraphWorkloadAccess -Imports @{ deviceFilters = $true }
                })

            $issues.Count | Should -BeGreaterThan 0
            ($issues -join ' ') | Should -Match '403|Forbidden|DeviceManagementConfiguration'
        }
    }

    Context 'WinGet remediation definition, description, body, and architecture normalization' {
        It 'Should group machine-scoped templates into System remediation definition with fingerprint description' {
            $templates = @(
                [pscustomobject]@{ packageIdentifier = 'Microsoft.Edge'; package = [pscustomobject]@{ match = [pscustomobject]@{ scope = 'machine' } } }
                [pscustomobject]@{ packageIdentifier = '7zip.7zip'; package = [pscustomobject]@{ match = [pscustomobject]@{ scope = 'machine' } } }
                [pscustomobject]@{ packageIdentifier = 'Anthropic.ClaudeCode'; package = [pscustomobject]@{ match = [pscustomobject]@{ scope = 'user' } } }
            )

            $def = InModuleScope IntuneHydrationKit -Parameters @{ Set = $templates } {
                Get-WinGetRemediationDefinition -Scope system -TemplateSet $Set
            }

            $def.Scope | Should -Be 'system'
            $def.RunAsAccount | Should -Be 'system'
            $def.DisplayName | Should -Be 'WinGet App Updates (System)'
            @($def.PackageIdentifiers) | Should -Be @('7zip.7zip', 'Microsoft.Edge')
            $def.Description | Should -Match 'WinGetPackageCount: 2'
            $def.Description | Should -Match 'WinGetPackageFingerprint: [0-9A-F]{16}'
            $def.Description | Should -Match 'Imported by Intune Hydration Kit'
        }

        It 'Should build base64-encoded remediation body with create-only properties only when requested' {
            Mock Save-HydrationGeneratedScript { $null } -ModuleName IntuneHydrationKit

            $def = [pscustomobject]@{
                Scope              = 'system'
                DisplayName        = 'WinGet App Updates (System)'
                RunAsAccount       = 'system'
                PackageIdentifiers = @('Microsoft.Edge')
                Description        = 'Test description'
            }

            $createBody = InModuleScope IntuneHydrationKit -Parameters @{ Definition = $def } {
                New-WinGetRemediationBody -Definition $Definition -IncludeCreateOnlyProperties $true
            }
            $updateBody = InModuleScope IntuneHydrationKit -Parameters @{ Definition = $def } {
                New-WinGetRemediationBody -Definition $Definition -IncludeCreateOnlyProperties $false
            }

            $createBody['@odata.type'] | Should -Be '#microsoft.graph.deviceHealthScript'
            $createBody['isGlobalScript'] | Should -BeFalse
            $updateBody.ContainsKey('@odata.type') | Should -BeFalse
            $updateBody.ContainsKey('isGlobalScript') | Should -BeFalse
            ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($createBody.detectionScriptContent))) | Should -Match 'Microsoft\.Edge'
            ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($createBody.remediationScriptContent))) | Should -Match 'Microsoft\.Edge'
        }

        It 'Should filter null and whitespace entries in Get-NormalizedArchitectures' {
            $result = @(InModuleScope IntuneHydrationKit {
                    Get-NormalizedArchitectures -Architecture @('x64', '', $null, '   ', 'arm64')
                })

            $result | Should -Be @('x64', 'arm64')
        }
    }
}
