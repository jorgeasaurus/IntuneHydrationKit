#Requires -Modules Pester

BeforeAll {
    # Import the module
    $script:ModuleRoot = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $script:ModuleRoot 'IntuneHydrationKit.psd1') -Force

    # Get reference to the module
    $script:TestModule = Get-Module -Name IntuneHydrationKit

    if (-not $script:TestModule) {
        throw "Failed to import IntuneHydrationKit module"
    }

    function Get-ModuleVariable {
        param([string]$Name)
        & $script:TestModule { param($VarName) Get-Variable -Name $VarName -Scope Script -ValueOnly -ErrorAction SilentlyContinue } $Name
    }

    function Set-ModuleVariable {
        param([string]$Name, $Value)
        & $script:TestModule { param($VarName, $VarValue) Set-Variable -Name $VarName -Value $VarValue -Scope Script } $Name $Value
    }

    # Create a temp directory for test settings files
    $script:TestTempPath = Join-Path ([System.IO.Path]::GetTempPath()) 'IntuneHydrationKitTests'
    if (-not (Test-Path $script:TestTempPath)) {
        New-Item -Path $script:TestTempPath -ItemType Directory -Force | Out-Null
    }
}

AfterAll {
    # Clean up temp directory
    if (Test-Path $script:TestTempPath) {
        Remove-Item -Path $script:TestTempPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Invoke-IntuneHydration' {
    Context 'Parameter Validation' {
        It 'Should have InteractiveTui parameter set as default' {
            $command = Get-Command Invoke-IntuneHydration
            $command.DefaultParameterSet | Should -Be 'InteractiveTui'
        }

        It 'Should have four parameter sets' {
            $command = Get-Command Invoke-IntuneHydration
            $command.ParameterSets.Name | Should -Contain 'InteractiveTui'
            $command.ParameterSets.Name | Should -Contain 'SettingsFile'
            $command.ParameterSets.Name | Should -Contain 'Interactive'
            $command.ParameterSets.Name | Should -Contain 'ServicePrincipal'
        }

        It 'Should limit target switch <Switch> to the Interactive, ServicePrincipal, and AccessToken sets in <Source>' -ForEach @(
            foreach ($source in @('module function', 'wrapper script')) {
                foreach ($switchName in @(
                        'OpenIntuneBaseline', 'ComplianceTemplates', 'AppProtection', 'NotificationTemplates',
                        'EnrollmentProfiles', 'DynamicGroups', 'StaticGroups', 'DeviceFilters', 'ConditionalAccess',
                        'MobileApps', 'CISBaselines', 'AppleUpdates', 'MaintenanceWindows', 'Remediations', 'WindowsUpdates', 'All'
                    )) {
                    @{ Source = $source; Switch = $switchName }
                }
            }
        ) {
            $command = if ($Source -eq 'wrapper script') {
                Get-Command (Join-Path $script:ModuleRoot 'Invoke-IntuneHydration.ps1')
            } else {
                Get-Command Invoke-IntuneHydration -CommandType Function
            }
            $param = $command.Parameters[$Switch]
            $param | Should -Not -BeNullOrEmpty

            $setNames = @($param.Attributes |
                    Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } |
                    ForEach-Object ParameterSetName | Sort-Object)

            $setNames | Should -Be @('AccessToken', 'Interactive', 'ServicePrincipal')
        }

        It 'Should require SettingsPath in SettingsFile mode' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['SettingsPath']

            $settingsFileSet = $param.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.ParameterSetName -eq 'SettingsFile' }

            $settingsFileSet.Mandatory | Should -Be $true
        }

        It 'Should require TenantId in Interactive parameter set' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['TenantId']

            $interactiveSet = $param.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.ParameterSetName -eq 'Interactive' }

            $interactiveSet.Mandatory | Should -Be $true
        }

        It 'Should require TenantId in ServicePrincipal parameter set' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['TenantId']

            $spSet = $param.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.ParameterSetName -eq 'ServicePrincipal' }

            $spSet.Mandatory | Should -Be $true
        }

        It 'Should validate TenantId as GUID format' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['TenantId']

            $validatePattern = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidatePatternAttribute] }
            $validatePattern | Should -Not -BeNullOrEmpty
        }

        It 'Should require Interactive switch in Interactive parameter set' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['Interactive']

            $interactiveSet = $param.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.ParameterSetName -eq 'Interactive' }

            $interactiveSet.Mandatory | Should -Be $true
        }

        It 'Should require ClientId in ServicePrincipal parameter set' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['ClientId']

            $spSet = $param.Attributes |
                Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] -and $_.ParameterSetName -eq 'ServicePrincipal' }

            $spSet.Mandatory | Should -Be $true
        }

        It 'Should require ClientSecret as SecureString' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['ClientSecret']

            $param.ParameterType | Should -Be ([SecureString])
        }

        It 'Should validate Environment parameter values' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['Environment']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'Global'
            $validateSet.ValidValues | Should -Contain 'USGov'
            $validateSet.ValidValues | Should -Contain 'USGovDoD'
            $validateSet.ValidValues | Should -Contain 'Germany'
            $validateSet.ValidValues | Should -Contain 'China'
        }

        It 'Should validate ReportFormats parameter values' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['ReportFormats']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'markdown'
            $validateSet.ValidValues | Should -Contain 'json'
        }

        It 'Should not have BaselineRepoUrl parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $command.Parameters.ContainsKey('BaselineRepoUrl') | Should -Be $false
        }

        It 'Should not have BaselineBranch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $command.Parameters.ContainsKey('BaselineBranch') | Should -Be $false
        }

        It 'Should not have BaselineDownloadPath parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $command.Parameters.ContainsKey('BaselineDownloadPath') | Should -Be $false
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Invoke-IntuneHydration
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }
    }

    Context 'Target Switch Parameters' {
        It 'Should have All switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['All']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have DynamicGroups switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['DynamicGroups']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have DeviceFilters switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['DeviceFilters']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have OpenIntuneBaseline switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['OpenIntuneBaseline']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have ComplianceTemplates switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['ComplianceTemplates']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have AppProtection switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['AppProtection']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have EnrollmentProfiles switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['EnrollmentProfiles']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have ConditionalAccess switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['ConditionalAccess']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have NotificationTemplates switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['NotificationTemplates']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have CISBaselines switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['CISBaselines']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have Remediations switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['Remediations']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should have WindowsUpdates switch parameter' {
            $command = Get-Command Invoke-IntuneHydration
            $param = $command.Parameters['WindowsUpdates']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Settings File Validation' {
        BeforeAll {
            # Mock all dependent functions to prevent actual execution
            Mock Import-HydrationSettings -ModuleName IntuneHydrationKit
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
            Mock Invoke-GroupBatchImport { @() } -ModuleName IntuneHydrationKit
        }

        It 'Should reject non-existent settings file path' {
            { Invoke-IntuneHydration -SettingsPath '/nonexistent/path/settings.json' } |
                Should -Throw
        }

        It 'Should call Import-HydrationSettings with correct path' {
            # Create a valid test settings file
            $testSettingsPath = Join-Path $script:TestTempPath 'test-settings.json'
            @{
                tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                authentication = @{ mode = 'interactive'; environment = 'Global' }
                options        = @{ create = $true; delete = $false }
                imports        = @{ dynamicGroups = $true }
                reporting      = @{ outputPath = 'Reports'; formats = @('markdown') }
            } | ConvertTo-Json -Depth 10 | Out-File -FilePath $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                return @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false }
                    imports        = @{ dynamicGroups = $true }
                    reporting      = @{ outputPath = 'Reports'; formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath -WhatIf

            Should -Invoke Import-HydrationSettings -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should require SettingsPath when SettingsFile mode has bound parameters' {
            { Invoke-IntuneHydration -Delete -WhatIf } |
                Should -Throw '*Parameter set cannot be resolved*'
        }
    }

    Context 'Parameter Mode - Target Validation' {
        BeforeAll {
            # Mock all dependent functions
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
        }

        It 'Should throw when no target is specified in parameter mode' {
            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create } |
                Should -Throw '*At least one target must be enabled*'
        }

        It 'Should not throw when -All switch is used' {
            Mock Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit
            Mock Import-IntuneBaseline -ModuleName IntuneHydrationKit
            Mock Import-CISBaseline -ModuleName IntuneHydrationKit
            Mock Import-IntuneCompliancePolicy -ModuleName IntuneHydrationKit
            Mock Import-IntuneNotificationTemplate -ModuleName IntuneHydrationKit
            Mock Import-IntuneAppProtectionPolicy -ModuleName IntuneHydrationKit
            Mock Import-IntuneEnrollmentProfile -ModuleName IntuneHydrationKit
            Mock Import-IntuneConditionalAccessPolicy -ModuleName IntuneHydrationKit
            Mock Import-IntuneMobileApp { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneWinGetApp { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneRemediation { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneWindowsUpdatePolicy { @() } -ModuleName IntuneHydrationKit
            Mock New-IntuneDynamicGroup -ModuleName IntuneHydrationKit
            Mock Get-ChildItem { @() } -ModuleName IntuneHydrationKit

            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -All -WhatIf } |
                Should -Not -Throw
        }

        It 'Should not throw when specific target is specified' {
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit

            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf } |
                Should -Not -Throw
        }
    }

    Context 'Create/Delete Mode Validation' {
        BeforeAll {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
        }

        It 'Should throw when both Create and Delete are specified' {
            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -Delete -DeviceFilters -WhatIf } |
                Should -Throw "*Only one of 'create' or 'delete'*"
        }

        It 'Should throw when neither Create nor Delete is specified' {
            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -DeviceFilters -WhatIf } |
                Should -Throw "*At least one of 'create' or 'delete'*"
        }

        It 'Should not throw when only Create is specified' {
            { Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf } |
                Should -Not -Throw
        }
    }

    Context 'Authentication Flow' {
        BeforeAll {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
        }

        It 'Should call Connect-IntuneHydration with Interactive parameter' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Connect-IntuneHydration -ModuleName IntuneHydrationKit -ParameterFilter {
                $Interactive -eq $true
            }
        }

        It 'Should call Connect-IntuneHydration with correct TenantId' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Connect-IntuneHydration -ModuleName IntuneHydrationKit -ParameterFilter {
                $TenantId -eq '12345678-1234-1234-1234-123456789abc'
            }
        }

        It 'Should call Connect-IntuneHydration with specified Environment' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -Environment USGov -WhatIf

            Should -Invoke Connect-IntuneHydration -ModuleName IntuneHydrationKit -ParameterFilter {
                $Environment -eq 'USGov'
            }
        }

        It 'Should pass selected workload scopes to Connect-IntuneHydration' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Connect-IntuneHydration -ModuleName IntuneHydrationKit -ParameterFilter {
                $Scopes -contains 'Organization.Read.All' -and
                $Scopes -contains 'LicenseAssignment.Read.All' -and
                $Scopes -contains 'DeviceManagementConfiguration.ReadWrite.All' -and
                $Scopes -notcontains 'Group.ReadWrite.All' -and
                $Scopes -notcontains 'Policy.ReadWrite.ConditionalAccess' -and
                $Scopes -notcontains 'DeviceManagementApps.ReadWrite.All'
            }
        }

        It 'Should always call Test-IntunePrerequisites' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should preserve ClientSecret as SecureString for service principal authentication' {
            $secret = ConvertTo-SecureString 'super-secret' -AsPlainText -Force

            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -ClientId 'client-id' -ClientSecret $secret -Create -DeviceFilters -WhatIf

            Should -Invoke Connect-IntuneHydration -ModuleName IntuneHydrationKit -ParameterFilter {
                $TenantId -eq '12345678-1234-1234-1234-123456789abc' -and
                $ClientId -eq 'client-id' -and
                $ClientSecret -is [SecureString] -and
                $null -eq $Scopes
            }
        }
    }

    Context 'Settings-driven execution behavior' {
        BeforeEach {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Write-HydrationExecutionSettingsSummary -ModuleName IntuneHydrationKit
            Mock Write-HydrationExecutionSummary {
                @{
                    Summary            = @{ Failed = 0 }
                    ReportPath         = $null
                    JsonReportPath     = $null
                    ElapsedTime        = [TimeSpan]::FromSeconds(3)
                    ElapsedTimeDisplay = '00:00:03'
                }
            } -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit

            Set-ModuleVariable -Name 'WhatIfPreference' -Value $false
            Set-ModuleVariable -Name 'VerbosePreference' -Value 'SilentlyContinue'
        }

        It 'Should apply dry-run and verbose settings without mutating module-scoped preferences' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-dryrun-verbose.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $true }
                    imports        = @{ deviceFilters = $true }
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath

            Should -Invoke Initialize-HydrationLogging -ModuleName IntuneHydrationKit -ParameterFilter {
                $EnableVerbose -eq $true
            } -Times 1
            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -ParameterFilter {
                $WhatIf -eq $true
            } -Times 1

            Get-ModuleVariable -Name 'WhatIfPreference' | Should -Be $false
            Get-ModuleVariable -Name 'VerbosePreference' | Should -Be 'SilentlyContinue'
        }

        It 'Should emit verbose records when settings request verbose output' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-verbose-scope.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $true }
                    imports        = @{ deviceFilters = $true }
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit

            $result = Invoke-IntuneHydration -SettingsPath $testSettingsPath 4>&1
            $verboseMessages = @($result | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object { $_.Message })

            $verboseMessages | Should -Contain 'Verbose output enabled for this hydration run'
            Get-ModuleVariable -Name 'VerbosePreference' | Should -Be 'SilentlyContinue'
        }

        It 'Should pass execution start time to the summary writer' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-summary-timer.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $false }
                    imports        = @{ deviceFilters = $true }
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath | Out-Null

            Should -Invoke Write-HydrationExecutionSummary -ModuleName IntuneHydrationKit -ParameterFilter {
                $StartTime -is [datetime]
            } -Times 1
        }

        It 'Should resolve ordered settings-file dictionaries and command-line force override' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-ordered-force.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                [ordered]@{
                    tenant         = [ordered]@{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = [ordered]@{ mode = 'interactive'; environment = 'Global' }
                    options        = [ordered]@{ create = $false; delete = $true; force = $false; dryRun = $false; verbose = $false }
                    imports        = [ordered]@{ deviceFilters = $true }
                    reporting      = [ordered]@{ formats = @('markdown') }
                    mobileApps     = [ordered]@{ remediation = [ordered]@{ enabled = $false } }
                }
            } -ModuleName IntuneHydrationKit

            { Invoke-IntuneHydration -SettingsPath $testSettingsPath -Force | Out-Null } | Should -Not -Throw

            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -ParameterFilter {
                $RemoveExisting -eq $true
            } -Times 1
            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -ParameterFilter {
                $Imports -is [hashtable] -and $Imports.deviceFilters -eq $true
            } -Times 1
        }

        It 'Should let command-line Delete override settings-file create mode' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-delete-override.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; force = $false; dryRun = $true; verbose = $false }
                    imports        = @{ deviceFilters = $true }
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath -Delete -Force | Out-Null

            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -ParameterFilter {
                $RemoveExisting -eq $true
            } -Times 1
        }

        It 'Should pass baseline platform filters to prerequisite checks' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-baseline-platforms.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $false }
                    imports        = @{ openIntuneBaseline = $true }
                    platforms      = @('Windows')
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit
            Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath | Out-Null

            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -ParameterFilter {
                $BaselinePlatforms.Count -eq 1 -and $BaselinePlatforms -contains 'Windows'
            } -Times 1
        }

        It 'Should let command-line Platform All override settings-file platform filters' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-platform-all-override.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $false }
                    imports        = @{ openIntuneBaseline = $true }
                    platforms      = @('Windows')
                    reporting      = @{ formats = @('markdown') }
                }
            } -ModuleName IntuneHydrationKit
            Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath -Platform All | Out-Null

            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -ParameterFilter {
                $BaselinePlatforms.Count -eq 1 -and $BaselinePlatforms -contains 'All'
            } -Times 1
            Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -ParameterFilter {
                @($Platform).Count -eq 1 -and $Platform[0] -eq 'All'
            } -Times 1
        }
    }

    Context 'Return Value' {
        BeforeAll {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
        }

        It 'Should return object with Success property' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result.Success | Should -Be $true
        }

        It 'Should return object with Summary property' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            $result.Summary | Should -Not -BeNullOrEmpty
        }

        It 'Should return object with Results property' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            # Results is an array (can be empty) - check hashtable keys
            $result.Keys | Should -Contain 'Results'
        }

        It 'Should return object with ReportPath property' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            $result.ReportPath | Should -Not -BeNullOrEmpty
        }

        It 'Should return object with elapsed time properties' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            $result.Keys | Should -Contain 'ElapsedTime'
            $result.Keys | Should -Contain 'ElapsedTimeDisplay'
            $result.ElapsedTime | Should -BeOfType ([TimeSpan])
            $result.ElapsedTimeDisplay | Should -Match '^\d{2}:\d{2}:\d{2}$'
        }

        It 'Should return Success = false when there are failures' {
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 1; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit

            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            $result.Success | Should -Be $false
        }
    }

    Context 'Step result normalization' {
        BeforeAll {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 1; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit
            Mock Invoke-HydrationGroupStep {
                $null
                [PSCustomObject]@{
                    Name   = 'Test Static Group'
                    Type   = 'StaticGroup'
                    Action = 'Created'
                    Status = 'Success'
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should ignore null group-step output when collecting results' {
            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -StaticGroups -WhatIf

            $result.Results | Should -HaveCount 1
            $result.Results[0].Name | Should -Be 'Test Static Group'
        }

        It 'Should ignore null import-step output when collecting results' {
            Mock Invoke-HydrationGroupStep { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneNotificationTemplate {
                $null
                [PSCustomObject]@{
                    Name   = 'Test Notification Template'
                    Type   = 'NotificationTemplate'
                    Action = 'Deleted'
                    Status = 'Success'
                }
            } -ModuleName IntuneHydrationKit

            $result = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Delete -NotificationTemplates -Force

            $result.Results | Should -HaveCount 1
            $result.Results[0].Name | Should -Be 'Test Notification Template'
        }
    }

    Context 'Import Function Calls' {
        BeforeAll {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Get-ResultSummary { return @{ Created = 0; Updated = 0; Skipped = 0; Failed = 0; WouldCreate = 0; WouldUpdate = 0; WouldDelete = 0; Deleted = 0 } } -ModuleName IntuneHydrationKit

            # Mock all import functions
            Mock Import-IntuneDeviceFilter { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneBaseline { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneCompliancePolicy { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneNotificationTemplate { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneAppProtectionPolicy { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneEnrollmentProfile { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneConditionalAccessPolicy { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneMobileApp { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneWinGetApp { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneRemediation { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneWindowsUpdatePolicy { @() } -ModuleName IntuneHydrationKit
            Mock Import-CISBaseline { @() } -ModuleName IntuneHydrationKit
            Mock New-IntuneDynamicGroup { @{ Action = 'Created'; Id = 'test-id' } } -ModuleName IntuneHydrationKit
            Mock Invoke-GroupBatchImport { @() } -ModuleName IntuneHydrationKit
        }

        It 'Should call Import-IntuneDeviceFilter when DeviceFilters is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneCompliancePolicy when ComplianceTemplates is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -ComplianceTemplates -WhatIf

            Should -Invoke Import-IntuneCompliancePolicy -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneConditionalAccessPolicy when ConditionalAccess is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -ConditionalAccess -WhatIf

            Should -Invoke Import-IntuneConditionalAccessPolicy -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneEnrollmentProfile when EnrollmentProfiles is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -EnrollmentProfiles -WhatIf

            Should -Invoke Import-IntuneEnrollmentProfile -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneAppProtectionPolicy when AppProtection is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -AppProtection -WhatIf

            Should -Invoke Import-IntuneAppProtectionPolicy -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneNotificationTemplate when NotificationTemplates is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -NotificationTemplates -WhatIf

            Should -Invoke Import-IntuneNotificationTemplate -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-CISBaseline when CISBaselines is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -CISBaselines -WhatIf

            Should -Invoke Import-CISBaseline -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneRemediation when Remediations is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -Remediations -WhatIf

            Should -Invoke Import-IntuneRemediation -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneWindowsUpdatePolicy when WindowsUpdates is enabled' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -WindowsUpdates -WhatIf

            Should -Invoke Import-IntuneWindowsUpdatePolicy -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $WhatIf -eq $true
            }
        }

        It 'Should skip WindowsUpdates when selected platform is unsupported' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -WindowsUpdates -Platform macOS -WhatIf

            Should -Invoke Import-IntuneWindowsUpdatePolicy -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should call WinGet and scoped legacy mobile app importers when MobileApps is enabled' {
            $expectedWindowsFallbackTemplateIds = & $script:TestModule { Get-WindowsLegacyMobileAppTemplateId }

            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -MobileApps -WhatIf

            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                -not $PSBoundParameters.ContainsKey('PresetId') -and
                -not $PSBoundParameters.ContainsKey('TemplateId') -and
                $RemediationEnabled -eq $true -and
                $WhatIf -eq $true
            }

            Should -Invoke Import-IntuneMobileApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                @($Platform).Count -eq 1 -and $Platform[0] -eq 'macOS'
            }

            Should -Invoke Import-IntuneMobileApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                @($Platform).Count -eq 1 -and
                $Platform[0] -eq 'Windows' -and
                (Compare-Object -ReferenceObject $expectedWindowsFallbackTemplateIds -DifferenceObject $TemplateId).Count -eq 0
            }
        }

        It 'Should not call WinGet apps for macOS-only MobileApps' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -MobileApps -Platform macOS -WhatIf

            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneMobileApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                @($Platform).Count -eq 1 -and $Platform[0] -eq 'macOS'
            }
        }

        It 'Should skip MobileApps when selected platform is unsupported for mobile app imports' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Delete -MobileApps -Platform iOS -Force -WhatIf

            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneMobileApp -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -ParameterFilter {
                $Imports.mobileApps -eq $false
            } -Times 1
        }

        It 'Should skip platform-neutral delete workloads when a specific platform is selected' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Delete -All -Platform Linux -Force -WhatIf

            Should -Invoke Import-IntuneNotificationTemplate -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneConditionalAccessPolicy -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Test-IntunePrerequisites -ModuleName IntuneHydrationKit -ParameterFilter {
                $Imports.notificationTemplates -eq $false -and
                $Imports.conditionalAccess -eq $false -and
                $Imports.complianceTemplates -eq $true -and
                $Imports.cisBaselines -eq $true
            } -Times 1
        }

        It 'Should call all import functions when -All is specified' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -All -WhatIf

            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-CISBaseline -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneCompliancePolicy -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneNotificationTemplate -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneAppProtectionPolicy -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneEnrollmentProfile -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneConditionalAccessPolicy -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneRemediation -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneWindowsUpdatePolicy -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should call Import-IntuneBaseline without BaselinePath parameter' {
            $script:capturedBaselineParams = $null
            Mock Import-IntuneBaseline {
                $script:capturedBaselineParams = $PSBoundParameters
                return @()
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -OpenIntuneBaseline -WhatIf

            Should -Invoke Import-IntuneBaseline -ModuleName IntuneHydrationKit -Times 1
            $script:capturedBaselineParams.ContainsKey('BaselinePath') | Should -Be $false
        }

        It 'Should not call import functions for disabled targets' {
            Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -DeviceFilters -WhatIf

            Should -Invoke Import-IntuneDeviceFilter -ModuleName IntuneHydrationKit -Times 1
            Should -Invoke Import-IntuneCompliancePolicy -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneConditionalAccessPolicy -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 0
        }
    }

    Context 'Mobile app settings' {
        BeforeEach {
            Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
            Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
            Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog -ModuleName IntuneHydrationKit
            Mock Write-HydrationExecutionSettingsSummary -ModuleName IntuneHydrationKit
            Mock Write-HydrationExecutionSummary {
                @{
                    Summary            = @{ Failed = 0 }
                    ReportPath         = $null
                    JsonReportPath     = $null
                    ElapsedTime        = [TimeSpan]::FromSeconds(3)
                    ElapsedTimeDisplay = '00:00:03'
                }
            } -ModuleName IntuneHydrationKit
            Mock Get-ObfuscatedTenantId { return '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
            Mock Import-IntuneMobileApp { @() } -ModuleName IntuneHydrationKit
            Mock Import-IntuneWinGetApp { @() } -ModuleName IntuneHydrationKit
        }

        It 'Should pass configured mobile app preset and template IDs from settings mode' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-mobile-apps.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $false }
                    imports        = @{ mobileApps = $true }
                    mobileApps     = @{
                        presetId    = 'mobile-apps'
                        templateIds = @('google-chrome')
                        remediation = @{ enabled = $false }
                    }
                    reporting      = @{ formats = @('markdown') }
                    platforms      = @('Windows')
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath | Out-Null

            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $PresetId -eq 'mobile-apps' -and
                @($TemplateId).Count -eq 1 -and
                $TemplateId[0] -eq 'google-chrome' -and
                $RemediationEnabled -eq $false -and
                $WhatIf -eq $true
            }
        }

        It 'Should not import WinGet apps in settings mode with macOS-only platform filter' {
            $testSettingsPath = Join-Path $script:TestTempPath 'settings-mobile-apps-macos.json'
            '{}' | Set-Content -Path $testSettingsPath -Encoding utf8

            Mock Import-HydrationSettings {
                @{
                    tenant         = @{ tenantId = '12345678-1234-1234-1234-123456789abc' }
                    authentication = @{ mode = 'interactive'; environment = 'Global' }
                    options        = @{ create = $true; delete = $false; dryRun = $true; verbose = $false }
                    imports        = @{ mobileApps = $true }
                    mobileApps     = @{ presetId = 'mobile-apps'; templateIds = @('google-chrome') }
                    reporting      = @{ formats = @('markdown') }
                    platforms      = @('macOS')
                }
            } -ModuleName IntuneHydrationKit

            Invoke-IntuneHydration -SettingsPath $testSettingsPath | Out-Null

            Should -Invoke Import-IntuneWinGetApp -ModuleName IntuneHydrationKit -Times 0
            Should -Invoke Import-IntuneMobileApp -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                @($Platform).Count -eq 1 -and $Platform[0] -eq 'macOS'
            }
        }
    }
}
