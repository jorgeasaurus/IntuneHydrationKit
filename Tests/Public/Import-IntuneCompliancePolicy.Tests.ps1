#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Import-IntuneCompliancePolicy' {
    BeforeAll {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should have TemplatePath parameter' {
            $command = Get-Command Import-IntuneCompliancePolicy
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Platform parameter with ValidateSet' {
            $command = Get-Command Import-IntuneCompliancePolicy
            $param = $command.Parameters['Platform']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'Windows'
            $validateSet.ValidValues | Should -Contain 'macOS'
            $validateSet.ValidValues | Should -Contain 'iOS'
            $validateSet.ValidValues | Should -Contain 'Android'
            $validateSet.ValidValues | Should -Contain 'Linux'
            $validateSet.ValidValues | Should -Contain 'All'
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneCompliancePolicy
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneCompliancePolicy
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Create Mode - Standard Compliance Policy' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-Compliance.json'
                        Name     = 'Windows-Compliance.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.windows10CompliancePolicy",
    "displayName": "Windows 10 Compliance Policy",
    "description": "Standard Windows compliance policy",
    "passwordRequired": true,
    "osMinimumVersion": "10.0.19041"
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should prefetch existing policies from both endpoints' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                return @{ id = 'new-policy-id'; displayName = 'Windows 10 Compliance Policy' }
            } -ModuleName IntuneHydrationKit

            Import-IntuneCompliancePolicy -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*deviceCompliancePolicies*'
            }
        }

        It 'Should skip policy if it already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Existing policy' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Skipped'
        }

        It 'Should create policy when prefetched existing policy returns <Label> on verify' -ForEach @(
            @{ Label = '404 NotFound'; Status = [System.Net.HttpStatusCode]::NotFound; Code = 'NotFound' }
            @{ Label = '400 ResourceNotFound'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'ResourceNotFound' }
        ) {
            $verifyError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Not found' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies/existing-id') {
                    throw $verifyError
                }
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; displayName = '[IHD] Windows 10 Compliance Policy' } }
                        )
                    }
                }
            }.GetNewClosure() -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
        }

        It 'Should fail preparation when verify returns non-ResourceNotFound <Label>' -ForEach @(
            @{ Label = '400 BadRequest'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'BadRequest' }
            @{ Label = '403 Forbidden'; Status = [System.Net.HttpStatusCode]::Forbidden; Code = 'Forbidden' }
        ) {
            $verifyError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Error' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies/existing-id') {
                    throw $verifyError
                }
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' }) }
                }
            }.GetNewClosure() -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike 'Prepare error:*'
        }

        It 'Should create policy when existing object with same name is not tagged by kit' {
            Mock Test-HydrationKitObject { return $false } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Manually created policy' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
        }

        It 'Should create policy if it does not exist' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; displayName = 'Windows 10 Compliance Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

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
                    # Body is a JSON batch envelope; verify the nested policy description
                    $batchObj = $Body | ConvertFrom-Json
                    $batchObj.requests[0].body.description | Should -BeLike '*Imported by Intune Hydration Kit*'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; displayName = '[IHD] Windows 10 Compliance Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneCompliancePolicy -Platform Windows
        }

        It 'Should not route a Windows-scoped template to Linux when JSON platform metadata is wrong' {
            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.windows10CompliancePolicy",
    "displayName": "Windows 10 Compliance Policy",
    "description": "Mis-authored platform metadata",
    "platforms": "linux",
    "technologies": "linuxMdm"
}
'@
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    $batchObj = $Body | ConvertFrom-Json
                    $batchObj.requests[0].url | Should -Be '/deviceManagement/deviceCompliancePolicies'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; displayName = '[IHD] Windows 10 Compliance Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $warnings = @()
            Import-IntuneCompliancePolicy -Platform Windows -WarningVariable warnings

            ($warnings | Out-String) | Should -Match 'does not match file platform'
        }

        It 'Should warn when platform metadata mixes the filename platform with another platform' {
            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.windows10CompliancePolicy",
    "displayName": "Windows 10 Compliance Policy",
    "description": "Mixed platform metadata",
    "platforms": [ "windows10", "linux" ],
    "technologies": [ "mdm", "linuxMdm" ]
}
'@
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    $batchObj = $Body | ConvertFrom-Json
                    $batchObj.requests[0].url | Should -Be '/deviceManagement/deviceCompliancePolicies'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; displayName = '[IHD] Windows 10 Compliance Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $warnings = @()
            Import-IntuneCompliancePolicy -Platform Windows -WarningVariable warnings

            ($warnings | Out-String) | Should -Match 'Windows, Linux'
            ($warnings | Out-String) | Should -Match 'does not match file platform'
        }
    }

    Context 'Create Mode - Linux Compliance Policy' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Linux-Compliance.json'
                        Name     = 'Linux-Compliance.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.linuxCompliancePolicy",
    "displayName": "Linux Compliance Policy",
    "description": "",
    "platforms": "linux",
    "technologies": "linuxMdm",
    "name": "Linux Compliance Policy"
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should use compliancePolicies endpoint for Linux' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    # Verify the batch contains a request to compliancePolicies endpoint
                    $Body | Should -BeLike '*compliancePolicies*'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-policy-id'; name = 'Linux Compliance Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneCompliancePolicy -Platform Linux

            # Linux uses /compliancePolicies (not /deviceCompliancePolicies) - verified in batch body
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*$batch*'
            }
        }
    }

    Context 'Create Mode - Custom Compliance Policy Scripts' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @(
                    [PSCustomObject]@{ FullName = 'TestPath\Custom-A.json'; Name = 'Custom-A.json' }
                    [PSCustomObject]@{ FullName = 'TestPath\Custom-B.json'; Name = 'Custom-B.json' }
                )
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                param($Path)
                if ($Path -like '*Custom-A.json') {
                    @{
                        '@odata.type'                          = '#microsoft.graph.windows10CompliancePolicy'
                        displayName                            = 'Custom Policy A'
                        description                            = 'Custom policy A'
                        deviceCompliancePolicyScript           = @{}
                        deviceCompliancePolicyScriptDefinition = @{
                            displayName                  = 'Shared Compliance Script'
                            description                  = 'Shared script'
                            detectionScriptContentBase64 = 'ZGV0ZWN0aW9u'
                            enforceSignatureCheck        = $false
                            runAs32Bit                   = $false
                            runAsAccount                 = 'system'
                            rules                        = @(
                                @{
                                    property = 'ComplianceState'
                                    operator = 'equals'
                                    value    = 'Compliant'
                                }
                            )
                        }
                    } | ConvertTo-Json -Depth 10
                } else {
                    @{
                        '@odata.type'                          = '#microsoft.graph.windows10CompliancePolicy'
                        displayName                            = 'Custom Policy B'
                        description                            = 'Custom policy B'
                        deviceCompliancePolicyScript           = @{}
                        deviceCompliancePolicyScriptDefinition = @{
                            displayName                  = 'Shared Compliance Script'
                            description                  = 'Shared script'
                            detectionScriptContentBase64 = 'ZGV0ZWN0aW9u'
                            enforceSignatureCheck        = $false
                            runAs32Bit                   = $false
                            runAsAccount                 = 'system'
                            rules                        = @(
                                @{
                                    property = 'ComplianceState'
                                    operator = 'equals'
                                    value    = 'Compliant'
                                }
                            )
                        }
                    } | ConvertTo-Json -Depth 10
                }
            } -ModuleName IntuneHydrationKit

            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
            Mock Get-GraphPagedResults {
                param($Uri, $ProcessItems)
                if ($Uri -like '*deviceComplianceScripts*' -and $ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'existing-script-id'; displayName = 'Shared Compliance Script' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies') {
                    return @{ id = 'created-policy-id' }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should prefetch compliance scripts once and reuse them for custom policies' {
            $result = Import-IntuneCompliancePolicy -Platform Windows

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 2
            Should -Invoke Get-GraphPagedResults -ModuleName IntuneHydrationKit -ParameterFilter {
                $Uri -like '*deviceComplianceScripts*'
            } -Times 1
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceComplianceScripts'
            } -Times 0
        }
    }

    Context 'Create Mode - macOS Custom Compliance Policy' {
        BeforeAll {
            $script:macCustomTemplateDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-macOSCustomCompliance-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $script:macCustomTemplateDir -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $modulePath 'Templates/Compliance/macOS-Custom-Compliance.json') -Destination $script:macCustomTemplateDir
        }

        AfterAll {
            Remove-Item -Path $script:macCustomTemplateDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Should create macOS compliance script with platform macOS and resolve script reference on policy' {
            $script:capturedScriptBody = $null
            $script:capturedPolicyBody = $null

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceComplianceScripts') {
                    $script:capturedScriptBody = $Body | ConvertFrom-Json -Depth 10
                    return @{ id = 'macos-script-id'; displayName = $script:capturedScriptBody.displayName }
                }
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies') {
                    $script:capturedPolicyBody = $Body | ConvertFrom-Json -Depth 100
                    return @{ id = 'macos-policy-id'; displayName = $script:capturedPolicyBody.displayName }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneCompliancePolicy -TemplatePath $script:macCustomTemplateDir -Platform macOS)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Name | Should -Be '[IHD] macOS Custom Compliance'

            $script:capturedScriptBody | Should -Not -BeNullOrEmpty
            $script:capturedScriptBody.displayName | Should -Be 'macOS Custom Compliance Script'
            $script:capturedScriptBody.platform | Should -Be 'macOS'
            $script:capturedScriptBody.runAsAccount | Should -Be 'system'
            $script:capturedScriptBody.enforceSignatureCheck | Should -BeFalse
            $script:capturedScriptBody.runAs32Bit | Should -BeFalse
            $decodedScript = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:capturedScriptBody.detectionScriptContent))
            $decodedScript | Should -Match '^#!/bin/bash'

            $script:capturedPolicyBody | Should -Not -BeNullOrEmpty
            $script:capturedPolicyBody.'@odata.type' | Should -Be '#microsoft.graph.macOSCompliancePolicy'
            $script:capturedPolicyBody.displayName | Should -Be '[IHD] macOS Custom Compliance'
            $script:capturedPolicyBody.description | Should -BeLike '*Imported by Intune Hydration Kit*'
            $script:capturedPolicyBody.PSObject.Properties['deviceCompliancePolicyScriptDefinition'] | Should -BeNullOrEmpty
            $script:capturedPolicyBody.deviceCompliancePolicyScript.deviceComplianceScriptId | Should -Be 'macos-script-id'
            $decodedRules = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($script:capturedPolicyBody.deviceCompliancePolicyScript.rulesContent)) | ConvertFrom-Json -Depth 20
            @($decodedRules.Rules).Count | Should -Be 4
        }

        It 'Should forward optional runIntervalInMinutes on deviceCompliancePolicyScript when specified' {
            $intervalDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-macOSCustomInterval-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $intervalDir -ItemType Directory -Force | Out-Null
            try {
                $templateObj = Get-Content -LiteralPath (Join-Path $script:macCustomTemplateDir 'macOS-Custom-Compliance.json') -Raw | ConvertFrom-Json -Depth 100
                $templateObj.deviceCompliancePolicyScript | Add-Member -NotePropertyName 'runIntervalInMinutes' -NotePropertyValue 60 -Force
                $templateObj | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath (Join-Path $intervalDir 'macOS-Custom-Compliance.json') -Encoding utf8

                $script:capturedIntervalPolicy = $null
                Mock Invoke-MgGraphRequest {
                    param($Method, $Uri, $Body)
                    if ($Method -eq 'GET') {
                        return @{ value = @() }
                    }
                    if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceComplianceScripts') {
                        return @{ id = 'macos-script-interval-id' }
                    }
                    if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies') {
                        $script:capturedIntervalPolicy = $Body | ConvertFrom-Json -Depth 100
                        return @{ id = 'macos-policy-interval-id' }
                    }
                } -ModuleName IntuneHydrationKit

                $result = @(Import-IntuneCompliancePolicy -TemplatePath $intervalDir -Platform macOS)

                $result | Should -HaveCount 1
                $result[0].Action | Should -Be 'Created'
                $script:capturedIntervalPolicy.deviceCompliancePolicyScript.runIntervalInMinutes | Should -Be 60
            } finally {
                Remove-Item -Path $intervalDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Should support WhatIf for bundled macOS compliance templates with zero writes' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                throw "Unexpected write call in WhatIf mode: $Method"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneCompliancePolicy -Platform macOS -WhatIf)

            $result.Name | Should -Contain '[IHD] macOS Custom Compliance'
            @($result | Where-Object { $_.Name -eq '[IHD] macOS Custom Compliance' })[0].Action | Should -Be 'WouldCreate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -ne 'GET'
            } -Times 0
        }

        It 'Should clean up the macOS discovery script after deleting the policy in strict prefix mode' {
            $script:deleteOrder = [System.Collections.Generic.List[string]]::new()

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceCompliancePolicies`?*') {
                    return @{
                        value = @(
                            @{
                                id          = 'macos-policy-1'
                                displayName = '[smokeps] macOS Custom Compliance'
                                description = 'Checks FileVault, Firewall, Gatekeeper, and System Integrity Protection - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/deviceCompliancePolicies/macos-policy-1') {
                    return @{
                        id                           = 'macos-policy-1'
                        displayName                  = '[smokeps] macOS Custom Compliance'
                        deviceCompliancePolicyScript = @{ deviceComplianceScriptId = 'macos-script-1' }
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    $batch = if ($Body -is [string]) { $Body | ConvertFrom-Json -Depth 20 } else { $Body }
                    foreach ($req in $batch.requests) {
                        $script:deleteOrder.Add("$($req.method) $($req.url)")
                    }
                    return @{
                        responses = @(
                            @{ id = '1'; status = 204 }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceComplianceScripts`?*') {
                    return @{
                        value = @(
                            @{
                                id          = 'macos-script-1'
                                displayName = '[smokeps] macOS Custom Compliance Script'
                                description = 'Returns FileVault, Firewall, Gatekeeper, and System Integrity Protection state - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'DELETE' -and $Uri -eq 'beta/deviceManagement/deviceComplianceScripts/macos-script-1') {
                    $script:deleteOrder.Add("DELETE /$Uri")
                    return $null
                }
            } -ModuleName IntuneHydrationKit

            $priorPrefix = InModuleScope IntuneHydrationKit { $script:ImportPrefix }
            $priorStrict = InModuleScope IntuneHydrationKit { $script:StrictImportPrefix }
            try {
                InModuleScope IntuneHydrationKit {
                    $script:ImportPrefix = '[smokeps] '
                    $script:StrictImportPrefix = $true
                }

                $result = @(Import-IntuneCompliancePolicy -TemplatePath $script:macCustomTemplateDir -Platform macOS -RemoveExisting -Confirm:$false)

                $policyResult = @($result | Where-Object { $_.Type -eq 'CompliancePolicy' })
                $scriptResult = @($result | Where-Object { $_.Type -eq 'ComplianceScript' })

                $policyResult | Should -HaveCount 1
                $policyResult[0].Action | Should -Be 'Deleted'
                $policyResult[0].Name | Should -Be '[smokeps] macOS Custom Compliance'

                $scriptResult | Should -HaveCount 1
                $scriptResult[0].Action | Should -Be 'Deleted'
                $scriptResult[0].Name | Should -Be '[smokeps] macOS Custom Compliance Script'

                $script:deleteOrder | Should -HaveCount 2
                $script:deleteOrder[0] | Should -Be 'DELETE /deviceManagement/deviceCompliancePolicies/macos-policy-1'
                $script:deleteOrder[1] | Should -Be 'DELETE /beta/deviceManagement/deviceComplianceScripts/macos-script-1'
            } finally {
                InModuleScope IntuneHydrationKit -Parameters @{ Prefix = $priorPrefix; Strict = $priorStrict } {
                    $script:ImportPrefix = $Prefix
                    $script:StrictImportPrefix = $Strict
                }
            }
        }
    }

    Context 'WhatIf Support' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Compliance.json'; Name = 'Windows-Compliance.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy", "displayName": "Test Policy", "description": ""}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should not call POST when WhatIf is specified' {
            Import-IntuneCompliancePolicy -Platform Windows -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST'
            } -Times 0
        }

        It 'Should return WouldCreate action when WhatIf is specified' {
            $result = Import-IntuneCompliancePolicy -Platform Windows -WhatIf

            $result[0].Action | Should -Be 'WouldCreate'
        }

        It 'Should not create custom compliance script when WhatIf is specified' {
            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.windows10CompliancePolicy",
    "displayName": "Custom Compliance Policy",
    "description": "",
    "deviceCompliancePolicyScript": {},
    "deviceCompliancePolicyScriptDefinition": {
        "displayName": "Custom Compliance Script",
        "detectionScriptContentBase64": "V3JpdGUtT3V0cHV0ICdPSyc=",
        "rules": [
            {
                "SettingName": "Result",
                "Operator": "IsEquals",
                "DataType": "String",
                "Operand": "OK"
            }
        ]
    }
}
'@
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows -WhatIf

            $result[0].Action | Should -Be 'WouldCreate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST'
            } -Times 0
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $script:deleteComplianceTemplateDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-ComplianceDelete-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $script:deleteComplianceTemplateDir -ItemType Directory -Force | Out-Null
            $script:deleteComplianceTemplateFile = Join-Path $script:deleteComplianceTemplateDir 'Windows-Compliance.json'
            '{"@odata.type":"#microsoft.graph.windows10CompliancePolicy","displayName":"Test Policy"}' | Set-Content -Path $script:deleteComplianceTemplateFile -Encoding utf8

            Mock Test-Path { return $true } -ModuleName IntuneHydrationKit
            Mock Get-FilteredTemplates {
                @(Get-Item -Path $script:deleteComplianceTemplateFile)
            } -ModuleName IntuneHydrationKit
            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy", "displayName": "Test Policy"}'
            } -ModuleName IntuneHydrationKit
        }

        AfterAll {
            Remove-Item -Path $script:deleteComplianceTemplateDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Should list existing policies when RemoveExisting is specified' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = 'Policy 1'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneCompliancePolicy -RemoveExisting -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*Policies*'
            }
        }

        It 'Should only delete policies with hydration marker' {
            Mock Test-HydrationKitObject {
                param($Description)
                return $Description -like '*Imported by Intune Hydration Kit*'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = 'Test Policy'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'policy-2'; displayName = 'Manual Policy'; description = 'Created manually' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -RemoveExisting -WhatIf

            $deletedPolicies = $result | Where-Object { $_.Action -eq 'WouldDelete' }
            $deletedPolicies.Count | Should -Be 1
            $deletedPolicies[0].Name | Should -Be 'Test Policy'
        }

        It 'Should delete policies when RemoveExisting is specified' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = 'Test Policy'; description = 'Imported by Intune Hydration Kit' }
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

            $result = Import-IntuneCompliancePolicy -RemoveExisting -Confirm:$false

            $deletedItems = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deletedItems.Count | Should -Be 1
            $deletedItems[0].Name | Should -Be 'Test Policy'
        }

        It 'Should only delete policies from platform-filtered templates and endpoints' {
            Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*deviceCompliancePolicies*') {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'policy-2'; displayName = '[IHD] Linux Policy'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*deviceManagement/compliancePolicies*') {
                    throw 'Linux compliance endpoint should not be queried for Windows scope'
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows -RemoveExisting -WhatIf

            $wouldDelete = @($result | Where-Object { $_.Action -eq 'WouldDelete' })
            $wouldDelete.Count | Should -Be 1
            $wouldDelete[0].Name | Should -Be '[IHD] Test Policy'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Uri -like '*deviceManagement/compliancePolicies*'
            }
        }
    }

    Context 'Error Handling' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Compliance.json'; Name = 'Windows-Compliance.json' })
            } -ModuleName IntuneHydrationKit
        }

        It 'Should handle API errors gracefully' {
            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy", "displayName": "Test Policy"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST') { throw "API Error" }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result[0].Action | Should -Be 'Failed'
        }

        It 'Should return empty array when no templates found' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -BeNullOrEmpty
        }

        It 'Should handle missing displayName in template' {
            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike '*Missing displayName*'
        }
    }

    Context 'Platform Filtering' {
        It 'Should pass platform parameter to Get-FilteredTemplates' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            Import-IntuneCompliancePolicy -Platform Windows

            Should -Invoke Get-FilteredTemplates -ModuleName IntuneHydrationKit -ParameterFilter {
                $Platform -contains 'Windows'
            }
        }
    }

    Context 'Result Structure' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Compliance.json'; Name = 'Windows-Compliance.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy", "displayName": "Test Policy", "description": ""}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST' -and $Uri -like '*$batch*') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'policy-123'; displayName = 'Test Policy' } }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return results with correct structure' {
            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Test Policy'
            $result[0].Type | Should -Be 'CompliancePolicy'
            $result[0].Action | Should -Be 'Created'
        }
    }

    Context 'Pagination and throttle retry' {
        BeforeEach {
            Mock Start-Sleep -ModuleName IntuneHydrationKit
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Compliance.json'; Name = 'Windows-Compliance.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.windows10CompliancePolicy", "displayName": "Windows 10 Compliance Policy", "description": "Standard Windows compliance policy"}'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should skip a tagged policy that appears on a later page' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and [string]$Uri -eq 'beta/deviceManagement/deviceCompliancePolicies/page-2-id') {
                    return @{ id = 'page-2-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' }
                }
                if ($Method -eq 'GET' -and [string]$Uri -match 'deviceCompliancePolicies\?' -and [string]$Uri -notmatch 'page=2') {
                    return @{
                        value             = @()
                        '@odata.nextLink' = 'https://graph.microsoft.com/beta/deviceManagement/deviceCompliancePolicies?page=2'
                    }
                }
                if ($Method -eq 'GET' -and [string]$Uri -match 'deviceCompliancePolicies') {
                    return @{
                        value             = @(@{ id = 'page-2-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
                if ($Method -eq 'GET') {
                    return @{ value = @(); '@odata.nextLink' = $null }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 2 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and [string]$Uri -match 'deviceCompliancePolicies\?'
            }
        }

        It 'Should retry the existing-policy list after HTTP 429' {
            $script:listAttempts = 0
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and [string]$Uri -match 'deviceCompliancePolicies\?') {
                    $script:listAttempts++
                    if ($script:listAttempts -eq 1) {
                        $exception = [System.Exception]::new('Too many requests')
                        $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                        throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                    }
                    return @{
                        value             = @(@{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' })
                        '@odata.nextLink' = $null
                    }
                }
                if ($Method -eq 'GET' -and [string]$Uri -eq 'beta/deviceManagement/deviceCompliancePolicies/existing-id') {
                    return @{ id = 'existing-id'; displayName = '[IHD] Windows 10 Compliance Policy'; description = 'Imported by Intune Hydration Kit' }
                }
                if ($Method -eq 'GET') {
                    return @{ value = @(); '@odata.nextLink' = $null }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneCompliancePolicy -Platform Windows

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $script:listAttempts | Should -Be 2
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 1 -Exactly
        }
    }
}
