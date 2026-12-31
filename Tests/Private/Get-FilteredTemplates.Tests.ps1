#Requires -Modules Pester

BeforeAll {
    # Import the functions under test
    $relativePathHelper = Join-Path $PSScriptRoot '..\..\Private\Templates\Get-HydrationRelativePath.ps1'
    $functionPath = Join-Path $PSScriptRoot '..\..\Private\Templates\Get-FilteredTemplates.ps1'
    $hydrationTemplatesPath = Join-Path $PSScriptRoot '..\..\Private\Templates\Get-HydrationTemplates.ps1'
    . $relativePathHelper
    . $functionPath
    . $hydrationTemplatesPath
}

Describe 'Get-FilteredTemplates' {
    BeforeAll {
        # Use cross-platform temp path for mock directories
        $script:TestBasePath = '/mock/templates'
        $script:BaselinePath = '/mock/baseline'

        # Helper function to create mock FileInfo objects
        # Uses string concatenation to avoid path validation
        function New-MockFileInfo {
            param(
                [string]$Name,
                [string]$DirectoryName
            )
            [PSCustomObject]@{
                Name          = $Name
                DirectoryName = $DirectoryName
                FullName      = "$DirectoryName/$Name"
            }
        }
    }

    Context 'When Platform is All or not specified' {
        It 'Should return all templates when Platform is All' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'All'

            $result | Should -HaveCount 3
        }

        It 'Should return all templates when Platform parameter is not specified' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath

            $result | Should -HaveCount 2
        }

        It 'Should return all templates when Platform array contains All' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Android-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform @('Windows', 'All')

            $result | Should -HaveCount 2
        }
    }

    Context 'When using Prefix filter mode' {
        It 'Should filter templates by Windows prefix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Compliance.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows_Security.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS-Compliance.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Windows-Compliance.json'
            $result.Name | Should -Contain 'Windows_Security.json'
        }

        It 'Should match Win prefix for Windows platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Win-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Win_Updates.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Win-Policy.json'
            $result.Name | Should -Contain 'Win_Updates.json'
        }

        It 'Should filter templates by macOS prefix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'macOS-Compliance.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS_Security.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'macOS' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'macOS-Compliance.json'
            $result.Name | Should -Contain 'macOS_Security.json'
        }

        It 'Should match mac prefix for macOS platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'mac-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'mac_Updates.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'macOS' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'mac-Policy.json'
            $result.Name | Should -Contain 'mac_Updates.json'
        }

        It 'Should filter templates by iOS prefix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'iOS-AppProtection.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS_MAM.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Android-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'iOS' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
        }

        It 'Should filter templates by Android prefix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Android-AppProtection.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Android_MAM.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Android' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
        }

        It 'Should filter templates by Linux prefix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Linux-Compliance.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Linux_Security.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Linux' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
        }

        It 'Should be case-insensitive for prefix matching' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'WINDOWS-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'windows-Security.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows-Compliance.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -HaveCount 3
        }
    }

    Context 'When using Suffix filter mode' {
        It 'Should filter templates by Windows suffix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Compliance-Windows.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Security_Windows.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Policy-macOS.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Suffix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Compliance-Windows.json'
            $result.Name | Should -Contain 'Security_Windows.json'
        }

        It 'Should filter templates by iOS suffix' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'MAM-iOS.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'AppProtection_iOS.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'MAM-Android.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'iOS' -FilterMode 'Suffix'

            $result | Should -HaveCount 2
        }

        It 'Should be case-insensitive for suffix matching' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Policy-WINDOWS.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Policy-windows.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Policy-Windows.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Suffix'

            $result | Should -HaveCount 3
        }
    }

    Context 'When using Directory filter mode' {
        It 'Should filter templates by parent directory name' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Compliance.json' -DirectoryName "$script:TestBasePath/Windows"
                New-MockFileInfo -Name 'Security.json' -DirectoryName "$script:TestBasePath/Windows"
                New-MockFileInfo -Name 'Policy.json' -DirectoryName "$script:TestBasePath/macOS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Directory'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Compliance.json'
            $result.Name | Should -Contain 'Security.json'
        }

        It 'Should match Mac directory for macOS platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Policy.json' -DirectoryName "$script:TestBasePath/Mac"
                New-MockFileInfo -Name 'Security.json' -DirectoryName "$script:TestBasePath/macOS"
                New-MockFileInfo -Name 'Windows.json' -DirectoryName "$script:TestBasePath/Windows"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'macOS' -FilterMode 'Directory'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Policy.json'
            $result.Name | Should -Contain 'Security.json'
        }

        It 'Should filter by iOS directory' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'AppProtection.json' -DirectoryName "$script:TestBasePath/iOS"
                New-MockFileInfo -Name 'MAM.json' -DirectoryName "$script:TestBasePath/Android"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'iOS' -FilterMode 'Directory'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'AppProtection.json'
        }

        It 'Should match nested platform directories' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'CompanyPortal.json' -DirectoryName "$script:TestBasePath/Windows/Store"
                New-MockFileInfo -Name 'M365Apps.json' -DirectoryName "$script:TestBasePath/Windows/M365"
                New-MockFileInfo -Name 'MicrosoftEdge.json' -DirectoryName "$script:TestBasePath/macOS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Directory'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'CompanyPortal.json'
            $result.Name | Should -Contain 'M365Apps.json'
        }
    }

    Context 'When using Folder filter mode (OpenIntuneBaseline structure)' {
        It 'Should match WINDOWS folder for Windows platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Policy.json' -DirectoryName "$script:BaselinePath/WINDOWS/Security"
                New-MockFileInfo -Name 'Compliance.json' -DirectoryName "$script:BaselinePath/WINDOWS"
                New-MockFileInfo -Name 'Mac.json' -DirectoryName "$script:BaselinePath/MACOS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:BaselinePath -Platform 'Windows' -FilterMode 'Folder'

            $result | Should -HaveCount 2
        }

        It 'Should match WINDOWS365 folder for Windows platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'CloudPC.json' -DirectoryName "$script:BaselinePath/WINDOWS365"
                New-MockFileInfo -Name 'Security.json' -DirectoryName "$script:BaselinePath/WINDOWS365/Policies"
                New-MockFileInfo -Name 'Mac.json' -DirectoryName "$script:BaselinePath/MACOS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:BaselinePath -Platform 'Windows' -FilterMode 'Folder'

            $result | Should -HaveCount 2
        }

        It 'Should match MACOS folder for macOS platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Security.json' -DirectoryName "$script:BaselinePath/MACOS"
                New-MockFileInfo -Name 'Policy.json' -DirectoryName "$script:BaselinePath/MACOS/Config"
                New-MockFileInfo -Name 'Win.json' -DirectoryName "$script:BaselinePath/WINDOWS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:BaselinePath -Platform 'macOS' -FilterMode 'Folder'

            $result | Should -HaveCount 2
        }

        It 'Should match IOS folder and BYOD iOS templates for iOS platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'iOS - OIB - CP - Block Jailbroken.json' -DirectoryName "$script:BaselinePath/IOS/IntuneManagement/CompliancePolicies"
                New-MockFileInfo -Name 'iOS - OIB - SC - Password.json' -DirectoryName "$script:BaselinePath/IOS/IntuneManagement/SettingsCatalog"
                New-MockFileInfo -Name 'iOS-AppProtection.json' -DirectoryName "$script:BaselinePath/BYOD"
                New-MockFileInfo -Name 'iOS_MAM.json' -DirectoryName "$script:BaselinePath/BYOD/Policies"
                New-MockFileInfo -Name 'Android-MAM.json' -DirectoryName "$script:BaselinePath/BYOD"
                New-MockFileInfo -Name 'Mac.json' -DirectoryName "$script:BaselinePath/MACOS/IntuneManagement/SettingsCatalog"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:BaselinePath -Platform 'iOS' -FilterMode 'Folder'

            $result | Should -HaveCount 4
            $result.Name | Should -Contain 'iOS - OIB - CP - Block Jailbroken.json'
            $result.Name | Should -Contain 'iOS - OIB - SC - Password.json'
            $result.Name | Should -Contain 'iOS-AppProtection.json'
            $result.Name | Should -Contain 'iOS_MAM.json'
            $result.Name | Should -Not -Contain 'Android-MAM.json'
            $result.Name | Should -Not -Contain 'Mac.json'
        }

        It 'Should match BYOD folder with Android in filename for Android platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Android-AppProtection.json' -DirectoryName "$script:BaselinePath/BYOD"
                New-MockFileInfo -Name 'Android_MAM.json' -DirectoryName "$script:BaselinePath/BYOD/Policies"
                New-MockFileInfo -Name 'iOS-MAM.json' -DirectoryName "$script:BaselinePath/BYOD"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:BaselinePath -Platform 'Android' -FilterMode 'Folder'

            $result | Should -HaveCount 2
            $result.Name | Should -Not -Contain 'iOS-MAM.json'
        }

        It 'Should match every template in the IOS folder for iOS platform and none for Android or macOS' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Software Update - Latest.json' -DirectoryName "$script:BaselinePath/IOS/IntuneManagement/SettingsCatalog"
                New-MockFileInfo -Name 'MacPolicy.json' -DirectoryName "$script:BaselinePath/MACOS/IntuneManagement/SettingsCatalog"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $iosResult = @(Get-FilteredTemplates -Path $script:BaselinePath -Platform 'iOS' -FilterMode 'Folder')
            $iosResult | Should -HaveCount 1
            $iosResult[0].Name | Should -BeExactly 'Software Update - Latest.json'

            $androidResult = @(Get-FilteredTemplates -Path $script:BaselinePath -Platform 'Android' -FilterMode 'Folder' -WarningAction SilentlyContinue)
            $androidResult | Should -HaveCount 0

            $macResult = @(Get-FilteredTemplates -Path $script:BaselinePath -Platform 'macOS' -FilterMode 'Folder')
            $macResult.Name | Should -Be @('MacPolicy.json')
        }
    }

    Context 'When filtering by multiple platforms' {
        It 'Should return templates matching any of the specified platforms' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'macOS-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Android-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform @('Windows', 'macOS') -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Windows-Policy.json'
            $result.Name | Should -Contain 'macOS-Policy.json'
        }

        It 'Should return templates for iOS and Android platforms' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-MAM.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Android-MAM.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform @('iOS', 'Android') -FilterMode 'Prefix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'iOS-MAM.json'
            $result.Name | Should -Contain 'Android-MAM.json'
        }

        It 'Should return templates for all specified platforms across filter modes' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Policy-Windows.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Policy-Linux.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Policy-macOS.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform @('Windows', 'Linux') -FilterMode 'Suffix'

            $result | Should -HaveCount 2
            $result.Name | Should -Contain 'Policy-Windows.json'
            $result.Name | Should -Contain 'Policy-Linux.json'
        }
    }

    Context 'When no templates match the filter' {
        It 'Should return empty result when no templates match platform' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'macOS-Policy.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'iOS-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -BeNullOrEmpty
        }

        It 'Should return empty result when source directory is empty' {
            Mock Get-HydrationTemplates { return @() }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -BeNullOrEmpty
        }

        It 'Should return empty result when Get-HydrationTemplates returns null' {
            Mock Get-HydrationTemplates { return $null }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'When using Recurse parameter' {
        It 'Should pass Recurse parameter to Get-HydrationTemplates' {
            Mock Get-HydrationTemplates { return @() } -ParameterFilter { $Recurse -eq $true }

            Get-FilteredTemplates -Path $script:TestBasePath -Recurse

            Should -Invoke Get-HydrationTemplates -Times 1 -ParameterFilter { $Recurse -eq $true }
        }

        It 'Should not pass Recurse when not specified' {
            Mock Get-HydrationTemplates { return @() } -ParameterFilter { $Recurse -eq $false }

            Get-FilteredTemplates -Path $script:TestBasePath

            Should -Invoke Get-HydrationTemplates -Times 1 -ParameterFilter { $Recurse -eq $false }
        }
    }

    Context 'When using ResourceType parameter' {
        It 'Should pass ResourceType parameter to Get-HydrationTemplates' {
            Mock Get-HydrationTemplates { return @() } -ParameterFilter { $ResourceType -eq 'compliance policy' }

            Get-FilteredTemplates -Path $script:TestBasePath -ResourceType 'compliance policy'

            Should -Invoke Get-HydrationTemplates -Times 1 -ParameterFilter { $ResourceType -eq 'compliance policy' }
        }

        It 'Should use default ResourceType when not specified' {
            Mock Get-HydrationTemplates { return @() } -ParameterFilter { $ResourceType -eq 'template' }

            Get-FilteredTemplates -Path $script:TestBasePath

            Should -Invoke Get-HydrationTemplates -Times 1 -ParameterFilter { $ResourceType -eq 'template' }
        }
    }

    Context 'Parameter validation' {
        It 'Should require Path parameter' {
            { Get-FilteredTemplates -Platform 'Windows' } | Should -Throw
        }

        It 'Should validate Platform parameter values' {
            Mock Get-HydrationTemplates { return @() }

            { Get-FilteredTemplates -Path $script:TestBasePath -Platform 'InvalidPlatform' } | Should -Throw
        }

        It 'Should validate FilterMode parameter values' {
            Mock Get-HydrationTemplates { return @() }

            { Get-FilteredTemplates -Path $script:TestBasePath -FilterMode 'InvalidMode' } | Should -Throw
        }

        It 'Should accept all valid Platform values' {
            Mock Get-HydrationTemplates { return @() }

            $validPlatforms = @('Windows', 'macOS', 'iOS', 'Android', 'Linux', 'All')

            foreach ($platform in $validPlatforms) {
                { Get-FilteredTemplates -Path $script:TestBasePath -Platform $platform } | Should -Not -Throw
            }
        }

        It 'Should accept all valid FilterMode values' {
            Mock Get-HydrationTemplates { return @() }

            $validModes = @('Prefix', 'Suffix', 'Directory', 'Folder')

            foreach ($mode in $validModes) {
                { Get-FilteredTemplates -Path $script:TestBasePath -FilterMode $mode } | Should -Not -Throw
            }
        }
    }

    Context 'Edge cases' {
        It 'Should handle templates with special characters in filename' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy (v2).json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows_Policy[1].json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -HaveCount 2
        }

        It 'Should handle single template result' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'Windows-Policy.json'
        }

        It 'Should not match partial platform names in prefix mode' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'WindowsUpdate.json' -DirectoryName $script:TestBasePath
                New-MockFileInfo -Name 'Windows-Policy.json' -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Prefix'

            # WindowsUpdate.json should NOT match because there's no separator after 'Windows'
            $result | Should -HaveCount 1
            $result.Name | Should -Be 'Windows-Policy.json'
        }

        It 'Should handle deeply nested directory paths' {
            $mockTemplates = @(
                New-MockFileInfo -Name 'Policy.json' -DirectoryName "$script:TestBasePath/Level1/Level2/Level3/Windows"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform 'Windows' -FilterMode 'Directory'

            $result | Should -HaveCount 1
        }
    }

    Context 'When parent directories above Path contain platform names' {
        It 'Should not match macOS or BYOD policies under C:\Windows\... in Folder mode for -Platform Windows' {
            $windowsParentBase = 'C:\Windows\Temp\IntuneHydrationKit\Templates\OpenIntuneBaseline'
            $mockTemplates = @(
                New-MockFileInfo -Name 'WinPolicy.json' -DirectoryName "$windowsParentBase\WINDOWS\IntuneManagement\SettingsCatalog"
                New-MockFileInfo -Name 'MacPolicy.json' -DirectoryName "$windowsParentBase\MACOS\IntuneManagement\SettingsCatalog"
                New-MockFileInfo -Name 'iOSPolicy.json' -DirectoryName "$windowsParentBase\BYOD\IntuneManagement\AppProtection"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $windowsParentBase -Platform 'Windows' -FilterMode 'Folder'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'WinPolicy.json'
        }

        It 'Should not match Windows or macOS policies under /Users/iOS/... in Folder mode for -Platform iOS' {
            $iosParentBase = '/Users/iOS/repo/Templates/OpenIntuneBaseline'
            $mockTemplates = @(
                New-MockFileInfo -Name 'WinPolicy.json' -DirectoryName "$iosParentBase/WINDOWS/IntuneManagement/SettingsCatalog"
                New-MockFileInfo -Name 'MacPolicy.json' -DirectoryName "$iosParentBase/MACOS/IntuneManagement/SettingsCatalog"
                New-MockFileInfo -Name 'IosPolicy.json' -DirectoryName "$iosParentBase/IOS/IntuneManagement/SettingsCatalog"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $iosParentBase -Platform 'iOS' -FilterMode 'Folder'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'IosPolicy.json'
        }

        It 'Should not match Windows policies under /Users/macOS/... in Folder mode for -Platform macOS' {
            $macParentBase = '/Users/macOS/repo/Templates/OpenIntuneBaseline'
            $mockTemplates = @(
                New-MockFileInfo -Name 'WinPolicy.json' -DirectoryName "$macParentBase/WINDOWS/IntuneManagement/SettingsCatalog"
                New-MockFileInfo -Name 'MacPolicy.json' -DirectoryName "$macParentBase/MACOS/IntuneManagement/SettingsCatalog"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $macParentBase -Platform 'macOS' -FilterMode 'Folder'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'MacPolicy.json'
        }

        It 'Should not match macOS apps under C:\Windows\... in Directory mode for -Platform Windows' {
            $windowsParentApps = 'C:\Windows\Temp\IntuneHydrationKit\Templates\MobileApps'
            $mockTemplates = @(
                New-MockFileInfo -Name 'CompanyPortal.json' -DirectoryName "$windowsParentApps\Windows\Store"
                New-MockFileInfo -Name 'MicrosoftEdge.json' -DirectoryName "$windowsParentApps\macOS"
                New-MockFileInfo -Name 'RootLoose.json' -DirectoryName $windowsParentApps
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $windowsParentApps -Platform 'Windows' -FilterMode 'Directory'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'CompanyPortal.json'
        }

        It 'Should not match Windows apps under /Users/Mac/... in Directory mode for -Platform macOS' {
            $macUserBase = '/Users/Mac/IntuneHydrationKit/Templates/MobileApps'
            $mockTemplates = @(
                New-MockFileInfo -Name 'CompanyPortal.json' -DirectoryName "$macUserBase/Windows/Store"
                New-MockFileInfo -Name 'MicrosoftEdge.json' -DirectoryName "$macUserBase/macOS"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $result = Get-FilteredTemplates -Path $macUserBase -Platform 'macOS' -FilterMode 'Directory'

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'MicrosoftEdge.json'
        }

        It 'Should filter real filesystem templates under a Windows parent folder accurately' {
            $baseDir = Join-Path -Path $TestDrive -ChildPath 'Windows/NestedRepo/OpenIntuneBaseline'
            $winDir = Join-Path -Path $baseDir -ChildPath 'WINDOWS/IntuneManagement/SettingsCatalog'
            $macDir = Join-Path -Path $baseDir -ChildPath 'MACOS/IntuneManagement/SettingsCatalog'
            [System.IO.Directory]::CreateDirectory($winDir) | Out-Null
            [System.IO.Directory]::CreateDirectory($macDir) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path -Path $winDir -ChildPath 'WinReal.json'), '{"name":"Win"}')
            [System.IO.File]::WriteAllText((Join-Path -Path $macDir -ChildPath 'MacReal.json'), '{"name":"Mac"}')

            $result = Get-FilteredTemplates -Path $baseDir -Platform 'Windows' -FilterMode 'Folder' -Recurse

            $result | Should -HaveCount 1
            $result.Name | Should -Be 'WinReal.json'
        }

        It 'Should emit a warning when a non-All platform filter excludes all templates in Folder mode' {
            $platformSubfolderPath = '/mock/baseline/WINDOWS'
            $mockTemplates = @(
                New-MockFileInfo -Name 'WinPolicy.json' -DirectoryName "$platformSubfolderPath/IntuneManagement/SettingsCatalog"
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $warnings = $null
            $result = Get-FilteredTemplates -Path $platformSubfolderPath -Platform 'Windows' -FilterMode 'Folder' -ResourceType 'enrollment template' -WarningVariable warnings -WarningAction SilentlyContinue

            $result | Should -BeNullOrEmpty
            @($warnings).Count | Should -BeGreaterThan 0
            ($warnings -join ' ') | Should -BeLike '*matched 0 of 1*'
            ($warnings -join ' ') | Should -Not -BeLike '*template template*'
        }

        It 'Should not emit a warning when a platform legitimately has zero matches in <Mode> mode' -ForEach @(
            @{ Mode = 'Prefix'; FileName = 'Windows-Autopilot.json'; Platform = 'macOS' }
            @{ Mode = 'Suffix'; FileName = 'MAM-iOS.json'; Platform = 'Windows' }
        ) {
            $mockTemplates = @(
                New-MockFileInfo -Name $FileName -DirectoryName $script:TestBasePath
            )

            Mock Get-HydrationTemplates { return $mockTemplates }

            $warnings = $null
            $result = Get-FilteredTemplates -Path $script:TestBasePath -Platform $Platform -FilterMode $Mode -WarningVariable warnings -WarningAction SilentlyContinue

            $result | Should -BeNullOrEmpty
            @($warnings) | Should -BeNullOrEmpty
        }
    }
}
