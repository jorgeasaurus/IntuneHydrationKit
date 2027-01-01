#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Import-IntuneEnrollmentProfile' {
    BeforeAll {
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit
        Mock Test-HydrationKitObject { return $true } -ModuleName IntuneHydrationKit
    }

    Context 'Parameter Validation' {
        It 'Should have TemplatePath parameter' {
            $command = Get-Command Import-IntuneEnrollmentProfile
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Platform parameter with ValidateSet' {
            $command = Get-Command Import-IntuneEnrollmentProfile
            $param = $command.Parameters['Platform']

            $validateSet = $param.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $validateSet.ValidValues | Should -Contain 'Windows'
            $validateSet.ValidValues | Should -Contain 'macOS'
            $validateSet.ValidValues | Should -Contain 'iOS'
            $validateSet.ValidValues | Should -Contain 'All'
        }

        It 'Should have DeviceNameTemplate parameter' {
            $command = Get-Command Import-IntuneEnrollmentProfile
            $param = $command.Parameters['DeviceNameTemplate']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneEnrollmentProfile
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneEnrollmentProfile
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Create Mode - Autopilot Profile' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-Autopilot-Profile.json'
                        Name     = 'Windows-Autopilot-Profile.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile",
    "displayName": "Default Autopilot Profile",
    "description": "User driven Azure AD join",
    "deviceNameTemplate": "%SERIAL%",
    "locale": "os-default",
    "preprovisioningAllowed": true,
    "deviceType": "windowsPc",
    "hardwareHashExtractionEnabled": true,
    "hybridAzureADJoinSkipConnectivityCheck": false,
    "outOfBoxExperienceSetting": {
        "deviceUsageType": "singleUser",
        "escapeLinkHidden": true,
        "privacySettingsHidden": true,
        "eulaHidden": true,
        "userType": "standard",
        "keyboardSelectionPageSkipped": true
    }
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should check if profile already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                return @{ id = 'new-profile-id'; displayName = 'Default Autopilot Profile' }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles*'
            }
        }

        It 'Should skip profile if it already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = 'Default Autopilot Profile' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Skipped'
        }

        It 'Should skip profile when existing object with same name is not tagged by kit' {
            Mock Test-HydrationKitObject { return $false } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles?*') {
                    return @{ value = @(@{ id = 'existing-id'; displayName = 'Default Autopilot Profile'; description = 'Manually created profile' }) }
                }
                if ($Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles/existing-id') {
                    return @{ id = 'existing-id'; displayName = 'Default Autopilot Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Skipped'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*windowsAutopilotDeploymentProfiles*'
            }
        }

        It 'Should create profile if it does not exist' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-profile-id'; displayName = 'Default Autopilot Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*windowsAutopilotDeploymentProfiles*'
            }
        }

        It 'Should use custom device name template when provided' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    ($Body | ConvertFrom-Json).deviceNameTemplate | Should -Be 'CORP-%SERIAL%'
                    return @{ id = 'new-profile-id'; displayName = 'Default Autopilot Profile' }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows -DeviceNameTemplate 'CORP-%SERIAL%'
        }

        It 'Should append hydration marker to description' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Body)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    ($Body | ConvertFrom-Json).description | Should -BeLike '*Imported by Intune Hydration Kit*'
                    return @{ id = 'new-profile-id'; displayName = 'Default Autopilot Profile' }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows
        }
    }

    Context 'Create Mode - Autopilot Profile hyphen guard' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Autopilot-Profile.json'; Name = 'Windows-Autopilot-Profile.json' })
            } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                return @{ id = 'new-profile-id' }
            } -ModuleName IntuneHydrationKit
            Mock Get-GraphErrorMessage { param($ErrorRecord) $ErrorRecord.Exception.Message } -ModuleName IntuneHydrationKit
            $script:PreviousImportPrefix = InModuleScope IntuneHydrationKit { $script:ImportPrefix }
        }

        AfterEach {
            InModuleScope IntuneHydrationKit -Parameters @{ Value = $script:PreviousImportPrefix } { $script:ImportPrefix = $Value }
        }

        It 'Fails before the POST when <Case>, also with -WhatIf' -ForEach @(
            @{ Case = 'the template displayName has a hyphen'; Prefix = '[IHD] '; DisplayName = 'Self-Deploy Profile'; Description = 'User driven'; Field = 'displayName' }
            @{ Case = 'the template description has a hyphen'; Prefix = '[IHD] '; DisplayName = 'Default Profile'; Description = 'User driven - standard user'; Field = 'description' }
            @{ Case = 'the import prefix has a hyphen'; Prefix = '[my-co] '; DisplayName = 'Default Profile'; Description = 'User driven'; Field = 'displayName' }
        ) {
            $json = @{ '@odata.type' = '#microsoft.graph.azureADWindowsAutopilotDeploymentProfile'; displayName = $DisplayName; description = $Description; outOfBoxExperienceSetting = @{} } | ConvertTo-Json
            Mock Get-Content { $json }.GetNewClosure() -ModuleName IntuneHydrationKit
            InModuleScope IntuneHydrationKit -Parameters @{ Value = $Prefix } { $script:ImportPrefix = $Value }

            $created = Import-IntuneEnrollmentProfile -Platform Windows
            $planned = Import-IntuneEnrollmentProfile -Platform Windows -WhatIf

            foreach ($result in $created[0], $planned[0]) {
                $result.Action | Should -Be 'Failed'
                $result.Status | Should -BeLike "*$Field*hyphen*"
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter { $Method -eq 'POST' }
        }

        It 'Creates a profile whose name and description have no hyphen' {
            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile", "displayName": "Default Profile", "description": "User driven", "outOfBoxExperienceSetting": {}}'
            } -ModuleName IntuneHydrationKit
            InModuleScope IntuneHydrationKit { $script:ImportPrefix = '[smokeps] ' }

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result[0].Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and ($Body | ConvertFrom-Json).displayName -eq '[smokeps] Default Profile' -and ($Body | ConvertFrom-Json).description -notlike '*-*'
            }
        }
    }

    Context 'Create Mode - Enrollment Status Page' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-ESP-Profile.json'
                        Name     = 'Windows-ESP-Profile.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.windows10EnrollmentCompletionPageConfiguration",
    "displayName": "Default ESP Profile",
    "description": "Enrollment status page configuration",
    "showInstallationProgress": true,
    "blockDeviceSetupRetryByUser": false,
    "allowDeviceResetOnInstallFailure": true,
    "allowLogCollectionOnInstallFailure": true,
    "customErrorMessage": "Contact IT support",
    "installProgressTimeoutInMinutes": 60,
    "allowDeviceUseOnInstallFailure": true,
    "trackInstallProgressForAutopilotOnly": true,
    "disableUserStatusTrackingAfterFirstUser": true
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should check if ESP profile already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                return @{ id = 'new-esp-id'; displayName = 'Default ESP Profile' }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations*'
            }
        }

        It 'Should create ESP profile to deviceEnrollmentConfigurations endpoint' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-esp-id'; displayName = 'Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*deviceEnrollmentConfigurations*'
            }
        }

        It 'Should create ESP profile with the computed profile display name' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-esp-id'; displayName = 'Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Default ESP Profile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and
                $Uri -like '*deviceEnrollmentConfigurations*' -and
                $Body.displayName -eq '[IHD] Default ESP Profile'
            }
        }

        It 'Should not double-prefix ESP profile names from prefixed templates' {
            Mock Get-Content {
                '{"@odata.type":"#microsoft.graph.windows10EnrollmentCompletionPageConfiguration","displayName":"[IHD] Default ESP Profile","description":"Enrollment status page configuration"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-esp-id'; displayName = '[IHD] Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Default ESP Profile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and
                $Uri -like '*deviceEnrollmentConfigurations*' -and
                $Body.displayName -eq '[IHD] Default ESP Profile'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'GET' -and
                $Uri -like '*deviceEnrollmentConfigurations?*' -and
                ([string]$Uri).Contains('[IHD] [IHD]')
            }
        }

        It 'Should URL-encode special characters like % and & in ESP lookup OData filters' {
            Mock Get-Content {
                '{"@odata.type":"#microsoft.graph.windows10EnrollmentCompletionPageConfiguration","displayName":"100% R&D ESP Profile","description":"Enrollment status page configuration"}'
            } -ModuleName IntuneHydrationKit

            $script:capturedEspLookupUri = $null
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET') {
                    $script:capturedEspLookupUri = $Uri
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-esp-id'; displayName = '[IHD] 100% R&D ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $null = Import-IntuneEnrollmentProfile -Platform Windows

            $script:capturedEspLookupUri | Should -BeLike '*%25*'
            $script:capturedEspLookupUri | Should -BeLike '*%26*'
            [System.Uri]::UnescapeDataString($script:capturedEspLookupUri) | Should -BeLike "*100% R&D ESP Profile*"
        }

        It 'Should match template prefix case-sensitively in strict prefix mode' {
            Mock Get-Content {
                '{"@odata.type":"#microsoft.graph.windows10EnrollmentCompletionPageConfiguration","displayName":"[smokeps] Default ESP Profile","description":"Enrollment status page configuration"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-esp-strict-id'; displayName = '[SMOKEPS] [smokeps] Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            InModuleScope IntuneHydrationKit {
                $script:ImportPrefix = '[SMOKEPS] '
                $script:StrictImportPrefix = $true
            }
            try {
                $result = Import-IntuneEnrollmentProfile -Platform Windows
            } finally {
                InModuleScope IntuneHydrationKit {
                    $script:ImportPrefix = '[IHD] '
                    $script:StrictImportPrefix = $false
                }
            }

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[SMOKEPS] [smokeps] Default ESP Profile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and
                $Uri -like '*deviceEnrollmentConfigurations*' -and
                $Body.displayName -ceq '[SMOKEPS] [smokeps] Default ESP Profile'
            }
        }

        It 'Should match legacy unprefixed ESP profiles when template names are prefixed' {
            Mock Get-Content {
                '{"@odata.type":"#microsoft.graph.windows10EnrollmentCompletionPageConfiguration","displayName":"[IHD] Default ESP Profile","description":"Enrollment status page configuration"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations?*') {
                    return @{
                        value = @(
                            @{
                                id            = 'existing-legacy-esp-id'
                                displayName   = 'Default ESP Profile'
                                description   = 'Imported by Intune Hydration Kit'
                                '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations/existing-legacy-esp-id') {
                    return @{ id = 'existing-legacy-esp-id'; displayName = 'Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Default ESP Profile'
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Id | Should -Be 'existing-legacy-esp-id'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $decodedUri = [System.Uri]::UnescapeDataString([string]$Uri)
                $Method -eq 'GET' -and
                $Uri -like '*deviceEnrollmentConfigurations?*' -and
                $decodedUri.Contains("displayName eq 'Default ESP Profile'")
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST' -and
                $Uri -like '*deviceEnrollmentConfigurations*'
            }
        }

        It 'Should skip ESP profile when existing object with same name is not tagged by kit' {
            Mock Test-HydrationKitObject { return $false } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations?*') {
                    return @{
                        value = @(
                            @{
                                id            = 'existing-esp-id'
                                displayName   = 'Default ESP Profile'
                                description   = 'Manually created ESP'
                                '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations/existing-esp-id') {
                    return @{ id = 'existing-esp-id'; displayName = 'Default ESP Profile' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Skipped'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*deviceEnrollmentConfigurations*'
            }
        }

        It 'Should use Graph error message when ESP profile creation fails' {
            Mock Get-GraphErrorMessage { return 'Detailed ESP Graph error' } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    throw 'Generic wrapper error'
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be 'Detailed ESP Graph error'
            Should -Invoke Get-GraphErrorMessage -ModuleName IntuneHydrationKit -Times 1
        }
    }

    Context 'Create Mode - macOS DEP Profile' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\macOS-DEP-Profile.json'
                        Name     = 'macOS-DEP-Profile.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.depMacOSEnrollmentProfile",
    "displayName": "macOS DEP Profile",
    "description": "macOS DEP enrollment profile"
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should use Graph error message when macOS DEP profile creation fails' {
            Mock Get-GraphErrorMessage { return 'Detailed DEP Graph error' } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings') {
                    return @{
                        value = @(
                            @{ id = 'token-1'; displayName = 'DEP Token 1' }
                        )
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles') {
                    throw 'Generic wrapper error'
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform macOS

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be 'Detailed DEP Graph error'
            Should -Invoke Get-GraphErrorMessage -ModuleName IntuneHydrationKit -Times 1
        }

        It 'Should skip macOS DEP profile with a clear message when no ABM token is configured' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @() }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $liveResult = @(Import-IntuneEnrollmentProfile -Platform macOS)
            $whatIfResult = @(Import-IntuneEnrollmentProfile -Platform macOS -WhatIf)

            foreach ($result in $liveResult[0], $whatIfResult[0]) {
                $result.Action | Should -Be 'Skipped'
                $result.Type | Should -Be 'MacOSDEPEnrollmentProfile'
                $result.Status | Should -Be 'No DEP token configured'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST'
            }
        }

        It 'Should return WouldCreate without calling POST in WhatIf mode when an ABM token exists' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-1'; displayName = 'ABM Token 1' }) }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform macOS -WhatIf)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldCreate'
            $result[0].Type | Should -Be 'MacOSDEPEnrollmentProfile'
            $result[0].Name | Should -Be '[IHD] macOS DEP Profile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST'
            }
        }
    }

    Context 'Create Mode - iOS/iPadOS ADE Profile' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\iOS-ADE-Enrollment-Profile.json'
                        Name     = 'iOS-ADE-Enrollment-Profile.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.depIOSEnrollmentProfile",
    "displayName": "iOS and iPadOS ADE Enrollment Profile",
    "description": "Corporate-owned iOS and iPadOS ADE profile",
    "isDefault": false,
    "isMandatory": true,
    "supervisedModeEnabled": true,
    "profileRemovalDisabled": true,
    "requiresUserAuthentication": true,
    "configurationWebUrl": true,
    "iTunesPairingMode": "disallow",
    "enabledSkipKeys": ["AppleID", "Siri"]
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should create iOS ADE profile under the resolved ABM token with hydration prefix and marker' {
            $script:capturedIosBody = $null
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles') {
                    $script:capturedIosBody = $Body | ConvertFrom-Json
                    return @{ id = 'ios-ade-1'; displayName = '[IHD] iOS and iPadOS ADE Enrollment Profile' }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform iOS)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Type | Should -Be 'IOSDEPEnrollmentProfile'
            $result[0].Id | Should -Be 'ios-ade-1'
            $result[0].Name | Should -Be '[IHD] iOS and iPadOS ADE Enrollment Profile'
            $script:capturedIosBody.'@odata.type' | Should -Be '#microsoft.graph.depIOSEnrollmentProfile'
            $script:capturedIosBody.displayName | Should -Be '[IHD] iOS and iPadOS ADE Enrollment Profile'
            $script:capturedIosBody.description | Should -BeLike '*Imported by Intune Hydration Kit*'
            $script:capturedIosBody.iTunesPairingMode | Should -Be 'disallow'
        }

        It 'Should skip iOS ADE profile when no ABM token is configured without writing to Graph' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @() }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $liveResult = @(Import-IntuneEnrollmentProfile -Platform iOS)
            $whatIfResult = @(Import-IntuneEnrollmentProfile -Platform iOS -WhatIf)

            foreach ($result in $liveResult[0], $whatIfResult[0]) {
                $result.Action | Should -Be 'Skipped'
                $result.Type | Should -Be 'IOSDEPEnrollmentProfile'
                $result.Status | Should -Be 'No DEP token configured'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST'
            }
        }

        It 'Should return WouldCreate for iOS ADE profile in WhatIf mode when an ABM token exists' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform iOS -WhatIf)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldCreate'
            $result[0].Type | Should -Be 'IOSDEPEnrollmentProfile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Method -eq 'POST'
            }
        }

        It 'Should skip iOS ADE profile when an existing iOS profile matches, but not match a macOS profile of the same name' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{
                        value = @(
                            @{
                                id            = 'mac-same-name'
                                '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'
                                displayName   = '[IHD] iOS and iPadOS ADE Enrollment Profile'
                                description   = 'Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles') {
                    return @{ id = 'ios-ade-new' }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $created = @(Import-IntuneEnrollmentProfile -Platform iOS)
            $created[0].Action | Should -Be 'Created'
            $created[0].Id | Should -Be 'ios-ade-new'

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{
                        value = @(
                            @{
                                id            = 'ios-existing-1'
                                '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile'
                                displayName   = '[IHD] iOS and iPadOS ADE Enrollment Profile'
                                description   = 'Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $skipped = @(Import-IntuneEnrollmentProfile -Platform iOS)
            $skipped[0].Action | Should -Be 'Skipped'
            $skipped[0].Id | Should -Be 'ios-existing-1'
            $skipped[0].Type | Should -Be 'IOSDEPEnrollmentProfile'
        }

        It 'Should use Graph error message when iOS ADE profile creation fails' {
            Mock Get-GraphErrorMessage { return 'Detailed iOS ADE Graph error' } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles') {
                    throw 'Generic wrapper error'
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform iOS)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Type | Should -Be 'IOSDEPEnrollmentProfile'
            $result[0].Status | Should -Be 'Detailed iOS ADE Graph error'
        }
    }

    Context 'Create Mode - Autopilot Device Preparation' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{
                        FullName = 'TestPath\Windows-Autopilot-Device-Preparation.json'
                        Name     = 'Windows-Autopilot-Device-Preparation.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                @'
{
    "@odata.type": "#microsoft.graph.deviceManagementConfigurationPolicy",
    "name": "Windows Autopilot device preparation - User Driven",
    "description": "Device preparation policy",
    "platforms": "windows10",
    "technologies": "enrollment",
    "templateReference": {
        "templateId": "intune_autopilotDevicePreparation"
    },
    "settings": []
}
'@
            } -ModuleName IntuneHydrationKit
        }

        It 'Should check if device preparation policy already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                return @{ id = 'new-policy-id'; name = 'Windows Autopilot device preparation - User Driven' }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*configurationPolicies*'
            }
        }

        It 'Should create device preparation policy to configurationPolicies endpoint' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST') {
                    return @{ id = 'new-policy-id'; name = 'Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*configurationPolicies*'
            }
        }

        It 'Should assign device preparation group when policy is created' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = 'Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*' -and $Uri -notlike '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{ id = 'new-policy-id'; name = 'Windows Autopilot device preparation - User Driven' }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{}
                }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should report Failed instead of Success when group assignment fails with an HTTP error' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    $ex = [System.Exception]::new('HTTP 500 Internal Server Error')
                    $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 500 -Force
                    throw $ex
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*') {
                    return @{ id = 'new-policy-id'; name = '[IHD] Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Id | Should -Be 'new-policy-id'
            $result[0].HttpStatus | Should -Be 500
            $result[0].Status | Should -BeLike '*Policy created, but failed to assign group*'
        }

        It 'Should report Failed when setEnrollmentTimeDeviceMembershipTarget returns validationSucceeded false' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        value = @{
                            validationSucceeded                                  = $false
                            enrollmentTimeDeviceMembershipTargetValidationStatuses = @(
                                @{
                                    targetId                  = 'group-id'
                                    validationSucceeded       = $false
                                    targetValidationErrorCode = 'missingIntuneProvisioningClientOwner'
                                }
                            )
                        }
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*') {
                    return @{ id = 'new-policy-id'; name = '[IHD] Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Id | Should -Be 'new-policy-id'
            $result[0].Status | Should -BeLike '*missingIntuneProvisioningClientOwner*'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should try again until Intune knows the new group and its owner' {
            $script:setAttempts = 0
            Mock Start-Sleep { } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    $script:setAttempts++
                    if ($script:setAttempts -ge 3) {
                        return @{ validationSucceeded = $true }
                    }
                    $code = @('securityGroupNotFound', 'firstPartyAppNotAnOwner')[$script:setAttempts - 1]
                    return @{
                        validationSucceeded                                    = $false
                        enrollmentTimeDeviceMembershipTargetValidationStatuses = @(@{ targetId = 'group-id'; validationSucceeded = $false; targetValidationErrorCode = $code })
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*') {
                    return @{ id = 'new-policy-id'; name = '[IHD] Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 3 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 2 -Exactly
        }

        It 'Should report Failed after two minutes when Intune never finds the group' {
            $script:sleptSeconds = 0
            Mock Start-Sleep { param($Seconds) $script:sleptSeconds += $Seconds } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        validationSucceeded                                    = $false
                        enrollmentTimeDeviceMembershipTargetValidationStatuses = @(@{ targetId = 'group-id'; validationSucceeded = $false; targetValidationErrorCode = 'securityGroupNotFound' })
                    }
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*') {
                    return @{ id = 'new-policy-id'; name = '[IHD] Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result[0].Action | Should -Be 'Failed'
            $result[0].Id | Should -Be 'new-policy-id'
            $result[0].Status | Should -BeLike '*securityGroupNotFound*'
            $script:sleptSeconds | Should -Be 120
        }

        It 'Should report Failed when the device preparation group is not found during creation' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'POST' -and $Uri -like '*configurationPolicies*') {
                    return @{ id = 'new-policy-id'; name = '[IHD] Windows Autopilot device preparation - User Driven' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Id | Should -Be 'new-policy-id'
            $result[0].Status | Should -BeLike '*not found for assignment*'
        }

        It 'Should repair missing group assignment on rerun for an existing hydration-owned policy' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        validationSucceeded                                  = $true
                        enrollmentTimeDeviceMembershipTargetValidationStatuses = @()
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        validationSucceeded                                  = $true
                        enrollmentTimeDeviceMembershipTargetValidationStatuses = @(
                            @{ targetId = 'group-id'; validationSucceeded = $true; targetValidationErrorCode = 'none' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Updated'
            $result[0].Id | Should -Be 'existing-policy-id'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 1 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like "*configurationPolicies('existing-policy-id')/setEnrollmentTimeDeviceMembershipTarget"
            }
        }

        It 'Should repair an invalid target assignment on rerun when retrieveEnrollmentTimeDeviceMembershipTarget reports validationSucceeded false' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        value = @{
                            validationSucceeded                                  = $false
                            enrollmentTimeDeviceMembershipTargetValidationStatuses = @(
                                @{ targetId = 'deleted-group-id'; validationSucceeded = $false; targetValidationErrorCode = 'securityGroupNotFound' }
                            )
                        }
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*') {
                    return @{ validationSucceeded = $true }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Updated'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 1 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should skip without overwriting when an existing hydration-owned policy already has a valid group assignment' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        value = @{
                            validationSucceeded                                  = $true
                            enrollmentTimeDeviceMembershipTargetValidationStatuses = @(
                                @{ targetId = 'custom-admin-group-id'; validationSucceeded = $true; targetValidationErrorCode = 'none' }
                            )
                        }
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already exists'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should report WouldUpdate without calling setEnrollmentTimeDeviceMembershipTarget in WhatIf mode when repair is needed' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{ validationSucceeded = $true; enrollmentTimeDeviceMembershipTargetValidationStatuses = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @(@{ id = 'group-id'; displayName = '[IHD] Windows Autopilot device preparation' }) }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows -WhatIf)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldUpdate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should recognize valid enrollmentTimeDeviceMembershipTargets when validationStatuses property is absent' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{
                        enrollmentTimeDeviceMembershipTargets = @(
                            @{ targetType = 'staticSecurityGroup'; targetId = 'group-id' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already exists'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should report WouldUpdate instead of Failed in WhatIf mode when the device preparation group is missing' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies[?]*') {
                    return @{
                        value = @(
                            @{
                                id          = 'existing-policy-id'
                                name        = '[IHD] Windows Autopilot device preparation - User Driven'
                                description = 'Device preparation policy - Imported by Intune Hydration Kit'
                            }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*retrieveEnrollmentTimeDeviceMembershipTarget*') {
                    return @{ validationSucceeded = $true; enrollmentTimeDeviceMembershipTargetValidationStatuses = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*groups*') {
                    return @{ value = @() }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows -WhatIf)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldUpdate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*setEnrollmentTimeDeviceMembershipTarget*'
            }
        }

        It 'Should not inspect or modify an existing unowned device preparation policy' {
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            Mock Test-HydrationKitObject { return $false } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*configurationPolicies*') {
                    return @{
                        value = @(
                            @{
                                id          = 'admin-policy-id'
                                name        = 'Windows Autopilot device preparation - User Driven'
                                description = 'Manually managed by IT admin'
                            }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Exactly 0 -ParameterFilter {
                $Uri -like '*EnrollmentTimeDeviceMembershipTarget*'
            }
        }
    }

    Context 'Existing objects on a later page' {
        BeforeEach {
            Mock Test-HydrationKitObject { $false } -ModuleName IntuneHydrationKit
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
            # Page 1 of every list is empty; page 2 has the object
            Mock Invoke-MgGraphRequest {
                if ($Method -ne 'GET') { throw "Unexpected $Method $Uri" }
                if ($Uri -notlike '*page=2*') {
                    return @{ value = @(); '@odata.nextLink' = "https://graph.microsoft.com/$($Uri -replace '\?.*')?page=2" }
                }
                if ($Uri -like '*/depOnboardingSettings[?]*') { return @{ value = @(@{ id = 'token-2' }) } }
                return @{ value = @(@{ id = 'existing-id'; displayName = 'Test'; name = 'Test'; '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration' }) }
            } -ModuleName IntuneHydrationKit
        }

        It '<Command> should skip the object' -ForEach @(
            @{ Command = 'Import-HydrationAutopilotProfile' }
            @{ Command = 'Import-HydrationEnrollmentStatusPage' }
            @{ Command = 'Import-HydrationDevicePreparationPolicy' }
            @{ Command = 'Import-HydrationDepEnrollmentProfile' }
        ) {
            $result = InModuleScope IntuneHydrationKit -Parameters @{ Command = $Command } {
                & $Command -Template ([pscustomobject]@{ displayName = 'Test'; name = 'Test'; description = 'Test' }) -ProfileName 'Test' -TemplateBaseName 'Test' -Confirm:$false
            }

            $result.Action | Should -Be 'Skipped'
            $result.Id | Should -Be 'existing-id'
        }
    }

    Context 'Throttle retry on enrollment lookups' {
        BeforeEach {
            Mock Start-Sleep -ModuleName IntuneHydrationKit
            Mock Test-HydrationKitObject { $true } -ModuleName IntuneHydrationKit
            Mock Test-GraphResourceExists { $true } -ModuleName IntuneHydrationKit
        }

        It '<Command> should retry the lookup after HTTP 429 and skip the existing object' -ForEach @(
            @{ Command = 'Import-HydrationAutopilotProfile' }
            @{ Command = 'Import-HydrationDevicePreparationPolicy' }
            @{ Command = 'Import-HydrationDepEnrollmentProfile' }
        ) {
            $script:listAttempts = 0
            Mock Invoke-MgGraphRequest {
                if ($Method -ne 'GET') { throw "Unexpected $Method $Uri" }
                $script:listAttempts++
                if ($script:listAttempts -eq 1) {
                    $exception = [System.Exception]::new('Too many requests')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                }
                if ($Uri -like '*depOnboardingSettings' -and $Uri -notlike '*enrollmentProfiles*') {
                    return @{ value = @(@{ id = 'token-1' }) }
                }
                return @{
                    value = @(
                        @{
                            id            = 'existing-id'
                            displayName   = 'Test'
                            name          = 'Test'
                            description   = 'Imported by Intune Hydration Kit'
                            '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'
                        }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $invokeParams = @{
                Template         = [pscustomobject]@{ displayName = 'Test'; name = 'Test'; description = 'Test'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile' }
                ProfileName      = 'Test'
                TemplateBaseName = 'Test'
                Confirm          = $false
            }
            if ($Command -eq 'Import-HydrationDepEnrollmentProfile') {
                $invokeParams.DepTokens = @(@{ id = 'token-1' })
            }

            $result = InModuleScope IntuneHydrationKit -Parameters @{ Command = $Command; InvokeParams = $invokeParams } {
                & $Command @InvokeParams
            }

            $result.Action | Should -Be 'Skipped'
            $result.Id | Should -Be 'existing-id'
            $script:listAttempts | Should -BeGreaterThan 1
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 1 -Exactly
        }
    }

    Context 'WhatIf Support' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Autopilot-Profile.json'; Name = 'Windows-Autopilot-Profile.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile", "displayName": "Test Profile", "outOfBoxExperienceSetting": {}}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should not call POST when WhatIf is specified' {
            Import-IntuneEnrollmentProfile -Platform Windows -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST'
            } -Times 0
        }

        It 'Should return WouldCreate action when WhatIf is specified' {
            $result = Import-IntuneEnrollmentProfile -Platform Windows -WhatIf

            $result[0].Action | Should -Be 'WouldCreate'
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $script:deleteEnrollmentTemplateDir = Join-Path ([System.IO.Path]::GetTempPath()) "IHK-EnrollmentDelete-$([guid]::NewGuid().ToString('N'))"
            New-Item -Path $script:deleteEnrollmentTemplateDir -ItemType Directory -Force | Out-Null
            $script:deleteEnrollmentWindowsTemplateFile = Join-Path $script:deleteEnrollmentTemplateDir 'Windows-Autopilot-Profile.json'
            $script:deleteEnrollmentMacTemplateFile = Join-Path $script:deleteEnrollmentTemplateDir 'macOS-DEP-Profile.json'
            '{"displayName":"Profile 1"}' | Set-Content -Path $script:deleteEnrollmentWindowsTemplateFile -Encoding utf8
            '{"displayName":"macOS DEP Profile"}' | Set-Content -Path $script:deleteEnrollmentMacTemplateFile -Encoding utf8

            Mock Get-FilteredTemplates {
                @(Get-Item -Path $script:deleteEnrollmentWindowsTemplateFile)
            } -ModuleName IntuneHydrationKit
            # Return a HashSet that contains all test profile names
            Mock Get-TemplateDisplayNames {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                @('Profile 1', 'Hydration Profile', 'Manual Profile', 'ESP 1', 'Policy 1', 'macOS DEP Profile') | ForEach-Object { [void]$names.Add($_) }
                return $names
            } -ModuleName IntuneHydrationKit
        }

        AfterAll {
            Remove-Item -Path $script:deleteEnrollmentTemplateDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'Should list existing Autopilot profiles when RemoveExisting is specified' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles*') {
                    return @{
                        value = @(
                            @{ id = 'profile-1'; displayName = 'Profile 1'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -RemoveExisting -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles*'
            }
        }

        It 'Should list existing ESP profiles when RemoveExisting is specified' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations*') {
                    return @{
                        value = @(
                            @{ id = 'esp-1'; displayName = 'ESP 1'; description = 'Imported by Intune Hydration Kit'; '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -RemoveExisting -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations*'
            }
        }

        It 'Should not delete non-ESP enrollment configurations from the ESP endpoint' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*deviceEnrollmentConfigurations*') {
                    return @{
                        value = @(
                            @{
                                id            = 'limit-config-1'
                                displayName   = 'ESP 1'
                                description   = 'Imported by Intune Hydration Kit'
                                '@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration'
                            }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -RemoveExisting -WhatIf

            $espDeletes = @($result | Where-Object { $_.Action -eq 'WouldDelete' -and $_.Type -eq 'EnrollmentStatusPage' })
            $espDeletes | Should -BeNullOrEmpty
        }

        It 'Should list existing device preparation policies when RemoveExisting is specified' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like "*configurationPolicies*enrollment*") {
                    return @{
                        value = @(
                            @{ id = 'policy-1'; name = 'Policy 1'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -RemoveExisting -WhatIf

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like "*configurationPolicies*enrollment*"
            }
        }

        It 'Should only delete profiles with hydration marker' {
            Mock Test-HydrationKitObject {
                param($Description)
                return $Description -like '*Imported by Intune Hydration Kit*'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*windowsAutopilotDeploymentProfiles*') {
                    return @{
                        value = @(
                            @{ id = 'profile-1'; displayName = 'Hydration Profile'; description = 'Imported by Intune Hydration Kit' },
                            @{ id = 'profile-2'; displayName = 'Manual Profile'; description = 'Created manually' }
                        )
                    }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -RemoveExisting -WhatIf

            $deletedProfiles = $result | Where-Object { $_.Action -eq 'WouldDelete' -and $_.Type -eq 'AutopilotDeploymentProfile' }
            $deletedProfiles.Count | Should -Be 1
            $deletedProfiles[0].Name | Should -Be 'Hydration Profile'
        }

        It 'Should delete token-scoped macOS DEP profiles when platform scope is macOS' {
            Mock Get-FilteredTemplates {
                @(Get-Item -Path $script:deleteEnrollmentMacTemplateFile)
            } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Uri -like '*windowsAutopilotDeploymentProfiles*' -or
                    $Uri -like '*deviceEnrollmentConfigurations*' -or
                    $Uri -like '*configurationPolicies*enrollment*') {
                    throw 'Windows enrollment endpoint should not be queried'
                }

                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles*') {
                    return @{
                        value = @(
                            @{ id = 'mac-profile-1'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = 'macOS DEP Profile'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'mac-profile-2'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = 'Manual macOS DEP Profile'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }

                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings?*') {
                    return @{
                        value = @(
                            @{ id = 'token-1'; displayName = 'DEP Token 1' }
                        )
                    }
                }

                if ($Method -eq 'DELETE' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles/mac-profile-1') {
                    return $null
                }

                if ($Method -eq 'POST' -and $Uri -like '*$batch') {
                    $Body.requests | Should -HaveCount 1
                    $Body.requests[0].method | Should -Be 'DELETE'
                    $Body.requests[0].url | Should -Be '/deviceManagement/depOnboardingSettings/token-1/enrollmentProfiles/mac-profile-1'
                    return @{
                        responses = @(
                            @{ id = '1'; status = 204; body = $null }
                        )
                    }
                }

                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform macOS -RemoveExisting

            $deletedProfiles = @($result | Where-Object { $_.Action -eq 'Deleted' -and $_.Type -eq 'MacOSDEPEnrollmentProfile' })
            $deletedProfiles | Should -HaveCount 1
            $deletedProfiles[0].Name | Should -Be 'macOS DEP Profile'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0 -ParameterFilter {
                $Uri -like '*windowsAutopilotDeploymentProfiles*' -or
                $Uri -like '*deviceEnrollmentConfigurations*' -or
                $Uri -like '*configurationPolicies*enrollment*'
            }
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*$batch'
            }
        }

        It 'Should delete macOS DEP profiles from a later page of tokens and profiles' {
            Mock Invoke-MgGraphRequest {
                if ($Method -eq 'POST') {
                    $script:deletedUrls = @($Body.requests.url)
                    return @{ responses = @($Body.requests | ForEach-Object { @{ id = $_.id; status = 204 } }) }
                }
                if ($Uri -like '*/enrollmentProfiles/*') {
                    return @{ id = 'mac-profile-2'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = 'macOS DEP Profile'; description = 'Imported by Intune Hydration Kit' }
                }
                if ($Uri -notlike '*page=2*') {
                    return @{ value = @(); '@odata.nextLink' = "https://graph.microsoft.com/$($Uri -replace '\?.*')?page=2" }
                }
                if ($Uri -like '*/depOnboardingSettings[?]*') { return @{ value = @(@{ id = 'token-2'; displayName = 'Token 2' }) } }
                return @{ value = @(@{ id = 'mac-profile-2'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = 'macOS DEP Profile'; description = 'Imported by Intune Hydration Kit' }) }
            } -ModuleName IntuneHydrationKit
            $script:deletedUrls = @()

            $result = Import-IntuneEnrollmentProfile -Platform macOS -RemoveExisting -Confirm:$false

            @($result | Where-Object Action -EQ 'Deleted').Name | Should -Be 'macOS DEP Profile'
            $script:deletedUrls | Should -Be '/deviceManagement/depOnboardingSettings/token-2/enrollmentProfiles/mac-profile-2'
        }

        It 'Should skip macOS DEP delete when no macOS enrollment templates exist' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                throw "Graph should not be queried without scoped macOS template names"
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform macOS -RemoveExisting

            $skippedProfiles = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Type -eq 'MacOSDEPEnrollmentProfile' })
            $skippedProfiles | Should -HaveCount 1
            $skippedProfiles[0].Status | Should -BeLike '*No macOS enrollment templates found*'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should delete token-scoped iOS DEP profiles without deleting macOS profiles when platform scope is iOS' {
            $iosTemplateFile = Join-Path $script:deleteEnrollmentTemplateDir 'iOS-ADE-Enrollment-Profile.json'
            '{"@odata.type":"#microsoft.graph.depIOSEnrollmentProfile","displayName":"iOS ADE Profile"}' | Set-Content -Path $iosTemplateFile -Encoding utf8
            Mock Get-FilteredTemplates {
                @(Get-Item -Path $iosTemplateFile)
            }.GetNewClosure() -ModuleName IntuneHydrationKit
            Mock Get-TemplateDisplayNames {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                [void]$names.Add('iOS ADE Profile')
                return $names
            } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Uri -like '*windowsAutopilotDeploymentProfiles*' -or
                    $Uri -like '*deviceEnrollmentConfigurations*' -or
                    $Uri -like '*configurationPolicies*enrollment*') {
                    throw 'Windows enrollment endpoint should not be queried'
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles*') {
                    $Uri | Should -Not -BeLike '*$select=*'
                    return @{
                        value = @(
                            @{ id = 'ios-profile-1'; '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile'; displayName = '[IHD] iOS ADE Profile'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'mac-profile-1'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = '[IHD] iOS ADE Profile'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'untyped-profile-1'; displayName = '[IHD] iOS ADE Profile'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings?*') {
                    return @{ value = @(@{ id = 'token-1'; displayName = 'ABM Token 1' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch') {
                    $Body.requests | Should -HaveCount 1
                    $Body.requests[0].method | Should -Be 'DELETE'
                    $Body.requests[0].url | Should -Be '/deviceManagement/depOnboardingSettings/token-1/enrollmentProfiles/ios-profile-1'
                    return @{ responses = @(@{ id = '1'; status = 204; body = $null }) }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform iOS -RemoveExisting)

            $deletedProfiles = @($result | Where-Object { $_.Action -eq 'Deleted' -and $_.Type -eq 'IOSDEPEnrollmentProfile' })
            $deletedProfiles | Should -HaveCount 1
            $deletedProfiles[0].Name | Should -Be '[IHD] iOS ADE Profile'
        }

        It 'Should skip iOS DEP delete when no iOS enrollment templates exist' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                throw "Graph should not be queried without scoped iOS template names"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform iOS -RemoveExisting)

            $skippedProfiles = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Type -eq 'IOSDEPEnrollmentProfile' })
            $skippedProfiles | Should -HaveCount 1
            $skippedProfiles[0].Status | Should -BeLike '*No iOS enrollment templates found*'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should delete both macOS and iOS DEP profiles with one depOnboardingSettings enumeration' {
            $script:depSettingsGets = 0
            $macTemplateFile = $script:deleteEnrollmentMacTemplateFile
            $iosTemplateFile = Join-Path $script:deleteEnrollmentTemplateDir 'iOS-ADE-Enrollment-Profile.json'
            '{"@odata.type":"#microsoft.graph.depIOSEnrollmentProfile","displayName":"iOS ADE Profile"}' | Set-Content -Path $iosTemplateFile -Encoding utf8
            Mock Get-FilteredTemplates {
                param($Platform)
                if ($Platform -contains 'macOS' -and $Platform -notcontains 'iOS') {
                    return @(Get-Item -Path $macTemplateFile)
                }
                if ($Platform -contains 'iOS' -and $Platform -notcontains 'macOS') {
                    return @(Get-Item -Path $iosTemplateFile)
                }
                return @(Get-Item -Path $macTemplateFile, $iosTemplateFile)
            }.GetNewClosure() -ModuleName IntuneHydrationKit
            Mock Get-TemplateDisplayNames {
                param($TemplateFiles)
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($f in @($TemplateFiles)) {
                    $parsed = Get-Content -Path $f.FullName -Raw | ConvertFrom-Json
                    if ($parsed.displayName) { [void]$names.Add([string]$parsed.displayName) }
                }
                return $names
            } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-1/enrollmentProfiles*') {
                    return @{
                        value = @(
                            @{ id = 'mac-profile-1'; '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = '[IHD] macOS DEP Profile'; description = 'Imported by Intune Hydration Kit' }
                            @{ id = 'ios-profile-1'; '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile'; displayName = '[IHD] iOS ADE Profile'; description = 'Imported by Intune Hydration Kit' }
                        )
                    }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings?*') {
                    $script:depSettingsGets++
                    return @{ value = @(@{ id = 'token-1'; displayName = 'ABM Token 1' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*$batch') {
                    return @{ responses = @($Body.requests | ForEach-Object { @{ id = $_.id; status = 204; body = $null } }) }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform @('macOS', 'iOS') -RemoveExisting)

            $script:depSettingsGets | Should -Be 1
            @($result | Where-Object { $_.Action -eq 'Deleted' -and $_.Type -eq 'MacOSDEPEnrollmentProfile' }) | Should -HaveCount 1
            @($result | Where-Object { $_.Action -eq 'Deleted' -and $_.Type -eq 'IOSDEPEnrollmentProfile' }) | Should -HaveCount 1
        }

        It 'Should preserve object name and ID when Windows enrollment marker verification fails during delete' {
            Mock Get-GraphPagedResults {
                param($Uri)
                if ($Uri -like '*windowsAutopilotDeploymentProfiles*') {
                    return @([PSCustomObject]@{ id = 'ap-unverified-1'; displayName = '[IHD] Profile 1' })
                }
                return @()
            } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                $ex = [System.Exception]::new('Too many requests')
                $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                throw [System.Management.Automation.ErrorRecord]::new($ex, 'Throttle', 'LimitsExceeded', $null)
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform Windows -RemoveExisting -WarningAction SilentlyContinue)

            $failed = @($result | Where-Object { $_.Action -eq 'Failed' -and $_.Type -eq 'AutopilotDeploymentProfile' })
            $failed | Should -HaveCount 1
            $failed[0].Name | Should -Be '[IHD] Profile 1'
            $failed[0].Id | Should -Be 'ap-unverified-1'
            $failed[0].HttpStatus | Should -Be 429
            $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        }
    }

    Context 'Error Handling' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Autopilot-Profile.json'; Name = 'Windows-Autopilot-Profile.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile", "displayName": "Test Profile", "outOfBoxExperienceSetting": {}}'
            } -ModuleName IntuneHydrationKit
        }

        It 'Should handle API errors gracefully' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                if ($Method -eq 'POST') { throw "API Error" }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result[0].Action | Should -Be 'Failed'
        }

        It 'Should return empty array when no templates found' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -BeNullOrEmpty
        }

        It 'Should skip templates with missing @odata.type' {
            Mock Get-Content {
                '{"displayName": "Invalid Template", "description": "Missing odata type"}'
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeLike '*Missing @odata.type*'
        }
    }

    Context 'Platform Filtering' {
        It 'Should pass platform parameter to Get-FilteredTemplates' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows

            Should -Invoke Get-FilteredTemplates -ModuleName IntuneHydrationKit -ParameterFilter {
                $Platform -contains 'Windows'
            }
        }

        It 'Should request enrollment templates without duplicating the word template in ResourceType' {
            Mock Get-FilteredTemplates { @() } -ModuleName IntuneHydrationKit

            Import-IntuneEnrollmentProfile -Platform Windows -WarningAction SilentlyContinue

            Should -Invoke Get-FilteredTemplates -ModuleName IntuneHydrationKit -ParameterFilter {
                $ResourceType -eq 'enrollment'
            }
        }
    }

    Context 'Create Mode - Apple ADE token lookup' {
        It 'Should look up the DEP token once and skip every ADE profile with one message when no token exists' {
            Mock Get-FilteredTemplates {
                @(
                    [PSCustomObject]@{
                        FullName = 'TestPath\macOS-ADE-Enrollment-Profile.json'
                        Name     = 'macOS-ADE-Enrollment-Profile.json'
                    },
                    [PSCustomObject]@{
                        FullName = 'TestPath\iOS-ADE-Enrollment-Profile.json'
                        Name     = 'iOS-ADE-Enrollment-Profile.json'
                    }
                )
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                param($Path)
                if ($Path -like '*macOS*') {
                    return '{"@odata.type":"#microsoft.graph.depMacOSEnrollmentProfile","displayName":"macOS ADE Enrollment Profile"}'
                }
                return '{"@odata.type":"#microsoft.graph.depIOSEnrollmentProfile","displayName":"iOS and iPadOS ADE Enrollment Profile"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @() }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform @('macOS', 'iOS'))

            $result | Should -HaveCount 2
            $result.Action | Sort-Object -Unique | Should -Be 'Skipped'
            $result.Status | Sort-Object -Unique | Should -Be 'No DEP token configured'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*'
            }
            Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Message -like '*No Apple Business Manager (DEP) token configured*'
            }
        }

        It 'Should reuse a resolved DEP token for both macOS and iOS ADE profiles' {
            Mock Get-FilteredTemplates {
                @(
                    [PSCustomObject]@{
                        FullName = 'TestPath\macOS-ADE-Enrollment-Profile.json'
                        Name     = 'macOS-ADE-Enrollment-Profile.json'
                    },
                    [PSCustomObject]@{
                        FullName = 'TestPath\iOS-ADE-Enrollment-Profile.json'
                        Name     = 'iOS-ADE-Enrollment-Profile.json'
                    }
                )
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                param($Path)
                if ($Path -like '*macOS*') {
                    return '{"@odata.type":"#microsoft.graph.depMacOSEnrollmentProfile","displayName":"macOS ADE Enrollment Profile"}'
                }
                return '{"@odata.type":"#microsoft.graph.depIOSEnrollmentProfile","displayName":"iOS and iPadOS ADE Enrollment Profile"}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles*') {
                    return @{ value = @() }
                }
                if ($Method -eq 'GET' -and $Uri -like '*depOnboardingSettings*') {
                    return @{ value = @(@{ id = 'token-abm-1'; displayName = 'ABM Token' }) }
                }
                if ($Method -eq 'POST' -and $Uri -like '*depOnboardingSettings/token-abm-1/enrollmentProfiles') {
                    return @{ id = 'ade-profile-1' }
                }
                throw "Unexpected Graph request: $Method $Uri"
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneEnrollmentProfile -Platform @('macOS', 'iOS'))

            $result | Should -HaveCount 2
            $result.Action | Sort-Object -Unique | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/depOnboardingSettings'
            }
        }
    }

    Context 'Result Structure' {
        BeforeEach {
            Mock Get-FilteredTemplates {
                @([PSCustomObject]@{ FullName = 'TestPath\Windows-Autopilot-Profile.json'; Name = 'Windows-Autopilot-Profile.json' })
            } -ModuleName IntuneHydrationKit

            Mock Get-Content {
                '{"@odata.type": "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile", "displayName": "Test Profile", "outOfBoxExperienceSetting": {}}'
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET') { return @{ value = @() } }
                return @{ id = 'profile-123'; displayName = 'Test Profile' }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return results with correct structure' {
            $result = Import-IntuneEnrollmentProfile -Platform Windows

            $result | Should -Not -BeNullOrEmpty
            $result[0].Name | Should -Be '[IHD] Test Profile'
            $result[0].Type | Should -Be 'AutopilotDeploymentProfile'
            $result[0].Id | Should -Be 'profile-123'
            $result[0].Action | Should -Be 'Created'
        }
    }
}
