#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
    $script:HydrationModule = Get-Module IntuneHydrationKit

    $script:OpenIntuneTemplates = Get-ChildItem -Path (Join-Path $modulePath 'Templates/OpenIntuneBaseline') -Filter '*.json' -File -Recurse
    $script:CisTemplates = Get-ChildItem -Path (Join-Path $modulePath 'Templates/CISBaselines') -Filter '*.json' -File -Recurse
    $script:DynamicGroupTemplatePath = Join-Path $modulePath 'Templates/DynamicGroups'
    $script:DynamicGroupTemplates = Get-ChildItem -Path $script:DynamicGroupTemplatePath -Filter '*.json' -File
    $script:DeviceFilterTemplatePath = Join-Path $modulePath 'Templates/Filters'
    $script:DeviceFilterTemplates = Get-ChildItem -Path $script:DeviceFilterTemplatePath -Filter '*.json' -File
    $script:WinGetRoot = Join-Path $modulePath 'Templates/MobileApps/Windows/WinGet'
    $script:WinGetAppTemplates = Get-ChildItem -Path (Join-Path $script:WinGetRoot 'Apps') -Filter '*.json' -File
    $script:WinGetPresetTemplates = Get-ChildItem -Path (Join-Path $script:WinGetRoot 'Presets') -Filter '*.json' -File
    $script:WinGetSchemaTemplates = Get-ChildItem -Path (Join-Path $script:WinGetRoot 'Schemas') -Filter '*.json' -File
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Bundled template contracts' {
    It 'Should load bundled OpenIntune and CIS templates as valid JSON' {
        $allTemplates = @($script:OpenIntuneTemplates) + @($script:CisTemplates)
        $allTemplates.Count | Should -BeGreaterThan 0

        foreach ($templateFile in $allTemplates) {
            {
                $null = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
            } | Should -Not -Throw
        }
    }

    It 'Should not bundle OpenIntune or CIS templates with tenant-specific scope tag IDs' {
        $offenders = foreach ($templateFile in (@($script:OpenIntuneTemplates) + @($script:CisTemplates))) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
            if ($template -isnot [PSCustomObject] -or -not $template.PSObject.Properties['roleScopeTagIds']) {
                continue
            }

            if (@($template.roleScopeTagIds | Where-Object { [string]$_ -ne '0' }).Count -gt 0) {
                $templateFile.FullName
            }
        }

        @($offenders) | Should -BeNullOrEmpty
    }

    It 'Should keep manifest release notes scoped to release notes only' {
        $manifest = Import-PowerShellDataFile -Path (Join-Path $modulePath 'IntuneHydrationKit.psd1')
        $releaseNotes = [string]$manifest.PrivateData.PSData.ReleaseNotes

        $releaseNotes | Should -Match '## v\d+\.\d+\.\d+'
        $releaseNotes | Should -Not -Match 'Install-Module'
        $releaseNotes | Should -Not -Match 'Update-Module'
        $releaseNotes | Should -Not -Match 'Install directly from the PowerShell Gallery'
    }

    It 'Should keep hyphens out of Autopilot deployment profile names and descriptions' {
        # Graph answers 400 BadRequest to a windowsAutopilotDeploymentProfiles POST with '-' in either field.
        $profiles = @(Get-ChildItem -Path (Join-Path $modulePath 'Templates/Enrollment') -Filter '*.json' -File -Recurse | ForEach-Object {
                $template = Get-Content -Path $_.FullName -Raw | ConvertFrom-Json -Depth 100
                if ("$($template.'@odata.type')" -like '*WindowsAutopilotDeploymentProfile') {
                    [pscustomobject]@{ File = $_.Name; DisplayName = "$($template.displayName)"; Description = "$($template.description)" }
                }
            })

        $profiles.Count | Should -BeGreaterThan 0
        $offenders = @($profiles | Where-Object { $_.DisplayName -like '*-*' -or $_.Description -like '*-*' } | ForEach-Object { "$($_.File): '$($_.DisplayName)' / '$($_.Description)'" })
        $offenders | Should -BeNullOrEmpty
    }

    It 'Should load bundled dynamic group templates as valid JSON with unique names' {
        $script:DynamicGroupTemplates.Count | Should -BeGreaterThan 0
        $displayNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($templateFile in $script:DynamicGroupTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            $groups = @($template.groups)
            $groups.Count | Should -BeGreaterThan 0 -Because $templateFile.FullName

            foreach ($group in $groups) {
                [string]::IsNullOrWhiteSpace([string]$group.displayName) | Should -BeFalse -Because $templateFile.FullName
                [string]::IsNullOrWhiteSpace([string]$group.description) | Should -BeFalse -Because $templateFile.FullName
                [string]::IsNullOrWhiteSpace([string]$group.membershipRule) | Should -BeFalse -Because $templateFile.FullName

                if ($group.PSObject.Properties['platform']) {
                    [string]$group.platform | Should -BeIn @('All', 'Windows', 'macOS', 'iOS', 'Android') -Because $group.displayName
                }

                $displayNames.Add([string]$group.displayName) | Should -BeTrue -Because "Duplicate dynamic group name: $($group.displayName)"
            }
        }
    }

    It 'Should load bundled device filter templates as valid JSON with unique names' {
        $script:DeviceFilterTemplates.Count | Should -BeGreaterThan 0
        $displayNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($templateFile in $script:DeviceFilterTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            $filters = @($template.filters)
            $filters.Count | Should -BeGreaterThan 0 -Because $templateFile.FullName

            foreach ($filter in $filters) {
                [string]::IsNullOrWhiteSpace([string]$filter.displayName) | Should -BeFalse -Because $templateFile.FullName
                [string]::IsNullOrWhiteSpace([string]$filter.description) | Should -BeFalse -Because $templateFile.FullName
                [string]::IsNullOrWhiteSpace([string]$filter.platform) | Should -BeFalse -Because $templateFile.FullName
                [string]::IsNullOrWhiteSpace([string]$filter.rule) | Should -BeFalse -Because $templateFile.FullName
                [string]$filter.platform | Should -BeIn @('androidForWork', 'iOS', 'macOS', 'windows10AndLater') -Because $filter.displayName

                $displayNames.Add([string]$filter.displayName) | Should -BeTrue -Because "Duplicate device filter name: $($filter.displayName)"
            }
        }
    }

    It 'Should include the web-app OS-version dynamic group templates' {
        $groups = foreach ($templateFile in $script:DynamicGroupTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            @($template.groups)
        }
        $expectedGroups = @{
            'Intune - Windows 11 24H2 Devices'      = @{ Platform = 'Windows'; Rule = '(device.deviceOSType -eq "Windows") and (device.deviceOSVersion -startsWith "10.0.26100") and (device.managementType -eq "MDM")' }
            'Intune - Windows 11 25H2 Devices'      = @{ Platform = 'Windows'; Rule = '(device.deviceOSType -eq "Windows") and (device.deviceOSVersion -startsWith "10.0.26200") and (device.managementType -eq "MDM")' }
            'Intune - Windows 11 26H1 Devices'      = @{ Platform = 'Windows'; Rule = '(device.deviceOSType -eq "Windows") and (device.deviceOSVersion -startsWith "10.0.28000") and (device.managementType -eq "MDM")' }
            'Intune - macOS 27 Golden Gate Devices' = @{ Platform = 'macOS'; Rule = '(device.deviceOSType -eq "MacMDM") and (device.deviceOSVersion -startsWith "27.")' }
            'Intune - macOS 26 Tahoe Devices'       = @{ Platform = 'macOS'; Rule = '(device.deviceOSType -eq "MacMDM") and (device.deviceOSVersion -startsWith "26.")' }
            'Intune - macOS 15 Sequoia Devices'     = @{ Platform = 'macOS'; Rule = '(device.deviceOSType -eq "MacMDM") and (device.deviceOSVersion -startsWith "15.")' }
            'Intune - macOS 14 Sonoma Devices'      = @{ Platform = 'macOS'; Rule = '(device.deviceOSType -eq "MacMDM") and (device.deviceOSVersion -startsWith "14.")' }
            'Intune - iOS iPadOS 26 Devices'        = @{ Platform = 'iOS'; Rule = '((device.deviceOSType -eq "iOS") or (device.deviceOSType -eq "iPad")) and (device.deviceOSVersion -startsWith "26.")' }
            'Intune - iOS iPadOS 18 Devices'        = @{ Platform = 'iOS'; Rule = '((device.deviceOSType -eq "iOS") or (device.deviceOSType -eq "iPad")) and (device.deviceOSVersion -startsWith "18.")' }
        }

        $groups | Should -HaveCount 62
        foreach ($name in $expectedGroups.Keys) {
            $group = $groups | Where-Object { $_.displayName -eq $name }
            $group | Should -HaveCount 1
            $group.platform | Should -Be $expectedGroups[$name].Platform
            $group.membershipRule | Should -Be $expectedGroups[$name].Rule
        }
    }

    It 'Should include the web-app OS-version device filter templates' {
        $filters = foreach ($templateFile in $script:DeviceFilterTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            @($template.filters)
        }
        $expectedFilters = @{
            'Windows - Windows 11 24H2 Devices'    = @{ Platform = 'windows10AndLater'; Rule = '(device.operatingSystemVersion -ge 10.0.26100.0) and (device.operatingSystemVersion -lt 10.0.26101.0)' }
            'Windows - Windows 11 25H2 Devices'    = @{ Platform = 'windows10AndLater'; Rule = '(device.operatingSystemVersion -ge 10.0.26200.0) and (device.operatingSystemVersion -lt 10.0.26201.0)' }
            'Windows - Windows 11 26H1 Devices'    = @{ Platform = 'windows10AndLater'; Rule = '(device.operatingSystemVersion -ge 10.0.28000.0) and (device.operatingSystemVersion -lt 10.0.28001.0)' }
            'Windows - Windows 11 26H2 Devices'    = @{ Platform = 'windows10AndLater'; Rule = '(device.operatingSystemVersion -ge 10.0.26300.0) and (device.operatingSystemVersion -lt 10.0.26301.0)' }
            'iOS - iOS 27 Devices'                 = @{ Platform = 'iOS'; Rule = '(device.operatingSystemVersion -ge 27.0.0.0) and (device.operatingSystemVersion -lt 28.0.0.0)' }
            'iOS - iOS 26 Devices'                 = @{ Platform = 'iOS'; Rule = '(device.operatingSystemVersion -ge 26.0.0.0) and (device.operatingSystemVersion -lt 27.0.0.0)' }
            'iOS - iOS 18 Devices'                 = @{ Platform = 'iOS'; Rule = '(device.operatingSystemVersion -ge 18.0.0.0) and (device.operatingSystemVersion -lt 19.0.0.0)' }
            'macOS - macOS 27 Golden Gate Devices' = @{ Platform = 'macOS'; Rule = '(device.operatingSystemVersion -ge 27.0.0.0) and (device.operatingSystemVersion -lt 28.0.0.0)' }
            'macOS - macOS 26 Tahoe Devices'       = @{ Platform = 'macOS'; Rule = '(device.operatingSystemVersion -ge 26.0.0.0) and (device.operatingSystemVersion -lt 27.0.0.0)' }
            'macOS - macOS 15 Sequoia Devices'     = @{ Platform = 'macOS'; Rule = '(device.operatingSystemVersion -ge 15.0.0.0) and (device.operatingSystemVersion -lt 16.0.0.0)' }
            'macOS - macOS 14 Sonoma Devices'      = @{ Platform = 'macOS'; Rule = '(device.operatingSystemVersion -ge 14.0.0.0) and (device.operatingSystemVersion -lt 15.0.0.0)' }
        }

        $filters | Should -HaveCount 44
        foreach ($name in $expectedFilters.Keys) {
            $filter = $filters | Where-Object { $_.displayName -eq $name }
            $filter | Should -HaveCount 1
            $filter.platform | Should -Be $expectedFilters[$name].Platform
            $filter.rule | Should -Be $expectedFilters[$name].Rule
        }
    }

    It 'Should keep architecture device filters on documented cpu architecture rules' {
        $architectureTemplateFiles = @(
            Join-Path $script:DeviceFilterTemplatePath 'Windows-Architecture-Filters.json'
            Join-Path $script:DeviceFilterTemplatePath 'macOS-Architecture-Filters.json'
        )
        $filters = foreach ($templateFile in $architectureTemplateFiles) {
            $template = Get-Content -Path $templateFile -Raw | ConvertFrom-Json -Depth 20
            @($template.filters)
        }
        $expectedFilters = @{
            'Windows - x64 Devices'         = @{ Platform = 'windows10AndLater'; Rule = '(device.cpuArchitecture -eq "amd64")' }
            'Windows - ARM64 Devices'       = @{ Platform = 'windows10AndLater'; Rule = '(device.cpuArchitecture -eq "arm64")' }
            'Windows - x86 Devices'         = @{ Platform = 'windows10AndLater'; Rule = '(device.cpuArchitecture -eq "x86")' }
            'macOS - Apple Silicon Devices' = @{ Platform = 'macOS'; Rule = '(device.cpuArchitecture -eq "arm64")' }
            'macOS - Intel Devices'         = @{ Platform = 'macOS'; Rule = '(device.cpuArchitecture -eq "x64")' }
        }

        $filters | Should -HaveCount $expectedFilters.Count
        foreach ($filter in $filters) {
            $expectedFilters.ContainsKey([string]$filter.displayName) | Should -BeTrue -Because $filter.displayName
            $expected = $expectedFilters[[string]$filter.displayName]

            $filter.platform | Should -Be $expected.Platform
            $filter.rule | Should -Be $expected.Rule
        }
    }

    It 'Should include device trust type templates with service-specific values' {
        $groups = foreach ($templateFile in $script:DynamicGroupTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            @($template.groups)
        }
        $filters = foreach ($templateFile in $script:DeviceFilterTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 20
            @($template.filters)
        }
        $expectedGroups = @{
            'Intune - Entra Joined Devices'        = @{ Platform = 'Windows'; Rule = '(device.deviceTrustType -eq "AzureAD")' }
            'Intune - Hybrid Entra Joined Devices' = @{ Platform = 'Windows'; Rule = '(device.deviceTrustType -eq "ServerAD")' }
            'Intune - Entra Registered Devices'    = @{ Platform = 'Windows'; Rule = '(device.deviceTrustType -eq "Workplace")' }
        }
        $expectedFilters = @{
            'Windows - Entra Joined'            = @{ Platform = 'windows10AndLater'; Rule = '(device.deviceTrustType -eq "Azure AD joined")' }
            'Windows - Hybrid Entra Joined'     = @{ Platform = 'windows10AndLater'; Rule = '(device.deviceTrustType -eq "Hybrid Azure AD joined")' }
            'Windows - Entra Registered'        = @{ Platform = 'windows10AndLater'; Rule = '(device.deviceTrustType -eq "Azure AD registered")' }
            'Windows - Unknown Entra Join Type' = @{ Platform = 'windows10AndLater'; Rule = '(device.deviceTrustType -eq "Unknown")' }
        }

        foreach ($name in $expectedGroups.Keys) {
            $group = $groups | Where-Object { $_.displayName -eq $name }
            $group | Should -HaveCount 1
            $group.platform | Should -Be $expectedGroups[$name].Platform
            $group.membershipRule | Should -Be $expectedGroups[$name].Rule
        }

        foreach ($name in $expectedFilters.Keys) {
            $filter = $filters | Where-Object { $_.displayName -eq $name }
            $filter | Should -HaveCount 1
            $filter.platform | Should -Be $expectedFilters[$name].Platform
            $filter.rule | Should -Be $expectedFilters[$name].Rule
        }
    }

    It 'Should keep OpenIntune IntuneManagement and AppProtection templates routable by shared metadata' {
        $openIntuneTemplates = $script:OpenIntuneTemplates

        & $script:HydrationModule {
            param($TemplateFiles)

            $metadata = Get-BaselineImportMetadata -Kind 'OpenIntune'
            $templateFiles = $TemplateFiles | Where-Object {
                $normalizedDirectory = $_.DirectoryName -replace '\\', '/'
                $normalizedDirectory -match '/(IntuneManagement|AppProtection)(/|$)' -and
                $normalizedDirectory -notmatch '/NativeImport(/|$)'
            }

            $templateFiles.Count | Should -BeGreaterThan 0

            foreach ($templateFile in $templateFiles) {
                $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
                $metadata.ODataTypeToEndpoint.ContainsKey($template.'@odata.type') | Should -BeTrue -Because $templateFile.FullName
            }
        } $openIntuneTemplates
    }

    It 'Should warn that the script file association policy breaks user-context Intune PowerShell' {
        $templatePath = Join-Path $modulePath 'Templates/OpenIntuneBaseline/WINDOWS/IntuneManagement/SettingsCatalog/Win - OIB - SC - Device Security - D - Script File Associations - v4.0.json'
        $template = Get-Content -Path $templatePath -Raw | ConvertFrom-Json -Depth 20

        $template.description | Should -Match 'WARNING: Deploying will break running any PowerShell scripts from Intune in the User context'
        $template.description | Should -Match 'Amend policy if this functionality is required'
        $template.description | Should -Match 'OIBID:887CEFEC-6882-49E0-A237-91F8D02B2CAB'
    }

    It 'Should record the bundled OpenIntuneBaseline release catalog' {
        $releasesPath = Join-Path $modulePath 'Templates/OpenIntuneBaseline/releases.json'
        $releases = Get-Content -Path $releasesPath -Raw | ConvertFrom-Json -Depth 20
        $windows = @($releases.platforms | Where-Object { $_.id -eq 'windows' })
        $ios = @($releases.platforms | Where-Object { $_.id -eq 'ios' })

        $releases.manifestVersion | Should -Be '1.0'
        $windows | Should -HaveCount 1
        $windows[0].status | Should -Be 'available'
        $windows[0].releases[0].version | Should -Be '4.0.1'
        $windows[0].releases[0].tag | Should -Be 'windows-v4.0.1'
        $windows[0].releases[0].channel | Should -Be 'stable'

        $ios | Should -HaveCount 1
        $ios[0].status | Should -Be 'available'
        $ios[0].folder | Should -Be 'IOS'
        $ios[0].releases[0].version | Should -Be '1.0'
        $ios[0].releases[0].channel | Should -Be 'beta'
        $ios[0].releases[0].branch | Should -Be 'ios-v1.0-beta'
        $ios[0].releases[0].commit | Should -Be '1cca2509f5d50ae9fcaa651c0aaf27dd82b827cb'
        $ios[0].releases[0].prerelease | Should -BeTrue
    }

    It 'Should bundle all 9 OpenIntuneBaseline iOS v1.0 beta policies with pinned manifest and upstream license' {
        $iosRoot = Join-Path $modulePath 'Templates/OpenIntuneBaseline/IOS'
        $iosComplianceFiles = @(Get-ChildItem -LiteralPath (Join-Path $iosRoot 'IntuneManagement/CompliancePolicies') -Filter '*.json' -File)
        $iosSettingsFiles = @(Get-ChildItem -LiteralPath (Join-Path $iosRoot 'IntuneManagement/SettingsCatalog') -Filter '*.json' -File)
        $iosPolicyFiles = @($iosComplianceFiles + $iosSettingsFiles)

        $iosComplianceFiles | Should -HaveCount 1
        $iosSettingsFiles | Should -HaveCount 8
        $iosPolicyFiles | Should -HaveCount 9

        $manifestPath = Join-Path $iosRoot 'PolicyManifest.json'
        Test-Path -LiteralPath $manifestPath -PathType Leaf | Should -BeTrue
        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json -Depth 20
        $manifest.manifestVersion | Should -Be '1.0'
        $manifest.oibVersion | Should -Be '1.0'
        $manifest.channel | Should -Be 'beta'
        $manifest.platform | Should -Be 'iOS'
        $manifest.source.repository | Should -Be 'https://github.com/SkipToTheEndpoint/OpenIntuneBaseline'
        $manifest.source.branch | Should -Be 'ios-v1.0-beta'
        $manifest.source.commit | Should -Be '1cca2509f5d50ae9fcaa651c0aaf27dd82b827cb'
        $manifest.source.license | Should -Be 'GPL-3.0-or-later'
        $manifest.policies | Should -HaveCount 9

        $manifestNames = @($manifest.policies | ForEach-Object { [string]$_.name } | Sort-Object)
        $fileNames = @($iosPolicyFiles | ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_.Name) } | Sort-Object)
        $manifestNames | Should -Be $fileNames

        $licensePath = Join-Path $iosRoot 'LICENSE.txt'
        Test-Path -LiteralPath $licensePath -PathType Leaf | Should -BeTrue
        $licenseText = Get-Content -LiteralPath $licensePath -Raw
        $licenseText | Should -Match 'GNU GENERAL PUBLIC LICENSE'
        $licenseText | Should -Match 'Version 3, 29 June 2007'

        & $script:HydrationModule {
            param($Files)

            $metadata = Get-BaselineImportMetadata -Kind 'OpenIntune'
            foreach ($file in $Files) {
                $policy = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
                $endpoint = $metadata.ODataTypeToEndpoint[$policy.'@odata.type']
                $endpoint | Should -BeIn @('deviceManagement/configurationPolicies', 'deviceManagement/deviceCompliancePolicies') -Because $file.Name

                $baseName = if ($policy.displayName) { [string]$policy.displayName } else { [System.IO.Path]::GetFileNameWithoutExtension($file.Name) }
                $payload = ConvertTo-HydrationBaselinePayload -PolicyContent $policy -DisplayName "[IHD] $baseName" -Endpoint $endpoint
                $payloadJson = $payload | ConvertTo-Json -Depth 100 -Compress

                $payload.description | Should -Match 'Imported by Intune Hydration Kit' -Because $file.Name
                $payload.roleScopeTagIds | Should -Be @('0') -Because $file.Name
                $payloadJson | Should -Not -Match '@odata\.(associationLink|navigationLink|editLink|context)' -Because $file.Name
                $payloadJson | Should -Not -Match '"settingDefinitions"' -Because $file.Name
            }
        } $iosPolicyFiles
    }

    It 'Should bundle the pinned OpenIntuneBaseline macOS v2.0-beta release' {
        $releasesPath = Join-Path $modulePath 'Templates/OpenIntuneBaseline/releases.json'
        $releases = Get-Content -Path $releasesPath -Raw | ConvertFrom-Json -Depth 20
        $macBeta = @(($releases.platforms | Where-Object { $_.id -eq 'macos' }).releases | Where-Object { $_.version -eq '2.0' })

        $macBeta | Should -HaveCount 1
        $macBeta[0].branch | Should -Be 'macos-v2.0-beta'
        $macBeta[0].commit | Should -Be '2825a66e6936db8689596bd90596654d381ebe8c'

        $macRoot = Join-Path $modulePath 'Templates/OpenIntuneBaseline/MACOS/IntuneManagement'
        $settingsCatalog = @(Get-ChildItem -Path (Join-Path $macRoot 'SettingsCatalog') -Filter '*.json' -File)
        $compliance = @(Get-ChildItem -Path (Join-Path $macRoot 'CompliancePolicies') -Filter '*.json' -File)

        $settingsCatalog | Should -HaveCount 16
        $compliance | Should -HaveCount 3
        @($settingsCatalog | Where-Object { $_.BaseName -notlike 'MacOS - OIB - SC - * - v2.0' }) | Should -BeNullOrEmpty

        foreach ($templateFile in $settingsCatalog) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
            $template.name | Should -Be $templateFile.BaseName
            $template.platforms | Should -Be 'macOS'
        }

        foreach ($templateFile in $compliance) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
            $template.displayName | Should -Be $templateFile.BaseName
            $template.'@odata.type' | Should -Be '#microsoft.graph.macOSCompliancePolicy'
        }
    }

    It 'Should keep CIS templates routable by shared metadata or importer fallback rules' {
        $cisTemplates = $script:CisTemplates

        & $script:HydrationModule {
            param($TemplateFiles)

            $metadata = Get-BaselineImportMetadata -Kind 'CIS'

            foreach ($templateFile in $TemplateFiles) {
                $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
                $endpoint = $null

                if ($template.'@odata.type' -and $metadata.ODataTypeToEndpoint.ContainsKey($template.'@odata.type')) {
                    $endpoint = $metadata.ODataTypeToEndpoint[$template.'@odata.type']
                } elseif ($template.'@odata.context') {
                    foreach ($contextFragment in $metadata.ODataContextToEndpoint.Keys) {
                        if ($template.'@odata.context' -like "*$contextFragment*") {
                            $endpoint = $metadata.ODataContextToEndpoint[$contextFragment]
                            break
                        }
                    }
                } elseif ($template.PSObject.Properties['settings'] -and $template.PSObject.Properties['platforms'] -and $template.PSObject.Properties['technologies']) {
                    $endpoint = 'deviceManagement/configurationPolicies'
                }

                $endpoint | Should -Not -BeNullOrEmpty -Because $templateFile.FullName
            }
        } $cisTemplates
    }

    It 'Should not carry the web app''s removed Unsupported policy type skip' {
        # The web app removed its dead CIS "case Unsupported" branch. Unroutable templates here skip with "Unsupported @odata.type".
        $sourceFiles = @(
            Get-ChildItem -Path (Join-Path $modulePath '*') -Include '*.ps1', '*.psm1' -File
            foreach ($folder in 'Public', 'Private', 'scripts') {
                Get-ChildItem -Path (Join-Path $modulePath $folder) -Include '*.ps1', '*.psm1' -File -Recurse
            }
        )

        $sourceFiles.Count | Should -BeGreaterThan 0
        $offenders = @($sourceFiles | Select-String -Pattern 'Unsupported policy type' -SimpleMatch | ForEach-Object { "$($_.Path):$($_.LineNumber)" })
        $offenders | Should -BeNullOrEmpty
    }

    It 'Should sanitize real templates that include invalid Graph navigation metadata' {
        $vsCodeTemplates = Get-ChildItem -Path (Join-Path $modulePath 'Templates/CISBaselines/4.0 - CIS Benchmarks/CIS - Visual Studio Code') -Filter '*.json' -File
        $templateFiles = @(
            $vsCodeTemplates
            (Get-Item -Path (Join-Path $modulePath 'Templates/OpenIntuneBaseline/WINDOWS/IntuneManagement/SettingsCatalog/Win - OIB - ES - Encryption - D - BitLocker (OS Disk) - v3.7.json'))
            (Get-Item -Path (Join-Path $modulePath 'Templates/OpenIntuneBaseline/WINDOWS/IntuneManagement/UpdatePolicies/Win - OIB - WUfB - Ring 1 - Pilot - v3.0.json'))
            (Get-Item -Path (Join-Path $modulePath 'Templates/CISBaselines/8.0 - Windows 11 Benchmarks/Intune Modern Workplace Windows 11/Baseline - Configure Outlook profile .json'))
        )

        & $script:HydrationModule {
            param($TemplateFiles)

            function Test-ContainsInvalidGraphMetadata {
                param(
                    [object]$Node
                )

                if ($null -eq $Node -or $Node -is [string]) {
                    return $false
                }

                if ($Node -is [System.Collections.IDictionary]) {
                    foreach ($dictionaryKey in $Node.Keys) {
                        if ($dictionaryKey -match '@odata\.(associationLink|navigationLink)' -or $dictionaryKey -eq 'settingDefinitions') {
                            return $true
                        }

                        if (Test-ContainsInvalidGraphMetadata -Node $Node[$dictionaryKey]) {
                            return $true
                        }
                    }

                    return $false
                }

                if ($Node -is [System.Collections.IEnumerable]) {
                    foreach ($item in $Node) {
                        if (Test-ContainsInvalidGraphMetadata -Node $item) {
                            return $true
                        }
                    }
                }

                if ($Node.PSObject -and $Node.PSObject.Properties) {
                    foreach ($property in $Node.PSObject.Properties | Where-Object { $_.MemberType -eq 'NoteProperty' }) {
                        if ($property.Name -match '@odata\.(associationLink|navigationLink)' -or $property.Name -eq 'settingDefinitions') {
                            return $true
                        }

                        if (Test-ContainsInvalidGraphMetadata -Node $property.Value) {
                            return $true
                        }
                    }
                }

                return $false
            }

            foreach ($templateFile in $TemplateFiles) {
                $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
                Test-ContainsInvalidGraphMetadata -Node $template | Should -BeTrue -Because $templateFile.FullName

                $cleanTemplate = Copy-DeepObject -InputObject $template

                Remove-ReadOnlyGraphProperties -InputObject $cleanTemplate -AdditionalProperties @(
                    'supportsScopeTags',
                    'deviceManagementApplicabilityRuleOsEdition',
                    'deviceManagementApplicabilityRuleOsVersion',
                    'deviceManagementApplicabilityRuleDeviceMode',
                    '@odata.id',
                    '@odata.editLink',
                    'creationSource',
                    'settingCount',
                    'priorityMetaData',
                    'assignments',
                    'settingDefinitions',
                    'isAssigned'
                )

                Test-ContainsInvalidGraphMetadata -Node $cleanTemplate | Should -BeFalse -Because $templateFile.FullName
            }
        } $templateFiles
    }

    It 'Should keep bundled WinGet app templates internally consistent' {
        $script:WinGetAppTemplates.Count | Should -Be 29

        $templateIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($templateFile in $script:WinGetAppTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100

            $template.'$schema' | Should -Be '../Schemas/winGetAppTemplate.schema.json' -Because $templateFile.FullName
            $template.schemaVersion | Should -Be '1.0.0' -Because $templateFile.FullName
            $template.templateId | Should -Match '^[a-z0-9]+(?:-[a-z0-9]+)*$' -Because $templateFile.FullName
            $template.packageIdentifier | Should -Not -BeNullOrEmpty -Because $templateFile.FullName
            $template.package.match.packageIdentifier | Should -Be $template.packageIdentifier -Because $templateFile.FullName
            $template.install.command | Should -Match '(^|\s)--silent(\s|$)' -Because $templateFile.FullName
            $template.resolvedPackage.selectedInstaller.Scope | Should -Be $template.package.match.scope -Because $templateFile.FullName
            if ([string]$template.package.match.scope -eq 'user') {
                $template.install.experience | Should -Be 'user' -Because $templateFile.FullName
                $template.install.command | Should -Match '(^|\s)--scope user(\s|$)' -Because $templateFile.FullName
                $template.uninstall.command | Should -Match '(^|\s)--scope user(\s|$)' -Because $templateFile.FullName
            } else {
                $template.install.experience | Should -Be 'system' -Because $templateFile.FullName
                $template.install.command | Should -Match '(^|\s)--scope machine(\s|$)' -Because $templateFile.FullName
                $template.uninstall.command | Should -Match '(^|\s)--scope machine(\s|$)' -Because $templateFile.FullName
            }
            $template.resolvedPackage.selectedInstaller | Should -Not -BeNullOrEmpty -Because $templateFile.FullName
            $template.resolvedPackage.manifestSource.repository | Should -Be 'microsoft/winget-pkgs' -Because $templateFile.FullName
            $template.icon.sourceType | Should -Be 'file' -Because $templateFile.FullName
            if ($null -ne $template.resolvedPackage.selectedInstaller.InstallerLocale) {
                [string]::IsNullOrWhiteSpace($template.resolvedPackage.selectedInstaller.InstallerLocale) | Should -BeFalse -Because $templateFile.FullName
            }

            $templateIds.Add([string]$template.templateId) | Should -BeTrue -Because "Template IDs must be unique: $($template.templateId)"

            $iconPath = Join-Path -Path $templateFile.DirectoryName -ChildPath $template.icon.fileName
            Test-Path -Path $iconPath -PathType Leaf | Should -BeTrue -Because $templateFile.FullName

            $iconBytes = [System.IO.File]::ReadAllBytes($iconPath)
            $iconBytes[0..7] | Should -Be @(137, 80, 78, 71, 13, 10, 26, 10) -Because $templateFile.FullName
        }
    }

    It 'Should keep bundled WinGet presets aligned to existing app templates' {
        $script:WinGetPresetTemplates.Count | Should -BeGreaterThan 0
        $templateIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($templateFile in $script:WinGetAppTemplates) {
            $template = Get-Content -Path $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100
            $null = $templateIds.Add([string]$template.templateId)
        }

        foreach ($presetFile in $script:WinGetPresetTemplates) {
            $preset = Get-Content -Path $presetFile.FullName -Raw | ConvertFrom-Json -Depth 100

            $preset.'$schema' | Should -Be '../Schemas/winGetAppPreset.schema.json' -Because $presetFile.FullName
            $preset.schemaVersion | Should -Be '1.0.0' -Because $presetFile.FullName
            $preset.selectionCriteria.candidateSource.Contains('Winget') | Should -BeFalse -Because $presetFile.FullName
            $preset.appIds.Count | Should -BeGreaterThan 0 -Because $presetFile.FullName

            foreach ($appId in $preset.appIds) {
                $templateIds.Contains([string]$appId) | Should -BeTrue -Because "$presetFile references $appId"
            }
        }
    }

    It 'Should keep bundled WinGet schemas as valid JSON' {
        $script:WinGetSchemaTemplates.Count | Should -Be 2

        foreach ($schemaFile in $script:WinGetSchemaTemplates) {
            {
                $null = Get-Content -Path $schemaFile.FullName -Raw | ConvertFrom-Json -Depth 100
            } | Should -Not -Throw
        }
    }

    It 'Should require runtime-critical fields in the WinGet app schema' {
        $schemaFile = Join-Path $script:WinGetRoot 'Schemas/winGetAppTemplate.schema.json'
        $schema = Get-Content -Path $schemaFile -Raw | ConvertFrom-Json -Depth 100

        $schema.required | Should -Contain 'resolvedPackage'

        $fileIconRule = $schema.properties.icon.allOf | Where-Object {
            $_.if.properties.sourceType.const -eq 'file'
        } | Select-Object -First 1

        $fileIconRule | Should -Not -BeNullOrEmpty
        $fileIconRule.then.required | Should -Contain 'fileName'
        $fileIconRule.then.properties.fileName.type | Should -Be 'string'
        $fileIconRule.then.properties.fileName.minLength | Should -Be 1
    }

    It 'Should keep Windows Custom Compliance manufacturer-agnostic with valid PowerShell detection script' {
        $customPath = Join-Path $modulePath 'Templates/Compliance/Windows-Custom-Compliance.json'
        $template = Get-Content -LiteralPath $customPath -Raw | ConvertFrom-Json -Depth 100
        $rules = @($template.deviceCompliancePolicyScriptDefinition.rules.Rules)
        $rules.Count | Should -BeGreaterThan 0

        # Do not restrict baseline custom compliance to a single hardware vendor or placeholder URL
        @($rules | Where-Object { $_.SettingName -eq 'Manufacturer' -or $_.Operand -match '(?i)dell' }) | Should -BeNullOrEmpty
        @($rules | Where-Object { $_.MoreInfoUrl -match '(?i)google\.com' }) | Should -BeNullOrEmpty

        # Decode and parse the embedded detection script
        $b64 = [string]$template.deviceCompliancePolicyScriptDefinition.detectionScriptContentBase64
        $scriptText = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64))
        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$tokens, [ref]$parseErrors)
        @($parseErrors) | Should -BeNullOrEmpty

        foreach ($rule in $rules) {
            $scriptText | Should -Match ([regex]::Escape([string]$rule.SettingName))
        }
    }

    It 'Should keep macOS Custom Compliance hardware-agnostic with valid Bash discovery script and rules' {
        $customPath = Join-Path $modulePath 'Templates/Compliance/macOS-Custom-Compliance.json'
        Test-Path -LiteralPath $customPath -PathType Leaf | Should -BeTrue
        $template = Get-Content -LiteralPath $customPath -Raw | ConvertFrom-Json -Depth 100

        [string]$template.'@odata.type' | Should -BeExactly '#microsoft.graph.macOSCompliancePolicy'
        [string]$template.displayName | Should -BeExactly 'macOS Custom Compliance'
        @($template.roleScopeTagIds) | Should -Be @('0')
        [string]$template.deviceCompliancePolicyScript.deviceComplianceScriptId | Should -BeExactly 'REPLACE_SCRIPT_ID'
        [string]$template.deviceCompliancePolicyScript.rulesContent | Should -BeExactly 'REPLACE_RULES_BASE64'

        $definition = $template.deviceCompliancePolicyScriptDefinition
        [string]$definition.displayName | Should -BeExactly 'macOS Custom Compliance Script'
        [string]$definition.platform | Should -BeExactly 'macOS'
        [string]$definition.runAsAccount | Should -BeExactly 'system'
        $definition.runAs32Bit | Should -BeFalse
        $definition.enforceSignatureCheck | Should -BeFalse

        $rules = @($definition.rules.Rules)
        $rules.Count | Should -BeGreaterThan 0
        @($rules | Where-Object { $_.MoreInfoUrl -match '(?i)(google\.com|bing\.com|example\.com)' }) | Should -BeNullOrEmpty

        $validOperators = @('IsEquals', 'NotEquals', 'GreaterThan', 'GreaterEquals', 'LessThan', 'LessEquals')
        $validDataTypes = @('Boolean', 'Int64', 'Double', 'String', 'DateTime', 'Version')
        foreach ($rule in $rules) {
            [string]$rule.Operator | Should -BeIn $validOperators -Because $rule.SettingName
            [string]$rule.DataType | Should -BeIn $validDataTypes -Because $rule.SettingName
            [string]$rule.MoreInfoUrl | Should -BeLike 'https://*' -Because $rule.SettingName
            $enUs = @($rule.RemediationStrings | Where-Object { $_.Language -eq 'en_US' })
            $enUs | Should -HaveCount 1 -Because $rule.SettingName
            [string]::IsNullOrWhiteSpace([string]$enUs[0].Title) | Should -BeFalse -Because $rule.SettingName
            [string]::IsNullOrWhiteSpace([string]$enUs[0].Description) | Should -BeFalse -Because $rule.SettingName
        }

        # Decode and validate the embedded Bash discovery script (UTF-8 without BOM, LF endings, valid shebang)
        $scriptBytes = [System.Convert]::FromBase64String([string]$definition.detectionScriptContentBase64)
        $hasUtf8Bom = $scriptBytes.Length -ge 3 -and $scriptBytes[0] -eq 0xEF -and $scriptBytes[1] -eq 0xBB -and $scriptBytes[2] -eq 0xBF
        $hasUtf8Bom | Should -BeFalse
        $scriptText = [System.Text.Encoding]::UTF8.GetString($scriptBytes)
        $scriptText | Should -Not -Match "`r`n"
        $scriptText | Should -Match '^#!/bin/bash\n'

        foreach ($rule in $rules) {
            $scriptText | Should -Match ([regex]::Escape([string]$rule.SettingName))
        }

        if (($IsMacOS -or $IsLinux) -and (Get-Command bash -ErrorAction SilentlyContinue)) {
            $tempScriptPath = Join-Path $TestDrive 'macos-custom-compliance.sh'
            [System.IO.File]::WriteAllBytes($tempScriptPath, $scriptBytes)
            $null = & bash -n $tempScriptPath 2>&1
            $LASTEXITCODE | Should -Be 0
        }
    }

    It 'Should include compliance warning notification templates matching the notification schema' {
        $notifRoot = Join-Path $modulePath 'Templates/Notifications'
        $notifFiles = @(Get-ChildItem -LiteralPath $notifRoot -Filter '*.json' -File | Sort-Object Name)
        $expectedTemplates = [ordered]@{
            'Final-Warning.json'  = @{ DisplayName = 'Final Alert'; Subject = 'Final Warning' }
            'First-Warning.json'  = @{ DisplayName = 'First Alert'; Subject = 'First Warning' }
            'Second-Warning.json' = @{ DisplayName = 'Second Alert'; Subject = 'Second Warning' }
        }

        $notifFiles.Name | Should -Be @($expectedTemplates.Keys)

        foreach ($file in $notifFiles) {
            $expected = $expectedTemplates[$file.Name]
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 20

            [string]$json.displayName | Should -BeExactly $expected.DisplayName -Because $file.Name
            [string]$json.brandingOptions | Should -BeExactly 'includeCompanyLogo,includeCompanyName,includeContactInformation' -Because $file.Name
            @($json.roleScopeTagIds) | Should -Be @('0') -Because $file.Name

            $messages = @($json.localizedMessages)
            $messages | Should -HaveCount 1 -Because $file.Name
            $messages[0].isDefault | Should -BeTrue -Because $file.Name
            [string]$messages[0].locale | Should -BeExactly 'en-US' -Because $file.Name
            [string]$messages[0].subject | Should -BeExactly $expected.Subject -Because $file.Name
            [string]::IsNullOrWhiteSpace([string]$messages[0].messageTemplate) | Should -BeFalse -Because $file.Name
        }
    }
}

