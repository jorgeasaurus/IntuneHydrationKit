#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-GraphError {
        param(
            [System.Net.HttpStatusCode]$StatusCode,
            [string]$Code,
            [string]$Message = 'Graph error'
        )

        $exception = [System.Exception]::new("Response status code does not indicate success: $([int]$StatusCode).")
        $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $StatusCode }) -Force
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'GraphError', 'NotSpecified', $null)
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = $Message } } | ConvertTo-Json -Compress))
        return $record
    }

    function Invoke-ScriptCleanup {
        [CmdletBinding(SupportsShouldProcess)]
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess via CommandRuntime.')]
        param(
            [Parameter(Mandatory)]
            [System.IO.FileInfo[]]$TemplateFiles
        )

        InModuleScope IntuneHydrationKit -Parameters @{ TemplateFiles = $TemplateFiles; Caller = $PSCmdlet } {
            Remove-HydrationComplianceScript -TemplateFiles $TemplateFiles -CommandRuntime $Caller -WhatIfEnabled $false
        }
    }
}

Describe 'Remove-HydrationComplianceScript' {
    BeforeAll {
        $script:templateDir = Join-Path $TestDrive 'ComplianceScriptTemplates'
        New-Item -Path $script:templateDir -ItemType Directory -Force | Out-Null
        $script:templatePath = Join-Path $script:templateDir 'Custom.json'
        @{
            '@odata.type'                          = '#microsoft.graph.windows10CompliancePolicy'
            displayName                            = 'Custom Policy'
            deviceCompliancePolicyScriptDefinition = @{
                displayName = 'Custom Compliance Script'
            }
        } | ConvertTo-Json -Depth 5 | Set-Content -Path $script:templatePath -Encoding utf8
        $script:templateFiles = @(Get-Item -LiteralPath $script:templatePath)
    }

    BeforeEach {
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults {
            param($ProcessItems)
            if ($ProcessItems) {
                & $ProcessItems @(
                    [pscustomobject]@{
                        id          = 'script-1'
                        displayName = 'Custom Compliance Script'
                        description = 'Imported by Intune Hydration Kit'
                    }
                )
            }
        } -ModuleName IntuneHydrationKit
    }

    It 'Should report Skipped Already deleted when DELETE returns <Label>' -ForEach @(
        @{ Label = '404 NotFound'; StatusCode = [System.Net.HttpStatusCode]::NotFound; Code = 'NotFound' }
        @{ Label = '400 ResourceNotFound'; StatusCode = [System.Net.HttpStatusCode]::BadRequest; Code = 'ResourceNotFound' }
    ) {
        $err = New-GraphError -StatusCode $StatusCode -Code $Code -Message 'Resource not found'
        Mock Invoke-MgGraphRequest { throw $err }.GetNewClosure() -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'DELETE' }

        $result = @(Invoke-ScriptCleanup -TemplateFiles $script:templateFiles -Confirm:$false)

        $result | Should -HaveCount 1
        $result[0].Action | Should -Be 'Skipped'
        $result[0].Status | Should -Be 'Already deleted'
        $result[0].HttpStatus | Should -Be ([int]$StatusCode)
        $result[0].ErrorCode | Should -BeExactly $Code
    }

    It 'Should report Skipped in use when DELETE returns non-ResourceNotFound 400 BadRequest' {
        $err = New-GraphError -StatusCode BadRequest -Code 'BadRequest' -Message 'Script is in use by a compliance policy'
        Mock Invoke-MgGraphRequest { throw $err }.GetNewClosure() -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'DELETE' }

        $result = @(Invoke-ScriptCleanup -TemplateFiles $script:templateFiles -Confirm:$false)

        $result | Should -HaveCount 1
        $result[0].Action | Should -Be 'Skipped'
        $result[0].Status | Should -Be 'Not deleted: in use by a compliance policy'
        $result[0].HttpStatus | Should -Be 400
        $result[0].ErrorCode | Should -BeExactly 'BadRequest'
    }

    It 'Should report Failed when DELETE returns 500 InternalServerError' {
        $err = New-GraphError -StatusCode InternalServerError -Code 'InternalServerError' -Message 'Server error'
        Mock Invoke-MgGraphRequest { throw $err }.GetNewClosure() -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'DELETE' }

        $result = @(Invoke-ScriptCleanup -TemplateFiles $script:templateFiles -Confirm:$false)

        $result | Should -HaveCount 1
        $result[0].Action | Should -Be 'Failed'
        $result[0].HttpStatus | Should -Be 500
    }

    It 'Should delete a macOS custom compliance script recovered via LinkedScriptId when absent from the list' {
        $macTemplatePath = Join-Path $script:templateDir 'macOS-Custom-Compliance.json'
        @{
            '@odata.type'                          = '#microsoft.graph.macOSCompliancePolicy'
            displayName                            = 'macOS Custom Compliance'
            deviceCompliancePolicyScriptDefinition = @{
                displayName = 'macOS Custom Compliance Script'
                platform    = 'macOS'
            }
        } | ConvertTo-Json -Depth 5 | Set-Content -Path $macTemplatePath -Encoding utf8
        $macTemplateFiles = @(Get-Item -LiteralPath $macTemplatePath)

        Mock Get-GraphPagedResults {
            param($ProcessItems)
            if ($ProcessItems) { & $ProcessItems @() }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            return [pscustomobject]@{
                id          = 'macos-script-lag-1'
                displayName = 'macOS Custom Compliance Script'
                description = 'Returns FileVault, Firewall, Gatekeeper, and System Integrity Protection state - Imported by Intune Hydration Kit'
            }
        } -ModuleName IntuneHydrationKit -ParameterFilter {
            $Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceComplianceScripts/macos-script-lag-1*'
        }
        Mock Invoke-MgGraphRequest { return $null } -ModuleName IntuneHydrationKit -ParameterFilter {
            $Method -eq 'DELETE' -and $Uri -eq 'beta/deviceManagement/deviceComplianceScripts/macos-script-lag-1'
        }

        function Invoke-MacScriptCleanup {
            [CmdletBinding(SupportsShouldProcess)]
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess via CommandRuntime.')]
            param(
                [Parameter(Mandatory)]
                [System.IO.FileInfo[]]$TemplateFiles,

                [Parameter(Mandatory)]
                [string[]]$LinkedScriptId
            )

            InModuleScope IntuneHydrationKit -Parameters @{ TemplateFiles = $TemplateFiles; LinkedScriptId = $LinkedScriptId; Caller = $PSCmdlet } {
                Remove-HydrationComplianceScript -TemplateFiles $TemplateFiles -LinkedScriptId $LinkedScriptId -CommandRuntime $Caller -WhatIfEnabled $false
            }
        }

        $result = @(Invoke-MacScriptCleanup -TemplateFiles $macTemplateFiles -LinkedScriptId @('macos-script-lag-1') -Confirm:$false)

        $result | Should -HaveCount 1
        $result[0].Action | Should -Be 'Deleted'
        $result[0].Name | Should -Be 'macOS Custom Compliance Script'
        $result[0].Id | Should -Be 'macos-script-lag-1'
    }
}
