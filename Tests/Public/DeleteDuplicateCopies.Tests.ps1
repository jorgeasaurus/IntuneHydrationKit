#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Get-Module -Name IntuneHydrationKit -All | Remove-Module -Force -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Delete mode removes all same-named hydration duplicates in a single run' {
    BeforeEach {
        Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
    }

    It 'Import-IntuneConditionalAccessPolicy deletes all disabled duplicates while skipping an enabled copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'ca-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $templateDir -ChildPath 'Block legacy authentication.json'), '{"displayName":"Block legacy authentication","state":"disabled"}')

        $script:caListCallCount = 0
        Mock Get-GraphPagedResults {
            param($ProcessItems)
            $script:caListCallCount++
            $items = if ($script:caListCallCount -eq 1) {
                @(
                    @{ id = 'ca-enabled'; displayName = '[IHD] Block legacy authentication'; state = 'enabled' }
                    @{ id = 'ca-disabled-1'; displayName = '[IHD] Block legacy authentication'; state = 'disabled' }
                    @{ id = 'ca-disabled-2'; displayName = '[IHD] Block legacy authentication'; state = 'disabled' }
                    @{ id = 'ca-disabled-2'; displayName = '[IHD] Block legacy authentication'; state = 'disabled' }
                )
            } else {
                @(
                    @{ id = 'ca-enabled'; displayName = '[IHD] Block legacy authentication'; state = 'enabled' }
                )
            }
            if ($ProcessItems) {
                & $ProcessItems $items
            }
            return $items
        } -ModuleName IntuneHydrationKit

        $script:deletedCaIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedCaIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'ConditionalAccessPolicy' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneConditionalAccessPolicy -TemplatePath $templateDir -RemoveExisting)

        @($script:deletedCaIds) | Should -Be @('ca-disabled-1', 'ca-disabled-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
        @($results | Where-Object { $_.Action -eq 'Skipped' }) | Should -HaveCount 1
    }

    It 'Import-IntuneNotificationTemplate deletes all same-named prefixed copies in a single run' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'notif-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $templateDir -ChildPath 'Noncompliant.json'), '{"displayName":"Device Noncompliant"}')

        Mock Get-GraphPagedResults {
            param($ProcessItems)
            $items = @(
                @{ id = 'notif-1'; displayName = '[IHD] Device Noncompliant' }
                @{ id = 'notif-2'; displayName = '[IHD] Device Noncompliant' }
                @{ id = 'notif-bare'; displayName = 'Device Noncompliant' }
            )
            if ($ProcessItems) {
                & $ProcessItems $items
            }
            return $items
        } -ModuleName IntuneHydrationKit

        $script:deletedNotifUris = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'DELETE') {
                $script:deletedNotifUris.Add($Uri)
                return @{}
            }
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneNotificationTemplate -TemplatePath $templateDir -RemoveExisting)

        @($script:deletedNotifUris) | Should -Be @(
            'beta/deviceManagement/notificationMessageTemplates/notif-1',
            'beta/deviceManagement/notificationMessageTemplates/notif-2'
        )
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }

    It 'Import-IntuneDeviceFilter deletes all tagged duplicates while keeping an untagged copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'filter-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText(
            (Join-Path -Path $templateDir -ChildPath 'Windows-Filters.json'),
            '{"filters":[{"displayName":"Windows Physical Devices","platform":"windows10AndLater","rule":"(device.manufacturer -ne \"VMware\")"}]}'
        )

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/assignmentFilters?*') {
                return @{
                    value             = @(
                        @{ id = 'filter-admin'; displayName = '[IHD] Windows Physical Devices'; description = 'Admin filter without marker' }
                        @{ id = 'filter-1'; displayName = '[IHD] Windows Physical Devices'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'filter-2'; displayName = '[IHD] Windows Physical Devices'; description = 'Imported by Intune Hydration Kit' }
                    )
                    '@odata.nextLink' = $null
                }
            }
            return @{}
        } -ModuleName IntuneHydrationKit

        $script:deletedFilterIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedFilterIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'DeviceFilter' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneDeviceFilter -TemplatePath $templateDir -Platform 'Windows' -RemoveExisting)

        @($script:deletedFilterIds) | Should -Be @('filter-1', 'filter-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }

    It 'Import-IntuneCompliancePolicy deletes all tagged duplicates while keeping an untagged copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'compliance-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText(
            (Join-Path -Path $templateDir -ChildPath 'Windows-Compliance.json'),
            '{"@odata.type":"#microsoft.graph.windows10CompliancePolicy","displayName":"Windows Compliance","description":"Windows compliance"}'
        )

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceCompliancePolicies?*') {
                return @{
                    value             = @(
                        @{ id = 'comp-admin'; displayName = '[IHD] Windows Compliance'; description = 'Manual policy' }
                        @{ id = 'comp-1'; displayName = '[IHD] Windows Compliance'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'comp-2'; displayName = '[IHD] Windows Compliance'; description = 'Imported by Intune Hydration Kit' }
                    )
                    '@odata.nextLink' = $null
                }
            }
            return @{ value = @(); '@odata.nextLink' = $null }
        } -ModuleName IntuneHydrationKit

        $script:deletedComplianceIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedComplianceIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'CompliancePolicy' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneCompliancePolicy -TemplatePath $templateDir -Platform 'Windows' -RemoveExisting)

        @($script:deletedComplianceIds) | Should -Be @('comp-1', 'comp-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }

    It 'Import-IntuneAppProtectionPolicy deletes all tagged duplicates while keeping an untagged copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'mam-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText(
            (Join-Path -Path $templateDir -ChildPath 'MAM-iOS.json'),
            '{"@odata.type":"#microsoft.graph.iosManagedAppProtection","displayName":"iOS App Protection","description":"iOS MAM"}'
        )

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceAppManagement/iosManagedAppProtections') {
                return @{
                    value             = @(
                        @{ id = 'mam-admin'; displayName = '[IHD] iOS App Protection'; description = 'Manual MAM' }
                        @{ id = 'mam-1'; displayName = '[IHD] iOS App Protection'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'mam-2'; displayName = '[IHD] iOS App Protection'; description = 'Imported by Intune Hydration Kit' }
                    )
                    '@odata.nextLink' = $null
                }
            }
            return @{ value = @(); '@odata.nextLink' = $null }
        } -ModuleName IntuneHydrationKit

        $script:deletedMamIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedMamIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'AppProtection' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneAppProtectionPolicy -TemplatePath $templateDir -Platform 'iOS' -RemoveExisting)

        @($script:deletedMamIds) | Should -Be @('mam-1', 'mam-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }

    It 'Import-IntuneMobileApp deletes all tagged duplicates while keeping an untagged copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'app-dups/macOS'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText(
            (Join-Path -Path $templateDir -ChildPath 'MicrosoftEdge.json'),
            '{"@odata.type":"#microsoft.graph.macOSMicrosoftEdgeApp","displayName":"Microsoft Edge"}'
        )

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -like 'beta/deviceAppManagement/mobileApps?*') {
                return @{
                    value             = @(
                        @{ id = 'app-admin'; displayName = 'Microsoft Edge - [IHD]'; notes = 'Manual app' }
                        @{ id = 'app-1'; displayName = 'Microsoft Edge - [IHD]'; notes = 'Imported by Intune Hydration Kit' }
                        @{ id = 'app-2'; displayName = 'Microsoft Edge - [IHD]'; notes = 'Imported by Intune Hydration Kit' }
                    )
                    '@odata.nextLink' = $null
                }
            }
            return @{}
        } -ModuleName IntuneHydrationKit

        $script:deletedAppIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedAppIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'MobileApp' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneMobileApp -TemplatePath (Join-Path -Path $TestDrive -ChildPath 'app-dups') -Platform 'macOS' -RemoveExisting)

        @($script:deletedAppIds) | Should -Be @('app-1', 'app-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }

    It 'Import-IntuneWindowsUpdatePolicy deletes all tagged duplicates while keeping an untagged copy of the same name' {
        $templateDir = Join-Path -Path $TestDrive -ChildPath 'winupd-dups'
        [System.IO.Directory]::CreateDirectory($templateDir) | Out-Null
        [System.IO.File]::WriteAllText(
            (Join-Path -Path $templateDir -ChildPath 'Windows-Feature-Update-25H2.json'),
            '{"@odata.type":"#microsoft.graph.windowsFeatureUpdateProfile","displayName":"Windows 11 25H2 Feature Update","featureUpdateVersion":"Windows 11, version 25H2"}'
        )

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/windowsFeatureUpdateProfiles') {
                return @{
                    value             = @(
                        @{ id = 'fu-admin'; displayName = '[IHD] Windows 11 25H2 Feature Update'; description = 'Manual feature update' }
                        @{ id = 'fu-1'; displayName = '[IHD] Windows 11 25H2 Feature Update'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'fu-2'; displayName = '[IHD] Windows 11 25H2 Feature Update'; description = 'Imported by Intune Hydration Kit' }
                    )
                    '@odata.nextLink' = $null
                }
            }
            return @{ value = @(); '@odata.nextLink' = $null }
        } -ModuleName IntuneHydrationKit

        Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit

        $script:deletedWinUpdIds = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-GraphBatchOperation {
            param($Items)
            foreach ($item in $Items) {
                $script:deletedWinUpdIds.Add([string]$item.Id)
            }
            return @($Items | ForEach-Object {
                    New-HydrationResult -Name $_.Name -Type 'WindowsFeatureUpdateProfile' -Action 'Deleted' -Status 'Success'
                })
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $templateDir -Platform 'Windows' -RemoveExisting)

        @($script:deletedWinUpdIds) | Should -Be @('fu-1', 'fu-2')
        @($results | Where-Object { $_.Action -eq 'Deleted' }) | Should -HaveCount 2
    }
}
