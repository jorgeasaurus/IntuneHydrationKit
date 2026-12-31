#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    function script:New-Graph403Error {
        $exception = [System.Exception]::new('Access denied')
        $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 403 -Force
        $record = [System.Management.Automation.ErrorRecord]::new(
            $exception,
            'GraphForbidden',
            [System.Management.Automation.ErrorCategory]::PermissionDenied,
            $null
        )
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"Forbidden","message":"Insufficient privileges to read object"}}')
        return $record
    }
}

Describe 'Delete marker verification failures preserve structured Graph error details' {
    BeforeEach {
        Mock Get-MgContext {
            [pscustomobject]@{
                TenantId    = '00000000-0000-0000-0000-000000000001'
                Environment = 'Global'
            }
        } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            throw 'Batch delete must not be invoked when marker verification fails'
        } -ModuleName IntuneHydrationKit
    }

    It 'Should record structured 403 Failed result in Invoke-GroupBatchImport when marker verification fails' {
        $knownNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        [void]$knownNames.Add('Intune - Windows 11 Devices')

        Mock Get-GraphPagedResults {
            @([pscustomobject]@{ id = 'grp-403'; displayName = '[IHD] Intune - Windows 11 Devices' })
        } -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            throw (New-Graph403Error)
        } -ModuleName IntuneHydrationKit

        $results = @(InModuleScope IntuneHydrationKit -Parameters @{ Names = $knownNames } {
                Invoke-GroupBatchImport -GroupType 'Dynamic' -Delete -KnownNames $Names -WarningAction SilentlyContinue
            })

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be '[IHD] Intune - Windows 11 Devices'
        $failed[0].Id | Should -Be 'grp-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should record structured 403 Failed result in Import-IntuneAppProtectionPolicy when marker verification fails' {
        $dir = Join-Path $TestDrive 'mam-403'
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
        '{"@odata.type":"#microsoft.graph.iosManagedAppProtection","displayName":"iOS MAM Baseline"}' |
            Set-Content -Path (Join-Path $dir 'MAM-iOS.json') -Encoding utf8

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceAppManagement/iosManagedAppProtections') {
                return @{ value = @(@{ id = 'mam-403'; displayName = '[IHD] iOS MAM Baseline' }) }
            }
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceAppManagement/iosManagedAppProtections/mam-403') {
                throw (New-Graph403Error)
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneAppProtectionPolicy -TemplatePath $dir -Platform iOS -RemoveExisting -WarningAction SilentlyContinue)

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be '[IHD] iOS MAM Baseline'
        $failed[0].Id | Should -Be 'mam-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should record structured 403 Failed result in Import-IntuneCompliancePolicy when marker verification fails' {
        $dir = Join-Path $TestDrive 'comp-403'
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
        '{"@odata.type":"#microsoft.graph.windows10CompliancePolicy","displayName":"Windows Compliance Baseline"}' |
            Set-Content -Path (Join-Path $dir 'Windows-Compliance.json') -Encoding utf8

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            $uriText = [string]$Uri
            if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceManagement/deviceCompliancePolicies/comp-403') {
                throw (New-Graph403Error)
            }
            if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceManagement/deviceCompliancePolicies?')) {
                return @{ value = @(@{ id = 'comp-403'; displayName = '[IHD] Windows Compliance Baseline' }) }
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneCompliancePolicy -TemplatePath $dir -Platform Windows -RemoveExisting -WarningAction SilentlyContinue)

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be '[IHD] Windows Compliance Baseline'
        $failed[0].Id | Should -Be 'comp-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should record structured 403 Failed result in Import-IntuneDeviceFilter when marker verification fails' {
        $dir = Join-Path $TestDrive 'filter-403'
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
        '{"filters":[{"displayName":"Windows Laptops","description":"All Windows laptops","platform":"windows10AndLater","rule":"(device.osVersion -startsWith \"10.0\")"}]}' |
            Set-Content -Path (Join-Path $dir 'Windows-Filters.json') -Encoding utf8

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            $uriText = [string]$Uri
            if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceManagement/assignmentFilters/flt-403') {
                throw (New-Graph403Error)
            }
            if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceManagement/assignmentFilters?')) {
                return @{ value = @(@{ id = 'flt-403'; displayName = '[IHD] Windows Laptops' }) }
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneDeviceFilter -TemplatePath $dir -Platform Windows -RemoveExisting -WarningAction SilentlyContinue)

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be '[IHD] Windows Laptops'
        $failed[0].Id | Should -Be 'flt-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should record structured 403 Failed result in Import-IntuneMobileApp when marker verification fails' {
        $dir = Join-Path $TestDrive 'app-403/macOS'
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
        '{"@odata.type":"#microsoft.graph.macOSMicrosoftEdgeApp","displayName":"Microsoft Edge"}' |
            Set-Content -Path (Join-Path $dir 'MicrosoftEdge.json') -Encoding utf8

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            $uriText = [string]$Uri
            if ($Method -eq 'GET' -and $uriText -eq 'beta/deviceAppManagement/mobileApps/app-403') {
                throw (New-Graph403Error)
            }
            if ($Method -eq 'GET' -and $uriText.StartsWith('beta/deviceAppManagement/mobileApps?')) {
                return @{ value = @(@{ id = 'app-403'; displayName = 'Microsoft Edge - [IHD]' }) }
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneMobileApp -TemplatePath (Join-Path $TestDrive 'app-403') -Platform macOS -RemoveExisting -WarningAction SilentlyContinue)

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be 'Microsoft Edge - [IHD]'
        $failed[0].Id | Should -Be 'app-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }

    It 'Should record structured 403 Failed result in Import-IntuneWindowsUpdatePolicy when marker verification fails' {
        $dir = Join-Path $TestDrive 'winupd-403'
        New-Item -Path $dir -ItemType Directory -Force | Out-Null
        '{"@odata.type":"#microsoft.graph.windowsFeatureUpdateProfile","displayName":"Windows 11 25H2 Feature Update","featureUpdateVersion":"Windows 11, version 25H2"}' |
            Set-Content -Path (Join-Path $dir 'Windows-Feature-Update-25H2.json') -Encoding utf8

        Mock Invoke-MgGraphRequest {
            param($Method, $Uri)
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/windowsFeatureUpdateProfiles') {
                return @{ value = @(@{ id = 'fu-403'; displayName = '[IHD] Windows 11 25H2 Feature Update' }) }
            }
            if ($Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/windowsFeatureUpdateProfiles/fu-403') {
                throw (New-Graph403Error)
            }
            return @{ value = @() }
        } -ModuleName IntuneHydrationKit

        Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneWindowsUpdatePolicy -TemplatePath $dir -Platform Windows -RemoveExisting -WarningAction SilentlyContinue)

        $failed = @($results | Where-Object { $_.Action -eq 'Failed' })
        $failed | Should -HaveCount 1
        $failed[0].Name | Should -Be '[IHD] Windows 11 25H2 Feature Update'
        $failed[0].Id | Should -Be 'fu-403'
        $failed[0].HttpStatus | Should -Be 403
        $failed[0].ErrorCode | Should -Be 'Forbidden'
        $failed[0].Status | Should -BeLike '*Could not verify ownership; not deleted*'
        Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
    }
}
