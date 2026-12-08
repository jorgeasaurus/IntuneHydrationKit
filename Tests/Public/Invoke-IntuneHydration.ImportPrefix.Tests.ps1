#Requires -Modules Pester

# The import prefix from options.importPrefix or -ImportPrefix, end to end through Invoke-IntuneHydration
# against the hostile fake tenant: a custom prefix makes the run strict, every run without one goes back
# to '[IHD] ' with today's matching, and a custom prefix shows in the settings summary and both reports.

BeforeAll {
    $script:ModuleRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:ModuleRoot 'IntuneHydrationKit.psd1') -Force
    . (Join-Path $script:ModuleRoot 'scripts/smoke/SmokeFakeTenant.ps1')

    $script:TenantId = '00000000-0000-0000-0000-000000000000'
    $script:Marker = 'Seeded - Imported by Intune Hydration Kit'
    $script:FilterName = (Get-Content -Path (Join-Path $script:ModuleRoot 'Templates/Filters/iOS-Filters.json') -Raw | ConvertFrom-Json).filters[0].displayName
    $script:Collections = @(
        'groups', 'servicePrincipals', 'subscribedSkus', 'identity/conditionalAccess/policies'
        'deviceManagement/assignmentFilters', 'deviceManagement/notificationMessageTemplates'
    )

    function New-PrefixTestTenant {
        # The tenant already holds '[IHD] X' and 'X' for one filter, the notification template and one Conditional Access template.
        $tenant = New-HostileTenant -Collection $script:Collections
        foreach ($name in "[IHD] $script:FilterName", $script:FilterName) {
            $null = Add-HostileTenantObject -Tenant $tenant -Collection 'deviceManagement/assignmentFilters' -Object @{ displayName = $name; description = $script:Marker; platform = 'iOS' } -Seeded
        }
        foreach ($name in '[IHD] First Alert', 'First Alert') {
            $null = Add-HostileTenantObject -Tenant $tenant -Collection 'deviceManagement/notificationMessageTemplates' -Object @{ displayName = $name } -Seeded
        }
        foreach ($name in '[IHD] Block legacy authentication', 'Block legacy authentication') {
            $null = Add-HostileTenantObject -Tenant $tenant -Collection 'identity/conditionalAccess/policies' -Object @{ displayName = $name; state = 'disabled' } -Seeded
        }
        return $tenant
    }

    function New-PrefixTestSettingsFile {
        param([string]$ImportPrefix, [string]$ReportFolder)

        $options = @{ dryRun = $false; create = $true; delete = $false; force = $true; verbose = $false }
        if ($ImportPrefix) {
            $options['importPrefix'] = $ImportPrefix
        }
        $path = Join-Path $TestDrive "settings-$([guid]::NewGuid().ToString('N')).json"
        @{
            tenant         = @{ tenantId = $script:TenantId }
            authentication = @{ mode = 'interactive'; environment = 'Global' }
            options        = $options
            imports        = @{
                dynamicGroups = $false; staticGroups = $false; deviceFilters = $true; openIntuneBaseline = $false
                complianceTemplates = $false; appProtection = $false; notificationTemplates = $true
                enrollmentProfiles = $false; conditionalAccess = $true; mobileApps = $false; cisBaselines = $false
            }
            platforms      = @('iOS')
            reporting      = @{ outputPath = $ReportFolder; formats = @('markdown', 'json') }
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding utf8
        return $path
    }

    function Invoke-PrefixTestRun {
        # Runs the module against a fresh hostile tenant and returns the run, the tenant and the reports.
        param([hashtable]$Arguments)

        $script:HostileTenant = New-PrefixTestTenant
        $script:InformationLines = [System.Collections.Generic.List[string]]::new()
        $run = Invoke-IntuneHydration @Arguments -WarningAction SilentlyContinue
        $reportFolder = Split-Path -Path $run.ReportPath -Parent
        return @{
            Run      = $run
            Results  = @($run.Results | Where-Object { $_.PSObject.Properties['Action'] })
            Tenant   = $script:HostileTenant
            Markdown = Get-Content -LiteralPath $run.ReportPath -Raw
            Json     = Get-Content -LiteralPath (Join-Path $reportFolder 'Hydration-Summary.json') -Raw | ConvertFrom-Json -AsHashtable
            Summary  = @($script:InformationLines)
        }
    }

    function Get-SeededWrite {
        param([hashtable]$Tenant)

        return @($Tenant.Requests | Where-Object { $_.Method -ne 'GET' } | Where-Object {
                $write = $_
                @($Tenant.SeededIds | Where-Object { $write.Path -like "*$_*" }).Count -gt 0
            })
    }

    Mock Invoke-MgGraphRequest { Invoke-HostileTenantRequest -Tenant $script:HostileTenant -Method $Method -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
    Mock Get-MgContext { [pscustomobject]@{ Environment = 'Global'; TenantId = $script:TenantId } } -ModuleName IntuneHydrationKit
    Mock Connect-IntuneHydration {} -ModuleName IntuneHydrationKit
    Mock Test-IntunePrerequisites {} -ModuleName IntuneHydrationKit
    Mock Initialize-HydrationLogging {} -ModuleName IntuneHydrationKit
    Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
    Mock Start-Sleep {} -ModuleName IntuneHydrationKit
    Mock Write-Information { $script:InformationLines.Add([string]$MessageData) } -ModuleName IntuneHydrationKit
}

Describe 'The -ImportPrefix parameter' {
    It 'Should be offered by <Command> in every parameter set but the console wizard, with the settings pattern' -ForEach @(
        @{ Command = 'Invoke-IntuneHydration' }
        @{ Command = 'Invoke-IntuneHydration.ps1' }
    ) {
        $commandInfo = if ($Command -like '*.ps1') { Get-Command (Join-Path $script:ModuleRoot $Command) } else { Get-Command $Command }
        $parameter = $commandInfo.Parameters['ImportPrefix']
        $schema = Get-Content -Path (Join-Path $script:ModuleRoot 'settings.schema.json') -Raw | ConvertFrom-Json

        $parameter | Should -Not -BeNullOrEmpty
        $parameter.ParameterType | Should -Be ([string])
        @($parameter.ParameterSets.Keys | Sort-Object) | Should -Be @('AccessToken', 'Interactive', 'ServicePrincipal', 'SettingsFile')
        ($parameter.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidatePatternAttribute] }).RegexPattern |
            Should -BeExactly $schema.properties.options.properties.importPrefix.pattern
    }

    It "Should reject '<Prefix>'" -ForEach @(
        @{ Prefix = '[smoke-ps]' }
        @{ Prefix = 'smoke-ps ' }
        @{ Prefix = '[-smoke] ' }
        @{ Prefix = '[smoke ps] ' }
        @{ Prefix = '[abcdefghijklmnopqrst] ' }
        @{ Prefix = '[smoke-ps]  ' }
    ) {
        $settingsPath = New-PrefixTestSettingsFile -ReportFolder (Join-Path $TestDrive 'rejected')

        { Invoke-IntuneHydration -SettingsPath $settingsPath -ImportPrefix $Prefix } |
            Should -Throw -ErrorId 'ParameterArgumentValidationError,Invoke-IntuneHydration'
    }

    It "Should reject options.importPrefix '<Prefix>' in a settings file" -ForEach @(
        @{ Prefix = '[smoke-ps]' }
        @{ Prefix = 'IHD ' }
    ) {
        $settingsPath = New-PrefixTestSettingsFile -ImportPrefix $Prefix -ReportFolder (Join-Path $TestDrive 'rejected')

        { Import-HydrationSettings -Path $settingsPath } |
            Should -Throw -ErrorId 'SettingsLoadFailed,Import-HydrationSettings' -ExpectedMessage "*'root.options.importPrefix' does not match the required format*"
    }
}