Describe 'Bundled template @odata.bind contract' {
    BeforeAll {
        $script:TemplatesRoot = (Resolve-Path (Join-Path $modulePath 'Templates')).Path
        $script:CisRoot = Join-Path $script:TemplatesRoot 'CISBaselines'
        $script:CommercialGraphPrefix = 'https://graph.microsoft.com/'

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

        $script:BindTemplates = foreach ($templateFile in (Get-ChildItem -LiteralPath $script:TemplatesRoot -Filter '*.json' -File -Recurse)) {
            $template = Get-Content -LiteralPath $templateFile.FullName -Raw | ConvertFrom-Json -Depth 100 -AsHashtable
            $binds = @(Get-TestODataBindValue -Node $template)
            if ($binds.Count -gt 0) {
                [PSCustomObject]@{ File = $templateFile; Binds = $binds }
            }
        }
    }

    It 'Should write every @odata.bind as a relative reference or with the commercial Graph host the importer rewrites' {
        $offenders = foreach ($bindTemplate in $script:BindTemplates) {
            foreach ($bind in $bindTemplate.Binds) {
                $isRelative = $bind -is [string] -and $bind -notmatch '^([A-Za-z][A-Za-z0-9+.\-]*:|//)'
                $isCommercial = $bind -is [string] -and $bind.StartsWith($script:CommercialGraphPrefix, [System.StringComparison]::Ordinal)
                if (-not $isRelative -and -not $isCommercial) {
                    "$($bindTemplate.File.FullName): $bind"
                }
            }
        }

        @($offenders) | Should -BeNullOrEmpty
    }

    It 'Should keep absolute @odata.bind references in CIS baseline templates, the only importer that rewrites them' {
        $offenders = foreach ($bindTemplate in $script:BindTemplates) {
            $isUnderCis = $bindTemplate.File.FullName.StartsWith($script:CisRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::Ordinal)
            if (-not $isUnderCis -and @($bindTemplate.Binds | Where-Object { $_ -is [string] -and $_ -match '^[A-Za-z][A-Za-z0-9+.\-]*:' }).Count -gt 0) {
                $bindTemplate.File.FullName
            }
        }

        @($offenders) | Should -BeNullOrEmpty
    }

    It 'Should send no commercial Graph host in any CIS @odata.bind when importing into USGov' {
        $cisBindTemplates = @($script:BindTemplates | Where-Object { $_.File.FullName.StartsWith($script:CisRoot, [System.StringComparison]::Ordinal) })
        $scannedBinds = @($cisBindTemplates | ForEach-Object { $_.Binds })
        $commercialBindCount = @($scannedBinds | Where-Object { $_ -is [string] -and $_.StartsWith($script:CommercialGraphPrefix, [System.StringComparison]::Ordinal) }).Count
        $commercialBindCount | Should -BeGreaterThan 0

        $sweepRoot = Join-Path $TestDrive 'CISBindSweep'
        foreach ($bindTemplate in $cisBindTemplates) {
            $destination = Join-Path $sweepRoot ([System.IO.Path]::GetRelativePath($script:CisRoot, $bindTemplate.File.FullName))
            New-Item -Path (Split-Path -Parent $destination) -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath $bindTemplate.File.FullName -Destination $destination
        }

        $script:PostedItems = [System.Collections.Generic.List[object]]::new()
        Mock Get-MgContext { [PSCustomObject]@{ Environment = 'USGov' } } -ModuleName IntuneHydrationKit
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

        $sweepResults = @(Import-CISBaseline -BaselinePath $sweepRoot -TenantId '00000000-0000-0000-0000-000000000001')
        $skippedPlaceholderTemplates = @($sweepResults | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -like 'Requires customization:*' })

        $templatesToPost = @($cisBindTemplates | Where-Object {
                $content = (Get-Content -LiteralPath $_.File.FullName -Raw).Replace('%OrganizationId%', '00000000-0000-0000-0000-000000000001', [System.StringComparison]::OrdinalIgnoreCase) | ConvertFrom-Json -Depth 100
                @(& (Get-Module IntuneHydrationKit) { param($Policy) Get-HydrationTemplatePlaceholder -PolicyContent $Policy } $content).Count -eq 0
            })
        $templatesToPost.Count | Should -BeGreaterThan 0
        $script:PostedItems.Count | Should -Be $templatesToPost.Count
        $skippedPlaceholderTemplates.Count | Should -Be ($cisBindTemplates.Count - $templatesToPost.Count)
        $sentBinds = @($script:PostedItems | ForEach-Object { Get-TestODataBindValue -Node ($_.BodyJson | ConvertFrom-Json -Depth 100 -AsHashtable) })
        @($sentBinds | Where-Object { $_ -match 'graph\.microsoft\.com' }) | Should -BeNullOrEmpty
        $sentBinds.Count | Should -Be @($templatesToPost | ForEach-Object { $_.Binds }).Count
        @($sentBinds | Where-Object { $_ -like 'https://graph.microsoft.us/*' }).Count | Should -Be $sentBinds.Count
    }

    It 'Should use %OrganizationId% (not raw YOURTENANTID tokens) for CIS tenant-ID placeholders and guard remaining placeholders' {
        $rawTenantTokenOffenders = foreach ($templateFile in $script:CisTemplates) {
            $raw = (Get-Content -LiteralPath $templateFile.FullName -Raw).TrimStart([char]0xFEFF)
            if ($raw -match '(?i)(YOURTENANTID|YourOwnTenantID)') {
                $templateFile.FullName
            }
        }
        @($rawTenantTokenOffenders) | Should -BeNullOrEmpty

        $remainingPlaceholderTemplates = & $script:HydrationModule {
            param($TemplateFiles)
            foreach ($templateFile in $TemplateFiles) {
                $raw = (Get-Content -LiteralPath $templateFile.FullName -Raw).TrimStart([char]0xFEFF)
                $substituted = $raw.Replace('%OrganizationId%', '00000000-0000-0000-0000-000000000001', [System.StringComparison]::OrdinalIgnoreCase)
                $parsed = $substituted | ConvertFrom-Json -Depth 100
                $placeholders = @(Get-HydrationTemplatePlaceholder -PolicyContent $parsed)
                if ($placeholders.Count -gt 0) {
                    $templateFile.Name
                }
            }
        } $script:CisTemplates

        # Known CIS templates requiring org-specific customization (logon banner, Wi-Fi recovery, domains, extension IDs, etc.)
        @($remainingPlaceholderTemplates).Count | Should -Be 28
    }

    It 'Should keep bundled CIS baseline template names unique' {
        $seen = @{}
        $duplicates = [System.Collections.Generic.List[string]]::new()

        foreach ($templateFile in $script:CisTemplates) {
            $raw = (Get-Content -LiteralPath $templateFile.FullName -Raw).TrimStart([char]0xFEFF)
            $parsed = $raw | ConvertFrom-Json -Depth 100
            $name = if ($parsed.displayName) { [string]$parsed.displayName } elseif ($parsed.name) { [string]$parsed.name } else { [System.IO.Path]::GetFileNameWithoutExtension($templateFile.Name) }
            $key = $name.Trim().ToLowerInvariant()
            if ($seen.ContainsKey($key)) {
                $duplicates.Add("$name ($($seen[$key]) <-> $($templateFile.FullName))")
            } else {
                $seen[$key] = $templateFile.FullName
            }
        }

        @($duplicates) | Should -BeNullOrEmpty
    }

    It 'Should keep bundled Compliance, AppProtection, Notification, Enrollment, ConditionalAccess, StaticGroup, and legacy MobileApp templates valid and unique' {
        $templatesRoot = Join-Path $modulePath 'Templates'

        # Compliance policies
        $complianceFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'Compliance') -Filter '*.json' -File)
        $complianceFiles.Count | Should -BeGreaterThan 0
        $complianceNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $complianceFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            $name = if ($json.displayName) { [string]$json.displayName } else { [string]$json.name }
            [string]::IsNullOrWhiteSpace($name) | Should -BeFalse -Because $file.FullName
            $complianceNames.Add($name) | Should -BeTrue -Because "Duplicate compliance template name: $name"
            if ($json.PSObject.Properties['roleScopeTagIds']) {
                @($json.roleScopeTagIds | Where-Object { [string]$_ -ne '0' }) | Should -BeNullOrEmpty -Because $file.FullName
            }
        }

        # AppProtection policies
        $mamFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'AppProtection') -Filter '*.json' -File)
        $mamFiles.Count | Should -BeGreaterThan 0
        $mamNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $validMamTypes = @('#microsoft.graph.androidManagedAppProtection', '#microsoft.graph.iosManagedAppProtection')
        foreach ($file in $mamFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            [string]::IsNullOrWhiteSpace([string]$json.displayName) | Should -BeFalse -Because $file.FullName
            [string]$json.'@odata.type' | Should -BeIn $validMamTypes -Because $file.FullName
            $mamNames.Add([string]$json.displayName) | Should -BeTrue -Because "Duplicate AppProtection template name: $($json.displayName)"
        }

        # Notification templates
        $notifFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'Notifications') -Filter '*.json' -File)
        $notifFiles.Count | Should -BeGreaterThan 0
        $notifNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $notifFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            [string]::IsNullOrWhiteSpace([string]$json.displayName) | Should -BeFalse -Because $file.FullName
            [string]::IsNullOrWhiteSpace([string]$json.brandingOptions) | Should -BeFalse -Because $file.FullName
            if ($json.PSObject.Properties['roleScopeTagIds']) {
                @($json.roleScopeTagIds | Where-Object { [string]$_ -ne '0' }) | Should -BeNullOrEmpty -Because $file.FullName
            }
            @($json.localizedMessages).Count | Should -BeGreaterThan 0 -Because $file.FullName
            @($json.localizedMessages | Where-Object { $_.isDefault -eq $true }).Count | Should -BeGreaterThan 0 -Because $file.FullName
            foreach ($msg in @($json.localizedMessages)) {
                [string]::IsNullOrWhiteSpace([string]$msg.locale) | Should -BeFalse -Because $file.FullName
                [string]::IsNullOrWhiteSpace([string]$msg.subject) | Should -BeFalse -Because $file.FullName
                [string]::IsNullOrWhiteSpace([string]$msg.messageTemplate) | Should -BeFalse -Because $file.FullName
            }
            $notifNames.Add([string]$json.displayName) | Should -BeTrue -Because "Duplicate Notification template name: $($json.displayName)"
        }

        # Enrollment profiles
        $enrollmentFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'Enrollment') -Filter '*.json' -File)
        $enrollmentFiles.Count | Should -BeGreaterThan 0
        $enrollmentNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $enrollmentFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            $name = if ($json.displayName) { [string]$json.displayName } else { [string]$json.name }
            [string]::IsNullOrWhiteSpace($name) | Should -BeFalse -Because $file.FullName
            $enrollmentNames.Add($name) | Should -BeTrue -Because "Duplicate Enrollment template name: $name"
        }

        # Apple ADE enrollment profiles (iOS/iPadOS and macOS) - resolved against ABM token at runtime
        $expectedAdeTemplates = [ordered]@{
            'iOS-ADE-Enrollment-Profile.json'   = '#microsoft.graph.depIOSEnrollmentProfile'
            'macOS-ADE-Enrollment-Profile.json' = '#microsoft.graph.depMacOSEnrollmentProfile'
        }
        foreach ($fileName in $expectedAdeTemplates.Keys) {
            $adePath = Join-Path $templatesRoot "Enrollment/$fileName"
            Test-Path -LiteralPath $adePath -PathType Leaf | Should -BeTrue -Because $fileName
            $ade = Get-Content -LiteralPath $adePath -Raw | ConvertFrom-Json -Depth 20

            [string]$ade.'@odata.type' | Should -BeExactly $expectedAdeTemplates[$fileName] -Because $fileName
            [string]::IsNullOrWhiteSpace([string]$ade.displayName) | Should -BeFalse -Because $fileName
            [string]::IsNullOrWhiteSpace([string]$ade.description) | Should -BeFalse -Because $fileName
            $ade.isDefault | Should -BeFalse -Because "$fileName should not override an existing tenant default ADE profile"
            $ade.isMandatory | Should -BeTrue -Because $fileName
            $ade.supervisedModeEnabled | Should -BeTrue -Because $fileName
            $ade.profileRemovalDisabled | Should -BeTrue -Because $fileName
            $ade.requiresUserAuthentication | Should -BeTrue -Because $fileName
            $ade.configurationWebUrl | Should -BeTrue -Because "$fileName should use Setup Assistant with modern authentication"
            $ade.enableAuthenticationViaCompanyPortal | Should -BeFalse -Because $fileName

            # Must not embed ABM tokens, VPP tokens, or hardcoded local admin credentials
            foreach ($forbiddenProp in 'id', 'depOnboardingSettingId', 'companyPortalVppTokenId', 'adminAccountPassword') {
                $ade.PSObject.Properties[$forbiddenProp] | Should -BeNullOrEmpty -Because "$fileName must not hardcode $forbiddenProp"
            }

            $skipKeys = @($ade.enabledSkipKeys)
            $skipKeys.Count | Should -BeGreaterThan 0 -Because $fileName
            @($skipKeys | Select-Object -Unique).Count | Should -Be $skipKeys.Count -Because "$fileName enabledSkipKeys must not contain duplicates"

            $adePlaceholders = @(& $script:HydrationModule { param($Policy) Get-HydrationTemplatePlaceholder -PolicyContent $Policy } $ade)
            $adePlaceholders | Should -BeNullOrEmpty -Because "$fileName must not ship unfilled placeholders"

            if ($fileName -eq 'iOS-ADE-Enrollment-Profile.json') {
                [string]$ade.iTunesPairingMode | Should -BeExactly 'disallow'
                $ade.enableSharedIPad | Should -BeFalse
            } else {
                # Without a provisioned local admin password, Apple MDM requires primary account creation to stay enabled and admin-capable
                $ade.skipPrimarySetupAccountCreation | Should -BeFalse
                $ade.setPrimarySetupAccountAsRegularUser | Should -BeFalse
                $ade.usePlatformSSODuringSetupAssistant | Should -BeFalse -Because 'configurationWebUrl and usePlatformSSODuringSetupAssistant are mutually exclusive'
            }
        }

        # Conditional Access starter pack - NEVER enabled in bundled templates
        $caFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'ConditionalAccess') -Filter '*.json' -File)
        $caFiles.Count | Should -BeGreaterThan 0
        $caNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $caFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            $caName = if ($json.PSObject.Properties['displayName'] -and -not [string]::IsNullOrWhiteSpace([string]$json.displayName)) {
                [string]$json.displayName
            } else {
                [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
            }
            [string]::IsNullOrWhiteSpace($caName) | Should -BeFalse -Because $file.FullName
            $json.conditions | Should -Not -BeNullOrEmpty -Because $file.FullName
            if ($json.PSObject.Properties['state'] -and -not [string]::IsNullOrWhiteSpace([string]$json.state)) {
                [string]$json.state | Should -Be 'disabled' -Because "CA template '$($file.Name)' must never ship enabled"
            }
            $caNames.Add($caName) | Should -BeTrue -Because "Duplicate Conditional Access template name: $caName"
        }

        # Static groups
        $staticGroupFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'StaticGroups') -Filter '*.json' -File)
        $staticGroupFiles.Count | Should -BeGreaterThan 0
        $staticGroupNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $hasDevicePrepOwner = $false
        foreach ($file in $staticGroupFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 20
            @($json.groups).Count | Should -BeGreaterThan 0 -Because $file.FullName
            foreach ($group in @($json.groups)) {
                [string]::IsNullOrWhiteSpace([string]$group.displayName) | Should -BeFalse -Because $file.FullName
                [string]::IsNullOrWhiteSpace([string]$group.description) | Should -BeFalse -Because $file.FullName
                $staticGroupNames.Add([string]$group.displayName) | Should -BeTrue -Because "Duplicate StaticGroup name: $($group.displayName)"
                if ([string]$group.displayName -eq 'Windows Autopilot device preparation' -and $group.requiresServicePrincipalOwner -eq $true) {
                    $hasDevicePrepOwner = $true
                }
            }
        }
        $hasDevicePrepOwner | Should -BeTrue

        # Legacy MobileApps (excluding WinGet catalog which has its own contract test above)
        $legacyMobileApps = @(
            Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'MobileApps') -Filter '*.json' -File -Recurse |
                Where-Object { ($_.FullName -replace '\\', '/') -notmatch '/WinGet/' }
        )
        $legacyMobileApps.Count | Should -BeGreaterThan 0
        foreach ($file in $legacyMobileApps) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            [string]::IsNullOrWhiteSpace([string]$json.displayName) | Should -BeFalse -Because $file.FullName
            [string]::IsNullOrWhiteSpace([string]$json.'@odata.type') | Should -BeFalse -Because $file.FullName
        }

        # Windows Remediations starter pack
        $remediationFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'Remediations') -Filter '*.json' -File -Recurse | Sort-Object FullName)
        $remediationFiles | Should -HaveCount 2
        $remediationNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($file in $remediationFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 50
            [string]$json.'@odata.type' | Should -BeExactly '#microsoft.graph.deviceHealthScript' -Because $file.FullName
            [string]::IsNullOrWhiteSpace([string]$json.displayName) | Should -BeFalse -Because $file.FullName
            [string]::IsNullOrWhiteSpace([string]$json.description) | Should -BeFalse -Because $file.FullName
            [string]$json.runAsAccount | Should -BeIn @('system', 'user') -Because $file.FullName
            $json.runAs32Bit | Should -BeOfType [bool] -Because $file.FullName
            $json.enforceSignatureCheck | Should -BeOfType [bool] -Because $file.FullName
            $json.isGlobalScript | Should -BeFalse -Because $file.FullName
            @($json.roleScopeTagIds) | Should -Be @('0') -Because $file.FullName
            $json.PSObject.Properties['assignments'] | Should -BeNullOrEmpty -Because $file.FullName
            $remediationNames.Add([string]$json.displayName) | Should -BeTrue -Because "Duplicate Remediation template name: $($json.displayName)"

            foreach ($scriptProp in @('detectionScriptFile', 'remediationScriptFile')) {
                $relativeScript = [string]$json.$scriptProp
                [string]::IsNullOrWhiteSpace($relativeScript) | Should -BeFalse -Because "$($file.FullName) missing $scriptProp"
                $scriptPath = Join-Path -Path $file.DirectoryName -ChildPath $relativeScript
                Test-Path -LiteralPath $scriptPath -PathType Leaf | Should -BeTrue -Because $scriptPath
                $scriptText = Get-Content -LiteralPath $scriptPath -Raw -Encoding utf8
                [string]::IsNullOrWhiteSpace($scriptText) | Should -BeFalse -Because $scriptPath
                $tokens = $null
                $parseErrors = $null
                $null = [System.Management.Automation.Language.Parser]::ParseInput($scriptText, [ref]$tokens, [ref]$parseErrors)
                @($parseErrors) | Should -BeNullOrEmpty -Because $scriptPath
            }
        }

        # Windows update policies
        $windowsUpdateFiles = @(Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'WindowsUpdates') -Filter '*.json' -File)
        $windowsUpdateFiles.Count | Should -BeGreaterThan 0
        $windowsUpdateNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $expectedFeatureVersions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $qualityHotpatchStates = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($file in $windowsUpdateFiles) {
            $json = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json -Depth 100
            [string]::IsNullOrWhiteSpace([string]$json.displayName) | Should -BeFalse -Because $file.FullName
            [string]::IsNullOrWhiteSpace([string]$json.description) | Should -BeFalse -Because $file.FullName
            $odataType = [string]$json.'@odata.type'
            $odataType | Should -BeIn @('#microsoft.graph.windowsFeatureUpdateProfile', '#microsoft.graph.windowsQualityUpdatePolicy') -Because $file.FullName
            if ($odataType -eq '#microsoft.graph.windowsFeatureUpdateProfile') {
                [string]::IsNullOrWhiteSpace([string]$json.featureUpdateVersion) | Should -BeFalse -Because $file.FullName
                [void]$expectedFeatureVersions.Add([string]$json.featureUpdateVersion)
            } else {
                $json.hotpatchEnabled | Should -BeOfType [bool] -Because $file.FullName
                @($json.approvalSettings).Count | Should -BeGreaterThan 0 -Because $file.FullName
                [void]$qualityHotpatchStates.Add([string]$json.hotpatchEnabled)
            }
            $json.PSObject.Properties['assignments'] | Should -BeNullOrEmpty -Because "Template '$($file.Name)' must be unassigned"
            if ($json.PSObject.Properties['roleScopeTagIds']) {
                @($json.roleScopeTagIds | Where-Object { [string]$_ -ne '0' }) | Should -BeNullOrEmpty -Because $file.FullName
            }
            $windowsUpdateNames.Add([string]$json.displayName) | Should -BeTrue -Because "Duplicate WindowsUpdates template name: $($json.displayName)"
        }
        $expectedFeatureVersions.Contains('Windows 11, version 25H2') | Should -BeTrue
        $expectedFeatureVersions.Contains('Windows 11, version 26H2') | Should -BeTrue
        $qualityHotpatchStates.Contains('True') | Should -BeTrue -Because 'a hotpatch quality update policy is bundled'
        $qualityHotpatchStates.Contains('False') | Should -BeTrue -Because 'a standard quality update policy is bundled'
    }
}
