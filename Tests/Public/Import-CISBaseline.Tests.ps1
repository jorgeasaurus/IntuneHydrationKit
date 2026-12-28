#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-CISBaseline' {
    BeforeAll {
        # Catch-all mock prevents real Graph API calls
        Mock Invoke-MgGraphRequest { return @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
        Mock New-HydrationDescription { return "Imported by Intune Hydration Kit" } -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should have BaselinePath parameter' {
            $command = Get-Command Import-CISBaseline
            $param = $command.Parameters['BaselinePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Platform parameter with ValidateSet including Linux' {
            $command = Get-Command Import-CISBaseline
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
            $command = Get-Command Import-CISBaseline
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-CISBaseline
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Missing TenantId' {
        It 'Should throw terminating error when TenantId is not provided and not connected' {
            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = $null; Connected = $false }
                $script:TemplatesPath = 'TestDrive:\Templates'
            }

            { Import-CISBaseline -ErrorAction Stop } | Should -Throw '*TenantId is required*'
        }
    }

    Context 'Missing BaselinePath' {
        It 'Should throw terminating error when CIS baseline templates not found' {
            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:TemplatesPath = 'TestDrive:\NonExistent'
                $script:ModuleRoot = 'TestDrive:\NonExistent'
            }

            Mock Test-Path {
                return $false
            } -ModuleName IntuneHydrationKit

            { Import-CISBaseline -TenantId '00000000-0000-0000-0000-000000000001' -ErrorAction Stop } | Should -Throw '*not found*'
        }

        It 'Should throw instead of falling back to bundled templates when an explicit BaselinePath does not exist' {
            Mock Invoke-MgGraphRequest {} -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation {} -ModuleName IntuneHydrationKit

            $missingPath = Join-Path 'TestDrive:' 'DoesNotExist-CIS'

            { Import-CISBaseline -BaselinePath $missingPath -TenantId '00000000-0000-0000-0000-000000000001' -ErrorAction Stop } |
                Should -Throw -ErrorId 'BaselinePathNotFound,Import-CISBaseline'

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should import and delete end-to-end when an explicit BaselinePath contains literal brackets' {
            $bracketDir = Join-Path $TestDrive '[IHD] CustomCIS'
            $catDir = Join-Path $bracketDir '8.0 - Windows 11 Benchmarks'
            $null = [System.IO.Directory]::CreateDirectory($catDir)
            $policyJson = @{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                name          = 'Bracketed CIS Policy'
                description   = ''
                platforms     = 'windows10'
                technologies  = 'mdm'
                settings      = @()
            } | ConvertTo-Json
            [System.IO.File]::WriteAllText((Join-Path $catDir 'BracketedCIS.json'), $policyJson)

            Mock Get-GraphPagedResults {
                param($Uri, $ProcessItems)
                $items = @(
                    @{ id = 'cis-bracket'; name = '[IHD] Bracketed CIS Policy'; description = 'Imported by Intune Hydration Kit' }
                )
                if ($ProcessItems) {
                    if ($Uri -like '*configurationPolicies*') { & $ProcessItems @() }
                    return
                }
                if ($Uri -like '*configurationPolicies*') { return $items }
                return @()
            } -ModuleName IntuneHydrationKit

            $createResult = @(Import-CISBaseline -BaselinePath $bracketDir -TenantId '00000000-0000-0000-0000-000000000001' -WhatIf)
            @($createResult | Where-Object { $_.Action -eq 'WouldCreate' }).Name | Should -Contain '[IHD] Bracketed CIS Policy'

            $deleteResult = @(Import-CISBaseline -BaselinePath $bracketDir -RemoveExisting -TenantId '00000000-0000-0000-0000-000000000001' -WhatIf)
            @($deleteResult | Where-Object { $_.Action -eq 'WouldDelete' }).Name | Should -Contain '[IHD] Bracketed CIS Policy'
        }
    }

    Context 'Flat Folder Traversal' {
        BeforeAll {
            # Build flat CIS baseline folder structure: category/policy.json
            $baseDir = Join-Path 'TestDrive:' 'CISBaselines'
            New-Item -Path $baseDir -ItemType Directory -Force | Out-Null

            $androidDir = Join-Path $baseDir '1.0 - Android Benchmarks'
            New-Item -Path $androidDir -ItemType Directory -Force | Out-Null
            $androidPolicy = @{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                name          = 'Android Test Policy'
                description   = ''
                platforms     = 'androidEnterprise'
                technologies  = 'android'
                settings      = @()
            } | ConvertTo-Json
            Set-Content -Path (Join-Path $androidDir 'AndroidPolicy.json') -Value $androidPolicy

            $windowsDir = Join-Path $baseDir '8.0 - Windows 11 Benchmarks'
            New-Item -Path $windowsDir -ItemType Directory -Force | Out-Null
            $windowsPolicy = @{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                name          = 'Windows Test Policy'
                description   = ''
                platforms     = 'windows10'
                technologies  = 'mdm'
                settings      = @()
            } | ConvertTo-Json
            Set-Content -Path (Join-Path $windowsDir 'WindowsPolicy.json') -Value $windowsPolicy

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should discover policies from flat category folders' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISBaselines') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Count -eq 2
            }
        }

        It 'Should route all policies to configurationPolicies endpoint' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISBaselines') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items | ForEach-Object { $_.Url -like '*/configurationPolicies*' } | Where-Object { $_ -eq $true } | Measure-Object | Select-Object -ExpandProperty Count
            }
        }

        It 'Should log cache and preparation progress during import' {
            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISBaselines') -TenantId '00000000-0000-0000-0000-000000000001' | Out-Null

            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -ParameterFilter {
                $Message -like 'Discovered * CIS baseline templates across * folders'
            }
            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -ParameterFilter {
                $Message -like 'Caching existing CIS policies (*): *'
            }
            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -ParameterFilter {
                $Message -eq 'Caching complete. Preparing CIS baseline payloads...'
            }
            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -ParameterFilter {
                $Message -like 'Prepared * CIS baseline payloads. Starting batch import...'
            }
        }
    }

    Context 'Platform Filtering' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISPlatformFilter'
            New-Item -Path $baseDir -ItemType Directory -Force | Out-Null

            $androidDir = Join-Path $baseDir '1.0 - Android Benchmarks'
            New-Item -Path $androidDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $androidDir 'Android.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Android CIS Policy'
                    description   = ''
                    platforms     = 'androidEnterprise'
                    technologies  = 'android'
                    settings      = @()
                } | ConvertTo-Json)

            $windowsDir = Join-Path $baseDir '8.0 - Windows Benchmarks'
            New-Item -Path $windowsDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $windowsDir 'Windows.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Windows CIS Policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should only import Windows policies when -Platform Windows' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISPlatformFilter') -Platform Windows -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Count -eq 1 -and $Items[0].Name -like '*Windows*'
            }
        }

        It 'Should import policies when any platform in a platform array matches the filter' {
            Set-Content -Path (Join-Path $windowsDir 'WindowsArray.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Windows Array CIS Policy'
                    description   = ''
                    platforms     = @('androidEnterprise', 'windows10')
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json)

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISPlatformFilter') -Platform Windows -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Count -eq 2 -and ($Items.Name -contains '[IHD] Windows Array CIS Policy')
            }
        }

        It 'Should skip no-platform templates resolved outside the selected platform during create' {
            $macDir = Join-Path $baseDir '2.0 - Apple Benchmarks/Apple MacOS Compliance'
            New-Item -Path $macDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $macDir 'MacCompliance.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.macOSCompliancePolicy'
                    displayName   = 'macOS Compliance Without Platforms'
                    description   = ''
                } | ConvertTo-Json)

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISPlatformFilter') -Platform Windows -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Name -notcontains '[IHD] macOS Compliance Without Platforms'
            }
        }
    }

    Context 'WhatIf Support' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISWhatIf'
            $catDir = Join-Path $baseDir '1.0 - Test Category'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'TestPolicy.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'WhatIf CIS Policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        }

        It 'Should log planned creations and return WouldCreate results without batch writes' {
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISWhatIf') -TenantId '00000000-0000-0000-0000-000000000001' -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Message -eq '  WouldCreate: [IHD] WhatIf CIS Policy' -and $Level -eq 'Info'
            }
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should skip existing CIS policies in WhatIf mode after checking the cache' {
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ name = '[IHD] WhatIf CIS Policy'; id = 'existing-id' })
                }
                return @()
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISWhatIf') -TenantId '00000000-0000-0000-0000-000000000001' -WhatIf

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already exists'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }
    }

    Context 'Unsupported @odata.type' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISUnsupported'
            $catDir = Join-Path $baseDir '1.0 - Test Category'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'Unsupported.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.unsupportedType'
                    displayName   = 'Unsupported Policy'
                    description   = ''
                } | ConvertTo-Json)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit
        }

        It 'Should skip policy with unsupported @odata.type' {
            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISUnsupported') -TenantId '00000000-0000-0000-0000-000000000001'

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' })
            $skipped.Count | Should -BeGreaterOrEqual 1
            $skipped[0].Status | Should -BeLike '*Unsupported*'
        }
    }

    Context 'UTF-8 BOM template handling' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISUtf8Bom'
            $catDir = Join-Path $baseDir '1.0 - Test Category'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null

            $jsonWithBom = [char]0xFEFF + (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'BOM Test Policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json -Compress)
            Set-Content -Path (Join-Path $catDir 'BomPolicy.json') -Value $jsonWithBom -Encoding utf8BOM

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should import templates that begin with a UTF-8 BOM' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISUtf8Bom') -TenantId '00000000-0000-0000-0000-000000000001'

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] BOM Test Policy'
        }
    }

    Context 'Additional supported odata types' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISAdditionalTypes'
            $catDir = Join-Path $baseDir '1.0 - Mixed Category'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null

            Set-Content -Path (Join-Path $catDir 'GroupPolicy.json') -Value (@{
                    '@odata.type'    = '#microsoft.graph.groupPolicyConfiguration'
                    displayName      = 'Administrative Template Policy'
                    description      = ''
                    definitionValues = @()
                } | ConvertTo-Json -Depth 10)

            Set-Content -Path (Join-Path $catDir 'Intent.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementIntent'
                    displayName   = 'Endpoint Security Policy'
                    description   = ''
                    templateId    = 'template-1'
                    settings      = @()
                } | ConvertTo-Json -Depth 10)

            Set-Content -Path (Join-Path $catDir 'LinuxCompliance.json') -Value (@{
                    '@odata.type'           = '#microsoft.graph.deviceManagementCompliancePolicy'
                    name                    = 'Linux Compliance Policy'
                    description             = ''
                    platforms               = 'linux'
                    technologies            = 'linuxMdm'
                    settings                = @()
                    scheduledActionsForRule = @()
                } | ConvertTo-Json -Depth 10)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should route supported non-configuration CIS templates to their Graph endpoints' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISAdditionalTypes') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Count -eq 3 -and
                ($Items.Url -contains '/deviceManagement/groupPolicyConfigurations') -and
                ($Items.Url -contains '/deviceManagement/intents') -and
                ($Items.Url -contains '/deviceManagement/compliancePolicies')
            }
        }
    }

    Context 'Existing Policy Skip' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISSkip'
            $catDir = Join-Path $baseDir '1.0 - Test Category'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'Existing.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Existing Policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should skip policies that already exist in tenant' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ name = '[IHD] Existing Policy'; id = 'existing-id' })
                }
                return @()
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSkip') -TenantId '00000000-0000-0000-0000-000000000001'

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -eq 'Already exists' })
            $skipped.Count | Should -BeGreaterOrEqual 1
        }

        It 'Should create policy when cached existing item returns <Label> on verify' -ForEach @(
            @{ Label = '404 NotFound'; Status = [System.Net.HttpStatusCode]::NotFound; Code = 'NotFound' }
            @{ Label = '400 ResourceNotFound'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'ResourceNotFound' }
        ) {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ name = '[IHD] Existing Policy'; id = 'existing-id' })
                }
                return @()
            } -ModuleName IntuneHydrationKit

            $verifyError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Not found' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                throw $verifyError
            }.GetNewClosure() -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/configurationPolicies/existing-id'
            }

            Mock Invoke-GraphBatchOperation {
                return @([PSCustomObject]@{ Name = '[IHD] Existing Policy'; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSkip') -TenantId '00000000-0000-0000-0000-000000000001'

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should fail policy preparation when verify returns non-ResourceNotFound <Label>' -ForEach @(
            @{ Label = '400 BadRequest'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'BadRequest' }
            @{ Label = '500 InternalServerError'; Status = [System.Net.HttpStatusCode]::InternalServerError; Code = 'InternalServerError' }
        ) {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ name = '[IHD] Existing Policy'; id = 'existing-id' })
                }
                return @()
            } -ModuleName IntuneHydrationKit

            $verifyError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Error' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                throw $verifyError
            }.GetNewClosure() -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/configurationPolicies/existing-id'
            }

            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSkip') -TenantId '00000000-0000-0000-0000-000000000001'

            $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
            $failed.Count | Should -Be 1
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should use the endpoint-specific name property when cache fallback checks compliance policies' {
            $baseDir = Join-Path 'TestDrive:' 'CISComplianceSkip'
            $catDir = Join-Path $baseDir '1.0 - Test Category'
            $script:queriedUris = @()
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'LinuxCompliance.json') -Value (@{
                    '@odata.type'           = '#microsoft.graph.deviceManagementCompliancePolicy'
                    name                    = 'Linux Compliance Policy'
                    description             = ''
                    platforms               = 'linux'
                    technologies            = 'linuxMdm'
                    settings                = @()
                    scheduledActionsForRule = @()
                } | ConvertTo-Json -Depth 10)

            Mock Get-GraphPagedResults {
                param($Uri)
                if ($Uri -eq 'beta/deviceManagement/compliancePolicies') {
                    throw 'cache unavailable'
                }

                return @()
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Uri)
                $script:queriedUris += $Uri

                if ($Uri -like 'beta/deviceManagement/compliancePolicies?*') {
                    return @{
                        value = @()
                    }
                }

                return @{
                    id = 'existing-compliance-id'
                }
            } -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET'
            }

            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath $baseDir -TenantId '00000000-0000-0000-0000-000000000001' | Out-Null

            $expectedFilter = [System.Uri]::EscapeDataString("name eq '[IHD] Linux Compliance Policy'")
            $script:queriedUris | Should -Contain "beta/deviceManagement/compliancePolicies?`$filter=$expectedFilter&`$top=1"
        }

        It 'Should URL-encode percent signs in CIS fallback OData filters' {
            $baseDir = Join-Path 'TestDrive:' 'CISFallbackPercentFilter'
            $catDir = Join-Path $baseDir '8.0 - Windows 11 Benchmarks'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null

            Set-Content -Path (Join-Path $catDir 'PercentPolicy.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = "Log to '%SystemRoot%\System32\logfiles'"
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @()
                } | ConvertTo-Json -Depth 10)

            $script:queriedPercentUris = @()

            Mock Get-GraphPagedResults { throw 'List unavailable' } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Uri)
                $script:queriedPercentUris += $Uri
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' }
            Mock Invoke-GraphBatchOperation { return @() } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath $baseDir -TenantId '00000000-0000-0000-0000-000000000001' | Out-Null

            $script:queriedPercentUris | Should -Not -BeNullOrEmpty
            $script:queriedPercentUris[0] | Should -BeLike '*%25SystemRoot%25*'
            [System.Uri]::UnescapeDataString($script:queriedPercentUris[0]) | Should -BeLike "*%SystemRoot%*"
        }
    }

    Context 'Missing @odata.type inference' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISMissingODataType'
            $catDir = Join-Path $baseDir '3.0 - Browser Benchmarks'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'MissingODataType.json') -Value (@{
                    '@odata.context' = 'https://graph.microsoft.com/beta/$metadata#deviceManagement/configurationPolicies/$entity'
                    name             = 'Missing OData Type Policy'
                    description      = ''
                    platforms        = 'windows10'
                    technologies     = 'mdm'
                    settings         = @()
                } | ConvertTo-Json)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should import configuration policy templates that omit @odata.type' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISMissingODataType') -TenantId '00000000-0000-0000-0000-000000000001'

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $Items.Count -eq 1 -and $Items[0].Url -eq '/deviceManagement/configurationPolicies'
            }
        }
    }

    Context 'Scope tag normalization' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISScopeTags'
            $catDir = Join-Path $baseDir '4.0 - CIS Benchmarks'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'ScopeTagCatalogPolicy.json') -Value (@{
                    '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name            = 'Scope tag catalog policy'
                    description     = ''
                    platforms       = 'windows10'
                    technologies    = 'mdm'
                    roleScopeTagIds = @('2')
                    settings        = @()
                } | ConvertTo-Json -Depth 10)
            Set-Content -Path (Join-Path $catDir 'ScopeTagCompliancePolicy.json') -Value (@{
                    '@odata.type'   = '#microsoft.graph.windows10CompliancePolicy'
                    displayName     = 'Scope tag compliance policy'
                    description     = ''
                    roleScopeTagIds = @('2', '7')
                } | ConvertTo-Json -Depth 10)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        }

        It 'Should replace template scope tag IDs with the Default scope tag for every policy type' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISScopeTags') -TenantId '00000000-0000-0000-0000-000000000001' | Out-Null

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $scopeTags = @($Items | ForEach-Object {
                        , @(($_.BodyJson | ConvertFrom-Json -Depth 100).roleScopeTagIds)
                    })
                $Items.Count -eq 2 -and
                @($Items.Url | Sort-Object -Unique).Count -eq 2 -and
                @($scopeTags | Where-Object { $_.Count -ne 1 -or [string]$_[0] -ne '0' }).Count -eq 0
            }
        }
    }

    Context 'Secret setting normalization' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISSecretSettings'
            $catDir = Join-Path $baseDir '8.0 - Windows 11 Benchmarks'
            New-Item -Path $catDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $catDir 'SecretPolicy.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Secret-backed policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @(
                        @{
                            '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                            id              = '0'
                            settingInstance = @{
                                '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
                                settingDefinitionId = 'choice_parent'
                                choiceSettingValue  = @{
                                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'
                                    value         = 'choice_parent_enabled'
                                    children      = @(
                                        @{
                                            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                                            settingDefinitionId = 'contoso_networkcredentials_password'
                                            simpleSettingValue  = @{
                                                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                                                value         = 'top-secret'
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    )
                } | ConvertTo-Json -Depth 20)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
            Mock Remove-ReadOnlyGraphProperties -ModuleName IntuneHydrationKit
        }

        It 'Should convert password-like string settings to secret setting values' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSecretSettings') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $body = $Items[0].BodyJson | ConvertFrom-Json -Depth 50
                $secretValue = $body.settings[0].settingInstance.choiceSettingValue.children[0].simpleSettingValue
                $secretValue.'@odata.type' -eq '#microsoft.graph.deviceManagementConfigurationSecretSettingValue' -and
                $secretValue.valueState -eq 'notEncrypted'
            }
        }

        It 'Should convert terminal segment names like networkpassword to secret values' {
            Set-Content -Path (Join-Path 'TestDrive:\CISSecretSettings\8.0 - Windows 11 Benchmarks' 'TerminalSegmentSecretPolicy.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Terminal segment secret policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @(
                        @{
                            '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                            id              = '2'
                            settingInstance = @{
                                '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
                                settingDefinitionId = 'choice_parent'
                                choiceSettingValue  = @{
                                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'
                                    value         = 'choice_parent_enabled'
                                    children      = @(
                                        @{
                                            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                                            settingDefinitionId = 'contoso_networkpassword'
                                            simpleSettingValue  = @{
                                                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                                                value         = 'top-secret'
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    )
                } | ConvertTo-Json -Depth 20)

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            $null = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSecretSettings') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $body = $Items | Where-Object { $_.Name -eq '[IHD] Terminal segment secret policy' } | Select-Object -First 1 | ForEach-Object { $_.BodyJson | ConvertFrom-Json -Depth 50 }
                $secretValue = $body.settings[0].settingInstance.choiceSettingValue.children[0].simpleSettingValue
                $secretValue.'@odata.type' -eq '#microsoft.graph.deviceManagementConfigurationSecretSettingValue' -and
                $secretValue.valueState -eq 'notEncrypted'
            }
        }

        It 'Should not convert settings that only contain password as part of a longer token' {
            Set-Content -Path (Join-Path 'TestDrive:\CISSecretSettings\8.0 - Windows 11 Benchmarks' 'NonSecretPolicy.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                    name          = 'Non-secret password-adjacent policy'
                    description   = ''
                    platforms     = 'windows10'
                    technologies  = 'mdm'
                    settings      = @(
                        @{
                            '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                            id              = '1'
                            settingInstance = @{
                                '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationChoiceSettingInstance'
                                settingDefinitionId = 'choice_parent'
                                choiceSettingValue  = @{
                                    '@odata.type' = '#microsoft.graph.deviceManagementConfigurationChoiceSettingValue'
                                    value         = 'choice_parent_enabled'
                                    children      = @(
                                        @{
                                            '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                                            settingDefinitionId = 'contoso_networkpasswordencryptionstore'
                                            simpleSettingValue  = @{
                                                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                                                value         = 'plaintext'
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    )
                } | ConvertTo-Json -Depth 20)

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            $null = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISSecretSettings') -TenantId '00000000-0000-0000-0000-000000000001'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -ParameterFilter {
                $body = $Items | Where-Object { $_.Name -eq '[IHD] Non-secret password-adjacent policy' } | Select-Object -First 1 | ForEach-Object { $_.BodyJson | ConvertFrom-Json -Depth 50 }
                $plainValue = $body.settings[0].settingInstance.choiceSettingValue.children[0].simpleSettingValue
                $plainValue.'@odata.type' -eq '#microsoft.graph.deviceManagementConfigurationStringSettingValue' -and
                -not $plainValue.PSObject.Properties['valueState']
            }
        }
    }

    Context 'Group policy and nested metadata cleanup' {
        BeforeAll {
            $baseDir = Join-Path 'TestDrive:' 'CISPayloadCleanup'
            $groupPolicyDir = Join-Path $baseDir '4.0 - CIS Benchmarks'
            $intentDir = Join-Path $baseDir '6.0 - Endpoint Security'
            New-Item -Path $groupPolicyDir -ItemType Directory -Force | Out-Null
            New-Item -Path $intentDir -ItemType Directory -Force | Out-Null

            Set-Content -Path (Join-Path $groupPolicyDir 'VSCode.json') -Value (@{
                    '@odata.type'    = '#microsoft.graph.groupPolicyConfiguration'
                    displayName      = 'VS Code Policy'
                    description      = ''
                    definitionValues = @{
                        enabled                 = $true
                        'definition@odata.bind' = 'https://graph.microsoft.com/beta/deviceManagement/groupPolicyDefinitions(''def-1'')'
                        presentationValues      = @{
                            '@odata.type'             = '#microsoft.graph.groupPolicyPresentationValueText'
                            value                     = 'default'
                            'presentation@odata.bind' = 'https://graph.microsoft.com/beta/deviceManagement/groupPolicyDefinitions(''def-1'')/presentations(''pres-1'')'
                        }
                    }
                } | ConvertTo-Json -Depth 20)

            Set-Content -Path (Join-Path $intentDir 'Bitlocker.json') -Value (@{
                    '@odata.type' = '#microsoft.graph.deviceManagementIntent'
                    displayName   = 'Bitlocker Policy'
                    description   = ''
                    templateId    = 'template-1'
                    settings      = @(
                        @{
                            '@odata.type'                 = '#microsoft.graph.deviceManagementComplexSettingInstance'
                            id                            = 'setting-1'
                            definitionId                  = 'bitlockerPolicy'
                            valueJson                     = '{"encryptionMethod":"xtsAes256"}'
                            'value@odata.associationLink' = 'https://graph.microsoft.com/beta/$ref'
                        }
                    )
                } | ConvertTo-Json -Depth 20)

            InModuleScope IntuneHydrationKit {
                $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
                $script:ImportPrefix = '[IHD] '
            }

            Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
            Mock Get-MgContext { $null } -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return ($InputObject | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100) } -ModuleName IntuneHydrationKit
        }

        It 'Should normalize singleton definitionValues to an array for group policy payloads' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                $body = $Items | Where-Object { $_.Name -eq '[IHD] VS Code Policy' } | Select-Object -First 1 | ForEach-Object { $_.BodyJson | ConvertFrom-Json -Depth 50 }
                @([PSCustomObject]@{
                        Name   = $body.displayName
                        Type   = 'CISBaselinePolicy'
                        Action = if ($body.definitionValues -is [array] -and $body.definitionValues.Count -eq 1 -and $body.definitionValues[0].presentationValues -is [array]) { 'Created' } else { 'Failed' }
                        Status = 'Success'
                    })
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISPayloadCleanup') -TenantId '00000000-0000-0000-0000-000000000001'

            ($result | Where-Object { $_.Name -eq '[IHD] VS Code Policy' }).Action | Should -Be 'Created'
        }

        It 'Should remove nested invalid odata association links from intent settings' {
            Mock Invoke-GraphBatchOperation {
                param($Items)
                $body = $Items | Where-Object { $_.Name -eq '[IHD] Bitlocker Policy' } | Select-Object -First 1 | ForEach-Object { $_.BodyJson | ConvertFrom-Json -Depth 50 }
                $setting = $body.settings[0]
                @([PSCustomObject]@{
                        Name   = $body.displayName
                        Type   = 'CISBaselinePolicy'
                        Action = if (-not $setting.PSObject.Properties['value@odata.associationLink'] -and -not $setting.PSObject.Properties['id']) { 'Created' } else { 'Failed' }
                        Status = 'Success'
                    })
            } -ModuleName IntuneHydrationKit

            $result = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISPayloadCleanup') -TenantId '00000000-0000-0000-0000-000000000001'

            ($result | Where-Object { $_.Name -eq '[IHD] Bitlocker Policy' }).Action | Should -Be 'Created'
        }
    }
}

Describe 'Import-CISBaseline Graph host in @odata.bind references' {
    BeforeAll {
        $repoCisPath = Join-Path $PSScriptRoot '..\..\Templates\CISBaselines'
        $script:OneDriveTemplate = Get-Item -LiteralPath (Join-Path $repoCisPath '8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Windows OneDrive automatically.json')
        $script:OutlookTemplate = Get-Item -LiteralPath (Join-Path $repoCisPath '8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Configure Outlook profile .json')
        $script:OneDriveHash = (Get-FileHash -LiteralPath $script:OneDriveTemplate.FullName).Hash

        function Get-TestODataBindValue {
            param([object]$Node)

            if ($Node -is [System.Collections.IDictionary]) {
                foreach ($key in $Node.Keys) {
                    if ($key -like '*@odata.bind') {
                        foreach ($value in @($Node[$key])) { $value }
                    } else {
                        Get-TestODataBindValue -Node $Node[$key]
                    }
                }
            } elseif ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
                foreach ($item in $Node) { Get-TestODataBindValue -Node $item }
            }
        }

        function New-TestBaselineFolder {
            param(
                [Parameter(Mandatory)]
                [string]$Name,

                [Parameter(Mandatory)]
                [System.IO.FileInfo[]]$Template
            )

            $categoryDir = Join-Path 'TestDrive:' "$Name/8.0 - Windows 11 Benchmarks"
            New-Item -Path $categoryDir -ItemType Directory -Force | Out-Null
            foreach ($file in $Template) {
                Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $categoryDir $file.Name)
            }
            return (Join-Path 'TestDrive:' $Name)
        }

        $script:OneDrivePath = New-TestBaselineFolder -Name 'CISBindOneDrive' -Template $script:OneDriveTemplate
        $script:OneDriveCopy = Join-Path $script:OneDrivePath "8.0 - Windows 11 Benchmarks/$($script:OneDriveTemplate.Name)"
        $script:TwoTemplatePath = New-TestBaselineFolder -Name 'CISBindTwo' -Template @($script:OneDriveTemplate, $script:OutlookTemplate)
        $script:ExpectedOneDriveBinds = @(Get-TestODataBindValue -Node (Get-Content -LiteralPath $script:OneDriveTemplate.FullName -Raw | ConvertFrom-Json -Depth 100 -AsHashtable))

        $relativeDir = Join-Path 'TestDrive:' 'CISBindRelative/4.0 - CIS Benchmarks'
        New-Item -Path $relativeDir -ItemType Directory -Force | Out-Null
        Set-Content -Path (Join-Path $relativeDir 'Relative.json') -Value (@{
                '@odata.type'    = '#microsoft.graph.groupPolicyConfiguration'
                '@odata.context' = 'https://graph.microsoft.com/beta/$metadata#deviceManagement/groupPolicyConfigurations/$entity'
                displayName      = 'Relative Bind Policy'
                description      = ''
                definitionValues = @(
                    @{
                        enabled                 = $true
                        'definition@odata.bind' = "deviceManagement/groupPolicyDefinitions('def-1')"
                    }
                )
            } | ConvertTo-Json -Depth 20)

        $script:TenantId = '00000000-0000-0000-0000-000000000001'
        InModuleScope IntuneHydrationKit {
            $script:HydrationState = @{ TenantId = '00000000-0000-0000-0000-000000000001'; Connected = $true }
            $script:ImportPrefix = '[IHD] '
        }

        Mock Invoke-MgGraphRequest { return @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
    }

    BeforeEach {
        $script:PostedItems = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:PostedItems.Add($item)
                [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
            }
        } -ModuleName IntuneHydrationKit
    }

    It 'Should send the <Environment> Graph host in every bind' -ForEach @(
        @{ Environment = 'USGov'; Endpoint = 'https://graph.microsoft.us' }
        @{ Environment = 'USGovDoD'; Endpoint = 'https://dod-graph.microsoft.us' }
        @{ Environment = 'China'; Endpoint = 'https://microsoftgraph.chinacloudapi.cn' }
    ) {
        Mock Get-MgContext { [PSCustomObject]@{ Environment = $Environment } } -ModuleName IntuneHydrationKit

        $null = Import-CISBaseline -BaselinePath $script:OneDrivePath -TenantId $script:TenantId

        $script:PostedItems.Count | Should -Be 1
        $binds = @(Get-TestODataBindValue -Node ($script:PostedItems[0].BodyJson | ConvertFrom-Json -Depth 100 -AsHashtable))
        $binds.Count | Should -Be $script:ExpectedOneDriveBinds.Count
        $binds.Count | Should -BeGreaterThan 0
        @($binds | Where-Object { $_ -notlike "$Endpoint/beta/deviceManagement/groupPolicyDefinitions(*" }) | Should -BeNullOrEmpty
        @($binds | Where-Object { $_ -match 'graph\.microsoft\.com' }) | Should -BeNullOrEmpty
        $binds | Should -Be @($script:ExpectedOneDriveBinds | ForEach-Object { $_ -replace '^https://graph\.microsoft\.com', $Endpoint })
    }

    It 'Should keep the commercial Graph host for <Case>' -ForEach @(
        @{ Case = 'the Global environment'; MgContext = @{ Environment = 'Global' } }
        @{ Case = 'a context without an environment'; MgContext = @{ Environment = $null } }
        @{ Case = 'no Graph context'; MgContext = $null }
    ) {
        Mock Get-MgContext { if ($MgContext) { [PSCustomObject]$MgContext } } -ModuleName IntuneHydrationKit

        { $null = Import-CISBaseline -BaselinePath $script:OneDrivePath -TenantId $script:TenantId } | Should -Not -Throw

        $script:PostedItems.Count | Should -Be 1
        $binds = @(Get-TestODataBindValue -Node ($script:PostedItems[0].BodyJson | ConvertFrom-Json -Depth 100 -AsHashtable))
        $binds | Should -Be $script:ExpectedOneDriveBinds
    }

    It 'Should fail every bind-bearing policy for an unknown environment instead of sending the commercial host' {
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'Mars' } } -ModuleName IntuneHydrationKit

        $results = @(Import-CISBaseline -BaselinePath $script:TwoTemplatePath -TenantId $script:TenantId)

        $script:PostedItems.Count | Should -Be 0
        $results.Count | Should -Be 2
        foreach ($result in $results) {
            $result.Action | Should -Be 'Failed'
            $result.Status | Should -BeLike 'Prepare error:*Mars*'
        }
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'Should not read the Graph context for a body without a commercial bind' {
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'Mars' } } -ModuleName IntuneHydrationKit

        $null = Import-CISBaseline -BaselinePath (Join-Path 'TestDrive:' 'CISBindRelative') -TenantId $script:TenantId

        $script:PostedItems.Count | Should -Be 1
        @(Get-TestODataBindValue -Node ($script:PostedItems[0].BodyJson | ConvertFrom-Json -Depth 100 -AsHashtable)) | Should -Be @("deviceManagement/groupPolicyDefinitions('def-1')")
        Should -Invoke Get-MgContext -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'Should resolve the Graph host once per run' {
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'USGov' } } -ModuleName IntuneHydrationKit

        $null = Import-CISBaseline -BaselinePath $script:TwoTemplatePath -TenantId $script:TenantId

        $script:PostedItems.Count | Should -Be 2
        Should -Invoke Get-MgContext -ModuleName IntuneHydrationKit -Times 1 -Exactly
    }

    It 'Should leave the template files unchanged' {
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'USGov' } } -ModuleName IntuneHydrationKit

        $null = Import-CISBaseline -BaselinePath $script:OneDrivePath -TenantId $script:TenantId

        (Get-FileHash -LiteralPath $script:OneDriveCopy).Hash | Should -Be $script:OneDriveHash
        (Get-FileHash -LiteralPath $script:OneDriveTemplate.FullName).Hash | Should -Be $script:OneDriveHash
    }
}