Describe 'A run against a tenant that already holds [IHD] and bare objects' {
    Context 'options.importPrefix in the settings file' {
        BeforeAll {
            $script:Smoke = Invoke-PrefixTestRun -Arguments @{ SettingsPath = (New-PrefixTestSettingsFile -ImportPrefix '[smoke-ps] ' -ReportFolder (Join-Path $TestDrive 'smoke')) }
            $script:Default = Invoke-PrefixTestRun -Arguments @{ SettingsPath = (New-PrefixTestSettingsFile -ReportFolder (Join-Path $TestDrive 'default')) }
        }

        It 'Should create its own objects with the prefix and write to no pre-existing object' {
            foreach ($name in $script:FilterName, 'First Alert', 'Block legacy authentication') {
                $result = @($script:Smoke.Results | Where-Object Name -EQ "[smoke-ps] $name")
                $result | Should -HaveCount 1 -Because "the run makes its own '$name'"
                $result[0].Action | Should -BeExactly 'Created'
            }
            @($script:Smoke.Results | Where-Object Status -Like '*already exists*') | Should -HaveCount 0
            $script:Smoke.Results | ForEach-Object { $_.Name | Should -BeLike '`[smoke-ps`] *' }
            Get-SeededWrite -Tenant $script:Smoke.Tenant | Should -HaveCount 0
            $script:Smoke.Tenant.Unhandled | Should -HaveCount 0
        }

        It 'Should go back to [IHD] and skip the pre-existing objects on the next run without a prefix' {
            foreach ($name in $script:FilterName, 'First Alert', 'Block legacy authentication') {
                @($script:Default.Results | Where-Object { $_.Name -like "*$name" -and $_.Action -eq 'Skipped' }) | Should -HaveCount 1 -Because "today '$name' already exists"
            }
            @($script:Default.Results | Where-Object { $_.Name -like '`[smoke-ps`]*' }) | Should -HaveCount 0
            @($script:Default.Results | Where-Object Action -EQ 'Created' | Where-Object { $_.Name -notlike '`[IHD`] *' }) | Should -HaveCount 0
        }

        It 'Should show the custom prefix in the settings summary and both reports' {
            @($script:Smoke.Summary | Where-Object { $_ -like "*Import Prefix: '``[smoke-ps``] '*" }) | Should -HaveCount 1
            $script:Smoke.Markdown | Should -Match ([regex]::Escape('**Import Prefix:** `[smoke-ps] `'))
            $script:Smoke.Json['ImportPrefix'] | Should -BeExactly '[smoke-ps] '
        }

        It 'Should not mention a prefix in the summary or reports of a default run' {
            @($script:Default.Summary | Where-Object { $_ -like '*Import Prefix*' }) | Should -HaveCount 0
            $script:Default.Markdown | Should -Not -Match 'Import Prefix'
            $script:Default.Json.ContainsKey('ImportPrefix') | Should -BeFalse
        }
    }

    Context '-ImportPrefix' {
        It 'Should override options.importPrefix of the settings file' {
            $settingsPath = New-PrefixTestSettingsFile -ImportPrefix '[file-tag] ' -ReportFolder (Join-Path $TestDrive 'override')
            $run = Invoke-PrefixTestRun -Arguments @{ SettingsPath = $settingsPath; ImportPrefix = '[param-tag] ' }

            @($run.Results | Where-Object Action -EQ 'Created') | Should -Not -BeNullOrEmpty
            $run.Results | ForEach-Object { $_.Name | Should -BeLike '`[param-tag`] *' }
            $run.Json['ImportPrefix'] | Should -BeExactly '[param-tag] '
            Get-SeededWrite -Tenant $run.Tenant | Should -HaveCount 0
        }

        It "Should treat a case variant of the default, '[ihd] ' from the <Source>, as a custom prefix" -ForEach @(
            @{ Source = 'settings file'; FilePrefix = '[ihd] '; ParameterPrefix = $null }
            @{ Source = 'parameter'; FilePrefix = $null; ParameterPrefix = '[ihd] ' }
        ) {
            $arguments = @{ SettingsPath = (New-PrefixTestSettingsFile -ImportPrefix $FilePrefix -ReportFolder (Join-Path $TestDrive "case-$Source")); Delete = $true }
            if ($ParameterPrefix) { $arguments['ImportPrefix'] = $ParameterPrefix }

            $run = Invoke-PrefixTestRun -Arguments $arguments

            InModuleScope IntuneHydrationKit { $script:ImportPrefix } | Should -BeExactly '[ihd] '
            InModuleScope IntuneHydrationKit { $script:StrictImportPrefix } | Should -BeTrue
            $run.Json['ImportPrefix'] | Should -BeExactly '[ihd] '
            @($run.Summary | Where-Object { $_ -clike "*Import Prefix: '``[ihd``] '*" }) | Should -HaveCount 1
            @($run.Tenant.Requests | Where-Object Method -EQ 'DELETE') | Should -HaveCount 0 -Because "no pre-existing object is named exactly '[ihd] X'"
            Get-SeededWrite -Tenant $run.Tenant | Should -HaveCount 0
        }

        It 'Should apply in the <Set> parameter set' -ForEach @(
            @{ Set = 'Interactive'; SetArguments = @{ Interactive = $true } }
            @{ Set = 'AccessToken'; SetArguments = @{ AccessToken = (ConvertTo-SecureString -String ('x' * 24) -AsPlainText -Force) } }
            @{ Set = 'ServicePrincipal'; SetArguments = @{ ClientId = '11111111-1111-1111-1111-111111111111'; ClientSecret = (ConvertTo-SecureString -String ('y' * 12) -AsPlainText -Force) } }
        ) {
            $arguments = @{
                TenantId              = $script:TenantId
                Create                = $true
                DeviceFilters         = $true
                NotificationTemplates = $true
                ConditionalAccess     = $true
                Platform              = @('iOS')
                ReportOutputPath      = (Join-Path $TestDrive "parameters-$Set")
                ReportFormats         = @('markdown', 'json')
                ImportPrefix          = '[smoke-ps] '
            }
            foreach ($key in $SetArguments.Keys) { $arguments[$key] = $SetArguments[$key] }

            $run = Invoke-PrefixTestRun -Arguments $arguments

            @($run.Results | Where-Object Action -EQ 'Created') | Should -Not -BeNullOrEmpty
            @($run.Results | Where-Object Status -Like '*already exists*') | Should -HaveCount 0
            $run.Results | ForEach-Object { $_.Name | Should -BeLike '`[smoke-ps`] *' }
            Get-SeededWrite -Tenant $run.Tenant | Should -HaveCount 0
        }
    }
}
