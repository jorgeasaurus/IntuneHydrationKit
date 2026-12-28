#Requires -Modules Pester

BeforeAll {
    # Import the module
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    # Create temp directory for test files
    $script:TestTempDir = Join-Path ([System.IO.Path]::GetTempPath()) "PesterTests-$(Get-Random)"
    New-Item -Path $script:TestTempDir -ItemType Directory -Force | Out-Null
}

AfterAll {
    # Cleanup temp directory
    if (Test-Path $script:TestTempDir) {
        Remove-Item -Path $script:TestTempDir -Recurse -Force
    }
}

Describe 'Import-HydrationSettings' {
    Context 'Parameter Validation' {
        It 'Should have Path parameter mandatory' {
            $command = Get-Command Import-HydrationSettings
            $pathParam = $command.Parameters['Path']

            $mandatoryAttr = $pathParam.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] }

            ($mandatoryAttr | Where-Object { $_.Mandatory }).Count | Should -BeGreaterThan 0
        }

        It 'Should validate that Path exists' {
            $command = Get-Command Import-HydrationSettings
            $pathParam = $command.Parameters['Path']

            $validateScript = $pathParam.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateScriptAttribute] }
            $validateScript | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Loading Settings from File' {
        BeforeEach {
            # Mock Write-HydrationLog to suppress output
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
        }

        It 'Should load valid settings file' {
            $settingsContent = @{
                tenant         = @{
                    tenantId   = '12345678-1234-1234-1234-123456789abc'
                    tenantName = 'test.onmicrosoft.com'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'valid-settings.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $result | Should -Not -BeNullOrEmpty
            $result.tenant.tenantId | Should -Be '12345678-1234-1234-1234-123456789abc'
        }

        It 'Should preserve all settings properties' {
            $settingsContent = @{
                tenant         = @{
                    tenantId   = '12345678-1234-1234-1234-123456789abc'
                    tenantName = 'test.onmicrosoft.com'
                }
                authentication = @{
                    mode         = 'clientSecret'
                    clientId     = 'app-id'
                    clientSecret = 'secret-value'
                    environment  = 'USGov'
                }
                options        = @{
                    create  = $true
                    delete  = $false
                    dryRun  = $true
                    verbose = $false
                }
                imports        = @{
                    dynamicGroups     = $true
                    conditionalAccess = $false
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'full-settings.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $result.authentication.mode | Should -Be 'clientSecret'
            $result.authentication.environment | Should -Be 'USGov'
            $result.options.dryRun | Should -Be $true
            $result.imports.dynamicGroups | Should -Be $true
            $result.imports.conditionalAccess | Should -Be $false
        }

        It 'Should throw when tenantId is missing' {
            $settingsContent = @{
                tenant         = @{
                    tenantName = 'test.onmicrosoft.com'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'missing-tenant.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw '*tenantId*'
        }

        It 'Should apply schema defaults for optional settings' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'defaulted-settings.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $result.authentication.environment | Should -Be 'Global'
            $result.options.delete | Should -Be $false
            $result.options.force | Should -Be $false
            $result.options.dryRun | Should -Be $false
            $result.imports.dynamicGroups | Should -Be $true
            $result.imports.mobileApps | Should -Be $false
            $result.imports.cisBaselines | Should -Be $false
            $result.mobileApps.presetId | Should -Be $null
            $result.mobileApps.templateIds | Should -Be @()
            $result.mobileApps.remediation.enabled | Should -Be $true
            $result.platforms | Should -Be @('All')
            $result.reporting.formats | Should -Be @('markdown')
        }

        It 'Should default omitted imports to false so minimal settings only run selected workloads' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $false
                    delete = $true
                }
                imports        = @{
                    mobileApps = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'minimal-mobileapps-delete.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $enabledImports = @($result.imports.Keys | Where-Object { $result.imports[$_] -eq $true })
            $enabledImports | Should -Be @('mobileApps')
            @($result.imports.Keys | Where-Object { $_ -ne 'mobileApps' -and $result.imports[$_] -ne $false }) | Should -BeNullOrEmpty
        }

        It 'Should preserve mobile app settings overrides' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    mobileApps = $true
                }
                mobileApps     = @{
                    presetId    = 'mobile-apps'
                    templateIds = @('google-chrome', 'visual-studio-code')
                    remediation = @{
                        enabled = $false
                    }
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'winget-settings.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $result.mobileApps.presetId | Should -Be 'mobile-apps'
            $result.mobileApps.templateIds | Should -Be @('google-chrome', 'visual-studio-code')
            $result.mobileApps.remediation.enabled | Should -Be $false
        }

        It 'Should throw when mobile app templateIds is not an array' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    mobileApps = $true
                }
                mobileApps     = @{
                    templateIds = 'google-chrome'
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'winget-templateids-string.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw '*root.mobileApps.templateIds*must be an array*'
        }

        It 'Should throw when a required top-level section is missing' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'missing-imports.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw '*root.imports*'
        }

        It 'Should reject <Label> instead of running with the default' -ForEach @(
            @{ Label = 'a mis-cased option'; Section = 'options'; Key = 'DryRun'; Value = $true; Expected = "*root.options.DryRun (did you mean 'dryRun'?)*" }
            @{ Label = 'a misspelled import'; Section = 'imports'; Key = 'conditionalAcces'; Value = $false; Expected = '*root.imports.conditionalAcces.*' }
            @{ Label = 'an unknown section'; Section = $null; Key = 'option'; Value = @{ dryRun = $true }; Expected = '*root.option.*' }
        ) {
            $settingsContent = @{
                tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                authentication = @{ mode = 'interactive' }
                options        = @{ create = $true }
                imports        = @{ deviceFilters = $true }
            }
            if ($Section) { $settingsContent[$Section][$Key] = $Value } else { $settingsContent[$Key] = $Value }
            $settingsPath = Join-Path $script:TestTempDir 'unknown-key.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw ($Expected -replace '\[', '`[')
        }

        It 'Should not repeat the value of an unknown setting' {
            $settingsContent = @{
                tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                authentication = @{ mode = 'clientSecret'; clientId = 'app'; ClientSecret = 'not-for-the-log' }
                options        = @{ create = $true }
                imports        = @{ deviceFilters = $true }
            }
            $settingsPath = Join-Path $script:TestTempDir 'unknown-secret.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $thrown = try { Import-HydrationSettings -Path $settingsPath } catch { $_ }
            $thrown.Exception.Message | Should -BeLike "*root.authentication.ClientSecret (did you mean 'clientSecret'?)*"
            $thrown.Exception.Message | Should -Not -BeLike '*not-for-the-log*'
        }

        It 'Should accept settings.example.json and the retired openIntuneBaseline section' {
            $settingsContent = Get-Content -Path (Join-Path $PSScriptRoot '../../settings.example.json') -Raw | ConvertFrom-Json -AsHashtable
            $settingsContent['openIntuneBaseline'] = @{ repoUrl = 'https://example.com/repo'; branch = 'main'; downloadPath = '' }
            $settingsPath = Join-Path $script:TestTempDir 'retired-section.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            (Import-HydrationSettings -Path $settingsPath).options.create | Should -BeTrue
        }

        It 'Should throw when environment is outside the schema enum' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode        = 'interactive'
                    environment = 'Moon'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'bad-environment.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw '*must be one of*'
        }

        It 'Should throw when clientSecret authentication omits clientSecret' {
            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode     = 'clientSecret'
                    clientId = 'app-id'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'missing-client-secret.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw '*clientSecret*'
        }

        It 'Should throw for invalid JSON' {
            $settingsPath = Join-Path $script:TestTempDir 'invalid.json'
            'not valid json {{{' | Set-Content -Path $settingsPath

            { Import-HydrationSettings -Path $settingsPath } | Should -Throw
        }

        It 'Should throw for non-existent file' {
            { Import-HydrationSettings -Path 'C:\nonexistent\file.json' } | Should -Throw
        }

        It 'Should handle UTF-8 encoded files' {
            $settingsContent = @{
                tenant         = @{
                    tenantId   = '12345678-1234-1234-1234-123456789abc'
                    tenantName = 'test-unicode-\u00e9.onmicrosoft.com'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'utf8-settings.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath -Encoding utf8

            $result = Import-HydrationSettings -Path $settingsPath

            $result | Should -Not -BeNullOrEmpty
        }
    }
    Context 'Return Type' {
        It 'Should return hashtable from file' {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit

            $settingsContent = @{
                tenant         = @{
                    tenantId = '12345678-1234-1234-1234-123456789abc'
                }
                authentication = @{
                    mode = 'interactive'
                }
                options        = @{
                    create = $true
                }
                imports        = @{
                    dynamicGroups = $true
                }
            }

            $settingsPath = Join-Path $script:TestTempDir 'type-test.json'
            $settingsContent | ConvertTo-Json -Depth 10 | Set-Content -Path $settingsPath

            $result = Import-HydrationSettings -Path $settingsPath

            $result | Should -BeOfType [hashtable]
        }
    }
}