Describe 'Import-CISBaseline placeholder substitution and skip guards' {
    BeforeEach {
        $script:PlaceholderTenantId = '11111111-2222-3333-4444-555555555555'
        $script:PostedItems = [System.Collections.Generic.List[object]]::new()
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'Global'; TenantId = $script:PlaceholderTenantId } } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest { return @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults { return @() } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:PostedItems.Add($item)
                [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Created'; Status = 'Success' }
            }
        } -ModuleName IntuneHydrationKit
    }

    It 'Substitutes %OrganizationId% with TenantId in bundled OneDrive and Teams CIS templates' {
        $repoCisPath = Join-Path $PSScriptRoot '..\..\Templates\CISBaselines'
        $templates = @(
            (Get-Item -LiteralPath (Join-Path $repoCisPath '8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Windows OneDrive automatically.json'))
            (Get-Item -LiteralPath (Join-Path $repoCisPath '8.0 - Windows 11 Benchmarks/Microsoft Teams/Baseline - Teams - Restrict sign in to Teams to accounts in specific tenants.json'))
            (Get-Item -LiteralPath (Join-Path $repoCisPath '8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Restrict sign in to Teams to accounts in specific tenants.json'))
        )

        $testRoot = Join-Path 'TestDrive:' 'CISOrgIdReplace'
        $catDir = Join-Path $testRoot '8.0 - Windows 11 Benchmarks'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null
        foreach ($file in $templates) {
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $catDir $file.Name)
        }

        $results = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)

        $script:PostedItems.Count | Should -Be 3
        @($results | Where-Object { $_.Action -eq 'Created' }).Count | Should -Be 3
        foreach ($posted in $script:PostedItems) {
            $posted.BodyJson | Should -Match ([regex]::Escape($script:PlaceholderTenantId))
            $posted.BodyJson | Should -Not -Match '%OrganizationId%'
            $posted.BodyJson | Should -Not -Match 'YOURTENANTID'
        }
    }

    It 'Skips a template that needs the tenant GUID when TenantId is a domain' {
        $source = Join-Path $PSScriptRoot '..\..\Templates\CISBaselines\8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Windows OneDrive automatically.json'
        $testRoot = Join-Path 'TestDrive:' 'CISOrgIdDomain'
        $catDir = Join-Path $testRoot '8.0 - Windows 11 Benchmarks'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath $source -Destination $catDir

        $results = @(Import-CISBaseline -BaselinePath $testRoot -TenantId 'contoso.onmicrosoft.com')

        $script:PostedItems.Count | Should -Be 0
        $results | Should -HaveCount 1
        $results[0].Action | Should -Be 'Skipped'
        $results[0].Status | Should -BeLike '*%OrganizationId%*'
    }

    It 'Skips CIS templates with unfilled placeholders in both live and WhatIf modes and imports once customized' {
        $testRoot = Join-Path 'TestDrive:' 'CISPlaceholderSkip'
        $catDir = Join-Path $testRoot '4.0 - CIS Benchmarks'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null

        $bannerTemplatePath = Join-Path $catDir 'LogonBanner.json'
        @{
            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
            name          = 'CISv4 - WIN - L1 - Logon Banner Title'
            description   = ''
            platforms     = 'windows10'
            technologies  = 'mdm'
            settings      = @(
                @{
                    '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                    settingInstance = @{
                        '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                        settingDefinitionId = 'device_vendor_msft_policy_config_localpoliciessecurityoptions_interactivelogon_messagetitleforusersattemptingtologon'
                        simpleSettingValue  = @{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = '<YOURTITLE>'
                        }
                    }
                }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -Path $bannerTemplatePath -Encoding utf8

        $liveResults = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)
        $liveResults.Count | Should -Be 1
        $liveResults[0].Action | Should -Be 'Skipped'
        $liveResults[0].Status | Should -BeLike '*Requires customization*<YOURTITLE>*'
        $script:PostedItems.Count | Should -Be 0

        $whatIfResults = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId -WhatIf)
        $whatIfResults.Count | Should -Be 1
        $whatIfResults[0].Action | Should -Be 'Skipped'
        $whatIfResults[0].Status | Should -BeLike '*Requires customization*<YOURTITLE>*'

        # Once customized, the template imports cleanly
        $customized = (Get-Content -LiteralPath $bannerTemplatePath -Raw).Replace('<YOURTITLE>', 'Your Organization Security Notice')
        Set-Content -Path $bannerTemplatePath -Value $customized -Encoding utf8

        $afterCustomResults = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)
        $afterCustomResults.Count | Should -Be 1
        $afterCustomResults[0].Action | Should -Be 'Created'
        $script:PostedItems.Count | Should -Be 1
        $script:PostedItems[0].BodyJson | Should -Match 'Your Organization Security Notice'
    }

    It 'Reports Already exists on rerun when a customized policy already exists even if the template has a placeholder' {
        $testRoot = Join-Path 'TestDrive:' 'CISPlaceholderExisting'
        $catDir = Join-Path $testRoot '4.0 - CIS Benchmarks'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null

        @{
            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
            name          = 'CISv4 - WIN - L1 - Logon Banner Title'
            description   = ''
            platforms     = 'windows10'
            technologies  = 'mdm'
            settings      = @(
                @{
                    '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                    settingInstance = @{
                        '@odata.type'       = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                        settingDefinitionId = 'device_vendor_msft_policy_config_localpoliciessecurityoptions_interactivelogon_messagetitleforusersattemptingtologon'
                        simpleSettingValue  = @{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = '<YOURTITLE>'
                        }
                    }
                }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $catDir 'LogonBanner.json') -Encoding utf8

        Mock Get-GraphPagedResults {
            param($Uri, $ProcessItems)
            if ($ProcessItems -and $Uri -like '*configurationPolicies*') {
                & $ProcessItems @(@{ id = 'existing-banner-1'; name = '[IHD] CISv4 - WIN - L1 - Logon Banner Title'; description = 'Imported by Intune Hydration Kit' })
            }
            return @()
        } -ModuleName IntuneHydrationKit
        Mock Test-GraphResourceExists { return $true } -ModuleName IntuneHydrationKit

        $rerunResults = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)
        $rerunResults.Count | Should -Be 1
        $rerunResults[0].Action | Should -Be 'Skipped'
        $rerunResults[0].Status | Should -Be 'Already exists'
        $script:PostedItems.Count | Should -Be 0
    }

    It 'Still deletes previously-imported placeholder policies in RemoveExisting mode' {
        $testRoot = Join-Path 'TestDrive:' 'CISPlaceholderDelete'
        $catDir = Join-Path $testRoot '4.0 - CIS Benchmarks'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null

        @{
            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
            name          = 'CISv4 - WIN - L1 - Logon Banner Title'
            description   = ''
            platforms     = 'windows10'
            technologies  = 'mdm'
            settings      = @(
                @{
                    '@odata.type'   = '#microsoft.graph.deviceManagementConfigurationSetting'
                    settingInstance = @{
                        '@odata.type'      = '#microsoft.graph.deviceManagementConfigurationSimpleSettingInstance'
                        simpleSettingValue = @{
                            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationStringSettingValue'
                            value         = '<YOURTITLE>'
                        }
                    }
                }
            )
        } | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $catDir 'LogonBanner.json') -Encoding utf8

        $script:DeletedItems = [System.Collections.Generic.List[object]]::new()
        Mock Get-HydrationDeleteCandidates {
            param($KnownTemplateNames)
            if ($KnownTemplateNames.Contains('CISv4 - WIN - L1 - Logon Banner Title')) {
                return @(@{ Name = '[IHD] CISv4 - WIN - L1 - Logon Banner Title'; Id = 'old-banner-1'; Url = '/deviceManagement/configurationPolicies/old-banner-1' })
            }
            return @()
        } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:DeletedItems.Add($item)
                [PSCustomObject]@{ Name = $item.Name; Type = 'CISBaselinePolicy'; Action = 'Deleted'; Status = 'Success' }
            }
        } -ModuleName IntuneHydrationKit

        $deleteResults = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId -RemoveExisting)
        $script:DeletedItems.Count | Should -Be 1
        $deleteResults[0].Action | Should -Be 'Deleted'
    }

    It 'Queues only one policy when a baseline folder contains duplicate template names' {
        $testRoot = Join-Path 'TestDrive:' 'CISDuplicateInRun'
        $catA = Join-Path $testRoot 'CategoryA'
        $catB = Join-Path $testRoot 'CategoryB'
        New-Item -Path $catA, $catB -ItemType Directory -Force | Out-Null

        $policyJson = @{
            '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
            name          = 'Baseline - Duplicate Policy'
            description   = ''
            platforms     = 'windows10'
            technologies  = 'mdm'
            settings      = @()
        } | ConvertTo-Json -Depth 10

        Set-Content -Path (Join-Path $catA 'CopyA.json') -Value $policyJson -Encoding utf8
        Set-Content -Path (Join-Path $catB 'CopyB.json') -Value $policyJson -Encoding utf8

        $results = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)

        $script:PostedItems.Count | Should -Be 1
        @($results | Where-Object { $_.Action -eq 'Created' }).Count | Should -Be 1
        $skipped = @($results | Where-Object { $_.Action -eq 'Skipped' })
        $skipped.Count | Should -Be 1
        $skipped[0].Status | Should -Be 'Duplicate template name already queued'
    }

    It 'Treats case-differing template names as distinct when StrictImportPrefix is enabled' {
        $testRoot = Join-Path 'TestDrive:' 'CISStrictCaseDuplicate'
        $catDir = Join-Path $testRoot 'CategoryA'
        New-Item -Path $catDir -ItemType Directory -Force | Out-Null

        foreach ($pair in @(
                @{ File = 'Lower.json'; Name = 'Baseline - Case Policy' }
                @{ File = 'Upper.json'; Name = 'Baseline - CASE Policy' }
            )) {
            @{
                '@odata.type' = '#microsoft.graph.deviceManagementConfigurationPolicy'
                name          = $pair.Name
                description   = ''
                platforms     = 'windows10'
                technologies  = 'mdm'
                settings      = @()
            } | ConvertTo-Json -Depth 10 | Set-Content -Path (Join-Path $catDir $pair.File) -Encoding utf8
        }

        $mod = Get-Module IntuneHydrationKit
        $priorStrict = & $mod { $script:StrictImportPrefix }
        try {
            & $mod { $script:StrictImportPrefix = $true }
            $results = @(Import-CISBaseline -BaselinePath $testRoot -TenantId $script:PlaceholderTenantId)
        } finally {
            & $mod { param($v) $script:StrictImportPrefix = $v } $priorStrict
        }

        $script:PostedItems.Count | Should -Be 2
        @($results | Where-Object { $_.Action -eq 'Created' }).Count | Should -Be 2
    }
}
