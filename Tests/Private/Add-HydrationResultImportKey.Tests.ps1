#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-StepResult {
        param([string]$Name, [string]$ImportKey)

        $result = [pscustomobject]@{ Name = $Name; Action = 'WouldCreate'; Status = 'DryRun' }
        if ($ImportKey) {
            $result | Add-Member -NotePropertyName 'ImportKey' -NotePropertyValue $ImportKey
        }
        return $result
    }
}

Describe 'Add-HydrationResultImportKey' {
    It 'Should stamp results without an ImportKey and keep an existing one' {
        $first = New-StepResult -Name 'First'
        $kept = New-StepResult -Name 'Kept' -ImportKey 'mobileApps'

        $output = @(InModuleScope IntuneHydrationKit -Parameters @{ Results = @($first, $kept) } {
                $Results | Add-HydrationResultImportKey -ImportKey 'conditionalAccess'
            })

        $output[0].ImportKey | Should -BeExactly 'conditionalAccess'
        $output[1].ImportKey | Should -BeExactly 'mobileApps'
    }

    It 'Should pass every input through in order, unchanged when it is not a result object' {
        $hashtable = @{ Name = 'Hashtable' }
        $inputs = @((New-StepResult -Name 'First'), $hashtable, 'text', (New-StepResult -Name 'Last'))

        $output = @(InModuleScope IntuneHydrationKit -Parameters @{ Inputs = $inputs } {
                $Inputs | Add-HydrationResultImportKey -ImportKey 'deviceFilters'
            })

        $output | Should -HaveCount 4
        $output[0].Name | Should -BeExactly 'First'
        $output[1] | Should -Be $hashtable
        $hashtable.ContainsKey('ImportKey') | Should -BeFalse
        $output[2] | Should -BeExactly 'text'
        $output[3].ImportKey | Should -BeExactly 'deviceFilters'
    }
}

Describe 'Invoke-IntuneHydration import keys' {
    BeforeAll {
        Mock Connect-IntuneHydration -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-ObfuscatedTenantId { '12345678-****-****-****-123456789abc' } -ModuleName IntuneHydrationKit
        Mock Write-HydrationExecutionSummary { @{ Summary = @{ Failed = 0 } } } -ModuleName IntuneHydrationKit

        Mock Invoke-HydrationGroupStep { New-StepResult -Name "$GroupType group" } -ModuleName IntuneHydrationKit
        Mock Import-IntuneDeviceFilter { New-StepResult -Name 'filter' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneBaseline {
            $stepName = switch ($TemplateSetName) {
                'AppleUpdates' { 'appleUpdates' }
                'SecurityBaselines' { 'securityBaselines' }
                'EndpointPrivilegeManagement' { 'endpointPrivilegeManagement' }
                'MaintenanceWindows' { 'maintenanceWindows' }
                default { 'baseline' }
            }
            New-StepResult -Name $stepName
        } -ModuleName IntuneHydrationKit
        Mock Import-CISBaseline { New-StepResult -Name 'cis' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneCompliancePolicy { New-StepResult -Name 'compliance' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneNotificationTemplate { New-StepResult -Name 'notification' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneAppProtectionPolicy { New-StepResult -Name 'appProtection' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneEnrollmentProfile { New-StepResult -Name 'enrollment' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneCloudPki { New-StepResult -Name 'cloudPki' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneConditionalAccessPolicy {
            $null
            New-StepResult -Name 'conditionalAccess'
            New-StepResult -Name 'preset' -ImportKey 'presetKey'
        } -ModuleName IntuneHydrationKit
        Mock Import-IntuneWinGetApp { New-StepResult -Name 'winGet' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneMobileApp { New-StepResult -Name "mobileApp $($Platform -join ',')" } -ModuleName IntuneHydrationKit
        Mock Import-IntuneRemediation { New-StepResult -Name 'remediation' } -ModuleName IntuneHydrationKit
        Mock Import-IntuneWindowsUpdatePolicy { New-StepResult -Name 'windowsUpdate' } -ModuleName IntuneHydrationKit

        $script:Run = Invoke-IntuneHydration -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Create -All -WhatIf
    }

    It "Should give the '<Name>' result the import key '<ImportKey>'" -ForEach @(
        @{ Name = 'Dynamic group'; ImportKey = 'dynamicGroups' }
        @{ Name = 'Static group'; ImportKey = 'staticGroups' }
        @{ Name = 'filter'; ImportKey = 'deviceFilters' }
        @{ Name = 'baseline'; ImportKey = 'openIntuneBaseline' }
        @{ Name = 'cis'; ImportKey = 'cisBaselines' }
        @{ Name = 'appleUpdates'; ImportKey = 'appleUpdates' }
        @{ Name = 'securityBaselines'; ImportKey = 'securityBaselines' }
        @{ Name = 'endpointPrivilegeManagement'; ImportKey = 'endpointPrivilegeManagement' }
        @{ Name = 'maintenanceWindows'; ImportKey = 'maintenanceWindows' }
        @{ Name = 'compliance'; ImportKey = 'complianceTemplates' }
        @{ Name = 'notification'; ImportKey = 'notificationTemplates' }
        @{ Name = 'appProtection'; ImportKey = 'appProtection' }
        @{ Name = 'enrollment'; ImportKey = 'enrollmentProfiles' }
        @{ Name = 'cloudPki'; ImportKey = 'cloudPki' }
        @{ Name = 'conditionalAccess'; ImportKey = 'conditionalAccess' }
        @{ Name = 'preset'; ImportKey = 'presetKey' }
        @{ Name = 'winGet'; ImportKey = 'mobileApps' }
        @{ Name = 'mobileApp macOS'; ImportKey = 'mobileApps' }
        @{ Name = 'mobileApp Windows'; ImportKey = 'mobileApps' }
        @{ Name = 'remediation'; ImportKey = 'remediations' }
        @{ Name = 'windowsUpdate'; ImportKey = 'windowsUpdates' }
    ) {
        $results = @($script:Run.Results | Where-Object { $_.Name -eq $Name })

        $results | Should -HaveCount 1
        $results[0].ImportKey | Should -BeExactly $ImportKey
    }

    It 'Should keep one result per step result and drop nulls' {
        $script:Run.Results | Should -HaveCount 21
    }

    It 'Should use only import keys that the settings schema knows' {
        $schema = Get-Content -Path (Join-Path $PSScriptRoot '../../settings.schema.json') -Raw | ConvertFrom-Json
        $importKeys = @($schema.properties.imports.properties.PSObject.Properties.Name)

        $script:Run.Results.ImportKey | Where-Object { $_ -ne 'presetKey' } | ForEach-Object { $_ | Should -BeIn $importKeys }
    }
}
