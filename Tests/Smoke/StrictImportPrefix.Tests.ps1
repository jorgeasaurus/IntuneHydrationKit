#Requires -Modules Pester

# Hostile-tenant tests for the import prefix. Each object type runs its real import function against a
# fake tenant that already holds, per template, '[IHD] <Alpha>' with the hydration marker and '<Alpha>'
# with and without it, and per bare-only template '<Bravo>' with and without it (Conditional Access and
# notification templates carry no marker and are matched by name only). With the default prefix the
# control shows today's behaviour: create skips them, delete removes them. With '[smokeps] ' create
# makes its own objects, never reads a bare or '[IHD]' name, never writes to a pre-existing object, and
# delete (live and -WhatIf) touches only the objects that create made.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force
    . (Join-Path $PSScriptRoot '../../scripts/smoke/SmokeFakeTenant.ps1')

    $script:TemplatesRoot = Join-Path $PSScriptRoot '../../Templates'
    $script:SmokePrefix = '[smokeps] '
    $script:TenantId = '00000000-0000-0000-0000-000000000000'
    $script:SeedMarker = 'Seeded by the hostile tenant - Imported by Intune Hydration Kit'
    $script:Collections = @(
        'groups', 'servicePrincipals', 'subscribedSkus', 'identity/conditionalAccess/policies'
        'deviceManagement/assignmentFilters', 'deviceManagement/configurationPolicies', 'deviceManagement/deviceConfigurations'
        'deviceManagement/deviceCompliancePolicies', 'deviceManagement/compliancePolicies', 'deviceManagement/windowsDriverUpdateProfiles', 'deviceManagement/windowsFeatureUpdateProfiles'
        'deviceManagement/groupPolicyConfigurations', 'deviceManagement/intents', 'deviceManagement/deviceHealthScripts'
        'deviceManagement/deviceManagementScripts', 'deviceManagement/deviceComplianceScripts', 'deviceManagement/notificationMessageTemplates'
        'deviceManagement/windowsAutopilotDeploymentProfiles', 'deviceManagement/deviceEnrollmentConfigurations'
        'deviceManagement/depOnboardingSettings', 'deviceAppManagement/iosManagedAppProtections'
        'deviceAppManagement/androidManagedAppProtections', 'deviceAppManagement/managedAppPolicies', 'deviceAppManagement/mobileAppConfigurations'
    )

    function Set-TestImportPrefix {
        param([string]$Prefix)

        InModuleScope IntuneHydrationKit -Parameters @{ Prefix = $Prefix } {
            $script:ImportPrefix = $Prefix
            $script:StrictImportPrefix = $Prefix -cne '[IHD] '
        }
    }

    function Write-HostileTemplate {
        # Writes a template file, copied from a bundled template (-From) or given whole (-Template), with -Set applied.
        param([string]$Path, [string]$From, [hashtable]$Template, [hashtable]$Set = @{})

        $content = if ($From) {
            Get-Content -LiteralPath (Join-Path $script:TemplatesRoot $From) -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        } else {
            $Template
        }
        foreach ($key in $Set.Keys) {
            $content[$key] = $Set[$key]
        }
        $null = New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force
        $content | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $Path -Encoding utf8
    }

    function Add-HostileVariant {
        # Seeds the pre-existing objects for one set of templates and records their ids by variant.
        param([hashtable]$Tenant, [hashtable]$Set)

        $nameProperty = if ($Set.NameProperty) { $Set.NameProperty } else { 'displayName' }
        $variants = foreach ($name in $Set.Full) {
            @{ Name = "[IHD] $name"; Marked = $true; Kind = 'Prefixed' }
            @{ Name = $name; Marked = $true; Kind = 'Bare' }
            if (-not $Set.NameOnly) { @{ Name = $name; Marked = $false; Kind = 'BareUnmarked' } }
        }
        $variants = @($variants) + @(foreach ($name in $Set.BareOnly) {
                @{ Name = $name; Marked = $true; Kind = 'Bare' }
                if (-not $Set.NameOnly) { @{ Name = $name; Marked = $false; Kind = 'BareUnmarked' } }
            })

        foreach ($variant in $variants) {
            $object = @{}
            if ($Set.Shape) {
                foreach ($key in $Set.Shape.Keys) { $object[$key] = $Set.Shape[$key] }
            }
            $object[$nameProperty] = $variant.Name
            if (-not $Set.NameOnly) {
                $object['description'] = if ($variant.Marked) { $script:SeedMarker } else { 'Made by hand' }
            }
            $id = Add-HostileTenantObject -Tenant $Tenant -Collection $Set.Collection -Object $object -Seeded
            $Tenant.Variants[$variant.Kind].Add($id)
        }
    }

    function Get-HostileTypeTemplateName {
        param([hashtable]$Type)

        return @($Type.Sets | ForEach-Object { $_.Full; $_.BareOnly })
    }

    function Invoke-HostilePhase {
        param([hashtable]$Tenant, [string]$Prefix, [scriptblock]$Import, [string]$TemplatePath, [bool]$Delete, [bool]$DryRun)

        $start = $Tenant.Requests.Count
        $script:HostileTenant = $Tenant
        Set-TestImportPrefix -Prefix $Prefix
        try {
            # Keep hydration results only: some imports let a Graph response body (a created localized
            # notification message) escape into their output.
            $results = @(& $Import $TemplatePath $Delete $DryRun | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Action'] })
        } finally {
            Set-TestImportPrefix -Prefix '[IHD] '
        }
        $requests = @($Tenant.Requests | Select-Object -Skip $start)
        return @{ Results = $results; Requests = $requests }
    }

    function Invoke-HostileScenario {
        # Seeds a fresh tenant for one object type, then runs create, delete -WhatIf and delete with one prefix.
        param([hashtable]$Type, [string]$Prefix)

        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $templatePath = & $Type.Write $root
        $tenant = New-HostileTenant -Collection $script:Collections
        $tenant.Variants = @{
            Prefixed     = [System.Collections.Generic.List[string]]::new()
            Bare         = [System.Collections.Generic.List[string]]::new()
            BareUnmarked = [System.Collections.Generic.List[string]]::new()
        }
        foreach ($set in $Type.Sets) {
            if (-not $tenant.Collections.ContainsKey($set.Collection)) {
                $tenant.Collections[$set.Collection] = [System.Collections.Generic.List[hashtable]]::new()
            }
            Add-HostileVariant -Tenant $tenant -Set $set
        }
        if ($Type.SeedExtra) {
            & $Type.SeedExtra $tenant
        }

        $seededBefore = @{}
        foreach ($id in $tenant.SeededIds) {
            $seededBefore[$id] = Get-HostileTenantObject -Tenant $tenant -Id $id | ConvertTo-Json -Depth 20 -Compress
        }

        $run = @{ Tenant = $tenant; SeededBefore = $seededBefore; TemplateNames = @(Get-HostileTypeTemplateName -Type $Type) }
        $run.Create = Invoke-HostilePhase -Tenant $tenant -Prefix $Prefix -Import $Type.Import -TemplatePath $templatePath -Delete $false -DryRun $false
        $run.CreatedIds = @($tenant.Collections.Values | ForEach-Object { $_ } | Where-Object { $_['id'] -like 'new-*' } | ForEach-Object { $_['id'] })
        $run.DeletePlan = Invoke-HostilePhase -Tenant $tenant -Prefix $Prefix -Import $Type.Import -TemplatePath $templatePath -Delete $true -DryRun $true
        $run.Delete = Invoke-HostilePhase -Tenant $tenant -Prefix $Prefix -Import $Type.Import -TemplatePath $templatePath -Delete $true -DryRun $false
        return $run
    }

    function Get-DeletedId {
        param([object[]]$Requests)

        return @($Requests | Where-Object { $_.Method -eq 'DELETE' } | ForEach-Object { ($_.Path -split '/')[-1] })
    }

    function Get-NameLookup {
        # Every name a request looked up by $filter (displayName eq '...' or name eq '...').
        param([object[]]$Requests)

        return @($Requests | Where-Object { $_.Filter } | ForEach-Object {
                foreach ($match in [regex]::Matches($_.Filter, "\b(?:displayName|name) eq '((?:[^']|'')*)'")) {
                    $match.Groups[1].Value -replace "''", "'"
                }
            })
    }

    $script:ObjectTypes = @{
        'dynamic groups'           = @{
            Sets   = @(@{ Collection = 'groups'; Shape = @{ groupTypes = @('DynamicMembership'); securityEnabled = $true; membershipRule = '(device.deviceOSType -eq "Windows")' }; Full = @('Hostile Dynamic Alpha'); BareOnly = @('Hostile Dynamic Bravo') })
            Write  = {
                param($Root)
                $groups = foreach ($name in 'Hostile Dynamic Alpha', 'Hostile Dynamic Bravo') {
                    @{ displayName = $name; description = 'Hostile dynamic group'; membershipRule = '(device.deviceOSType -eq "Windows")'; platform = 'All' }
                }
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile-Groups.json') -Template @{ groups = @($groups) }
                return $Root
            }
            Import = {
                param($Path, $Delete, $WhatIf)
                InModuleScope IntuneHydrationKit -Parameters @{ Path = $Path; Delete = $Delete; WhatIf = $WhatIf } {
                    Invoke-HydrationGroupStep -StepLabel 'Step 3' -GroupType 'Dynamic' -TemplatePath $Path -Platforms @('All') -RemoveExisting $Delete -WhatIfEnabled $WhatIf -WarningAction SilentlyContinue
                }
            }
        }
        'static groups'            = @{
            Sets      = @(@{ Collection = 'groups'; Shape = @{ securityEnabled = $true }; Full = @('Hostile Static Alpha', 'Windows Autopilot device preparation'); BareOnly = @('Hostile Static Bravo') })
            SeedExtra = { param($Tenant) $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'servicePrincipals' -Object @{ id = 'sp-intune-provisioning'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' } }
            Write     = {
                param($Root)
                $groups = @(
                    @{ displayName = 'Hostile Static Alpha'; description = 'Hostile static group'; platform = 'All' }
                    @{ displayName = 'Hostile Static Bravo'; description = 'Hostile static group'; platform = 'All' }
                    @{ displayName = 'Windows Autopilot device preparation'; description = 'Autopilot device preparation assignment group'; platform = 'Windows'; requiresServicePrincipalOwner = $true }
                )
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile-Groups.json') -Template @{ groups = $groups }
                return $Root
            }
            Import    = {
                param($Path, $Delete, $WhatIf)
                InModuleScope IntuneHydrationKit -Parameters @{ Path = $Path; Delete = $Delete; WhatIf = $WhatIf } {
                    Invoke-HydrationGroupStep -StepLabel 'Step 3b' -GroupType 'Static' -TemplatePath $Path -Platforms @('All') -RemoveExisting $Delete -WhatIfEnabled $WhatIf -WarningAction SilentlyContinue
                }
            }
        }
        'device filters'           = @{
            Sets   = @(@{ Collection = 'deviceManagement/assignmentFilters'; Shape = @{ platform = 'iOS'; rule = '(device.osVersion -startsWith "17")' }; Full = @('Hostile Filter Alpha'); BareOnly = @('Hostile Filter Bravo') })
            Write  = {
                param($Root)
                $filters = foreach ($name in 'Hostile Filter Alpha', 'Hostile Filter Bravo') {
                    @{ displayName = $name; description = 'Hostile filter'; platform = 'iOS'; rule = '(device.osVersion -startsWith "17")' }
                }
                Write-HostileTemplate -Path (Join-Path $Root 'iOS-Hostile-Filters.json') -Template @{ filters = @($filters) }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneDeviceFilter -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'OpenIntuneBaseline'       = @{
            # Charlie sits in a folder routed by name ('Settings Catalog'), the others under IntuneManagement (routed by @odata.type).
            Sets   = @(@{ Collection = 'deviceManagement/configurationPolicies'; NameProperty = 'name'; Shape = @{ technologies = 'mdm'; platforms = 'windows10' }; Full = @('Hostile OIB Alpha'); BareOnly = @('Hostile OIB Bravo', 'Hostile OIB Charlie') })
            Write  = {
                param($Root)
                $source = Get-ChildItem -Path (Join-Path $script:TemplatesRoot 'OpenIntuneBaseline/WINDOWS/IntuneManagement/SettingsCatalog') -Filter '*.json' -File | Sort-Object Name | Select-Object -First 1
                $from = 'OpenIntuneBaseline/WINDOWS/IntuneManagement/SettingsCatalog/' + $source.Name
                foreach ($name in 'Hostile OIB Alpha', 'Hostile OIB Bravo') {
                    Write-HostileTemplate -Path (Join-Path $Root "WINDOWS/IntuneManagement/SettingsCatalog/$name.json") -From $from -Set @{ name = $name }
                }
                Write-HostileTemplate -Path (Join-Path $Root 'WINDOWS/Settings Catalog/Hostile OIB Charlie.json') -From $from -Set @{ name = 'Hostile OIB Charlie' }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneBaseline -BaselinePath $Path -TenantId $script:TenantId -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'CIS baseline'             = @{
            Sets   = @(@{ Collection = 'deviceManagement/configurationPolicies'; NameProperty = 'name'; Shape = @{ technologies = 'mdm'; platforms = 'windows10' }; Full = @('Hostile CIS Alpha'); BareOnly = @('Hostile CIS Bravo') })
            Write  = {
                param($Root)
                foreach ($name in 'Hostile CIS Alpha', 'Hostile CIS Bravo') {
                    Write-HostileTemplate -Path (Join-Path $Root "7.0 - Visual Studio Benchmarks/$name.json") -From 'CISBaselines/7.0 - Visual Studio Benchmarks/Baseline - Visual Studio - Disable Copilot.json' -Set @{ name = $name }
                }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-CISBaseline -BaselinePath $Path -TenantId $script:TenantId -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'compliance policies'      = @{
            Sets   = @(@{ Collection = 'deviceManagement/deviceCompliancePolicies'; Shape = @{ '@odata.type' = '#microsoft.graph.iosCompliancePolicy' }; Full = @('Hostile Compliance Alpha'); BareOnly = @('Hostile Compliance Bravo') })
            Write  = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'iOS-Hostile-Alpha.json') -From 'Compliance/iOS-Compliance-Basic.json' -Set @{ displayName = 'Hostile Compliance Alpha' }
                Write-HostileTemplate -Path (Join-Path $Root 'iOS-Hostile-Bravo.json') -From 'Compliance/iOS-Compliance-Basic.json' -Set @{ displayName = 'Hostile Compliance Bravo' }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneCompliancePolicy -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'notification templates'   = @{
            Sets   = @(@{ Collection = 'deviceManagement/notificationMessageTemplates'; NameOnly = $true; Full = @('First Alert'); BareOnly = @('Hostile Alert Bravo') })
            Write  = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'First-Warning.json') -From 'Notifications/First-Warning.json'
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile-Bravo.json') -From 'Notifications/First-Warning.json' -Set @{ displayName = 'Hostile Alert Bravo' }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneNotificationTemplate -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'app protection policies'  = @{
            Sets   = @(@{ Collection = 'deviceAppManagement/iosManagedAppProtections'; Shape = @{ '@odata.type' = '#microsoft.graph.iosManagedAppProtection' }; Full = @('Hostile App Protection Alpha'); BareOnly = @('Hostile App Protection Bravo') })
            Write  = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile-Alpha-iOS.json') -From 'AppProtection/iOS-App-Protection.json' -Set @{ displayName = 'Hostile App Protection Alpha' }
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile-Bravo-iOS.json') -From 'AppProtection/iOS-App-Protection.json' -Set @{ displayName = 'Hostile App Protection Bravo' }
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneAppProtectionPolicy -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'Windows update policies'  = @{
            Sets      = @(@{ Collection = 'deviceManagement/windowsFeatureUpdateProfiles'; Shape = @{ '@odata.type' = '#microsoft.graph.windowsFeatureUpdateProfile'; featureUpdateVersion = 'Windows 11, version 25H2' }; Full = @('Hostile Feature Update Alpha'); BareOnly = @('Hostile Feature Update Bravo') })
            SeedExtra = {
                param($Tenant)
                $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'subscribedSkus' -Object @{
                    id = 'hostile-autopatch-sku'; skuPartNumber = 'SPE_E3'; capabilityStatus = 'Enabled'
                    servicePlans = @(@{ servicePlanName = 'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE'; provisioningStatus = 'Success' })
                }
            }
            Write     = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Hostile-Alpha.json') -From 'WindowsUpdates/Windows-Feature-Update-25H2.json' -Set @{ displayName = 'Hostile Feature Update Alpha' }
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Hostile-Bravo.json') -From 'WindowsUpdates/Windows-Feature-Update-26H2.json' -Set @{ displayName = 'Hostile Feature Update Bravo' }
                return $Root
            }
            Import    = { param($Path, $Delete, $WhatIf) Import-IntuneWindowsUpdatePolicy -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'Conditional Access'       = @{
            Sets   = @(@{ Collection = 'identity/conditionalAccess/policies'; NameOnly = $true; Shape = @{ state = 'disabled' }; Full = @('Block legacy authentication'); BareOnly = @('Hostile CA Bravo') })
            Write  = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'Block legacy authentication.json') -From 'ConditionalAccess/Block legacy authentication.json'
                Write-HostileTemplate -Path (Join-Path $Root 'Hostile CA Bravo.json') -From 'ConditionalAccess/Block legacy authentication.json'
                return $Root
            }
            Import = { param($Path, $Delete, $WhatIf) Import-IntuneConditionalAccessPolicy -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
        'enrollment profiles'      = @{
            Sets      = @(
                @{ Collection = 'deviceManagement/windowsAutopilotDeploymentProfiles'; Shape = @{ '@odata.type' = '#microsoft.graph.azureADWindowsAutopilotDeploymentProfile' }; Full = @('Default Autopilot Deployment Profile'); BareOnly = @('Hostile Autopilot Bravo') }
                @{ Collection = 'deviceManagement/deviceEnrollmentConfigurations'; Shape = @{ '@odata.type' = '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration' }; Full = @('Intune Default Enrollment Status Page'); BareOnly = @('Hostile ESP Bravo') }
                @{ Collection = 'deviceManagement/configurationPolicies'; NameProperty = 'name'; Shape = @{ technologies = 'enrollment'; platforms = 'windows10' }; Full = @('Windows Autopilot device preparation - User Driven'); BareOnly = @('Hostile device preparation Bravo') }
                @{ Collection = 'deviceManagement/depOnboardingSettings/token-1/enrollmentProfiles'; Shape = @{ '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile' }; Full = @('Hostile DEP Alpha'); BareOnly = @('Hostile DEP Bravo') }
                @{ Collection = 'deviceManagement/depOnboardingSettings/token-1/enrollmentProfiles'; Shape = @{ '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile' }; Full = @('Hostile iOS DEP Alpha'); BareOnly = @('Hostile iOS DEP Bravo') }
            )
            SeedExtra = {
                param($Tenant)
                $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/depOnboardingSettings' -Object @{ id = 'token-1'; displayName = 'Hostile DEP token' }
                $ihdPrepGroupId = Add-HostileTenantObject -Tenant $Tenant -Collection 'groups' -Object @{ displayName = '[IHD] Windows Autopilot device preparation'; description = $script:SeedMarker; securityEnabled = $true } -Seeded
                $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'groups' -Object @{ displayName = 'Windows Autopilot device preparation'; description = $script:SeedMarker; securityEnabled = $true } -Seeded
                $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'groups' -Object @{ id = 'smoke-device-preparation-group'; displayName = '[smokeps] Windows Autopilot device preparation'; description = $script:SeedMarker; securityEnabled = $true }
                foreach ($policy in @($Tenant.Collections['deviceManagement/configurationPolicies'])) {
                    if ($policy['name'] -eq '[IHD] Windows Autopilot device preparation - User Driven') {
                        $policy['enrollmentTimeDeviceMembershipTargets'] = @(@{ targetType = 'staticSecurityGroup'; targetId = $ihdPrepGroupId })
                    }
                }
            }
            Write     = {
                param($Root)
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Autopilot-Profile.json') -From 'Enrollment/Windows-Autopilot-Profile.json'
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Hostile-Autopilot-Bravo.json') -From 'Enrollment/Windows-Autopilot-Profile.json' -Set @{ displayName = 'Hostile Autopilot Bravo' }
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-ESP-Profile.json') -From 'Enrollment/Windows-ESP-Profile.json'
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Hostile-ESP-Bravo.json') -From 'Enrollment/Windows-ESP-Profile.json' -Set @{ displayName = 'Hostile ESP Bravo' }
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Autopilot-Device-Preparation-UserDriven.json') -From 'Enrollment/Windows-Autopilot-Device-Preparation-UserDriven.json'
                Write-HostileTemplate -Path (Join-Path $Root 'Windows-Hostile-DevicePreparation-Bravo.json') -From 'Enrollment/Windows-Autopilot-Device-Preparation-UserDriven.json' -Set @{ name = 'Hostile device preparation Bravo' }
                foreach ($name in 'Hostile DEP Alpha', 'Hostile DEP Bravo') {
                    $template = @{ '@odata.type' = '#microsoft.graph.depMacOSEnrollmentProfile'; displayName = $name; description = 'Hostile macOS DEP profile'; requiresUserAuthentication = $false }
                    Write-HostileTemplate -Path (Join-Path $Root "macOS-$($name -replace ' ', '-').json") -Template $template
                }
                foreach ($name in 'Hostile iOS DEP Alpha', 'Hostile iOS DEP Bravo') {
                    $template = @{ '@odata.type' = '#microsoft.graph.depIOSEnrollmentProfile'; displayName = $name; description = 'Hostile iOS DEP profile'; requiresUserAuthentication = $false }
                    Write-HostileTemplate -Path (Join-Path $Root "iOS-$($name -replace ' ', '-').json") -Template $template
                }
                return $Root
            }
            Import    = { param($Path, $Delete, $WhatIf) Import-IntuneEnrollmentProfile -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }
        }
    }

    Mock Invoke-MgGraphRequest { Invoke-HostileTenantRequest -Tenant $script:HostileTenant -Method $Method -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
    Mock Get-MgContext { [pscustomobject]@{ Environment = 'Global' } } -ModuleName IntuneHydrationKit
    Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
    Mock Start-Sleep {} -ModuleName IntuneHydrationKit
}

Describe 'Import prefix against a hostile tenant: <TypeName>' -ForEach @(
    @{ TypeName = 'dynamic groups' }
    @{ TypeName = 'static groups' }
    @{ TypeName = 'device filters' }
    @{ TypeName = 'OpenIntuneBaseline' }
    @{ TypeName = 'CIS baseline' }
    @{ TypeName = 'compliance policies' }
    @{ TypeName = 'notification templates' }
    @{ TypeName = 'app protection policies' }
    @{ TypeName = 'Windows update policies' }
    @{ TypeName = 'Conditional Access' }
    @{ TypeName = 'enrollment profiles' }
) {
    Context 'Control: the default prefix [IHD]' {
        BeforeAll {
            $script:Run = Invoke-HostileScenario -Type $script:ObjectTypes[$TypeName] -Prefix '[IHD] '
            # Types without a marker field: a bare name may be an admin's own object, so delete leaves it.
            $script:NameOnlyType = [bool]@($script:ObjectTypes[$TypeName].Sets | Where-Object { $_.NameOnly })
        }

        It 'Should skip every template as already existing because of the [IHD] and bare objects' {
            $script:Run.Create.Results | Should -HaveCount $script:Run.TemplateNames.Count
            foreach ($result in $script:Run.Create.Results) {
                $result.Action | Should -BeExactly 'Skipped' -Because "'$($result.Name)' already exists in the tenant"
                $result.Status | Should -BeLike '*already exists*'
            }
            @($script:Run.Create.Requests | Where-Object { $_.Method -ne 'GET' }) | Should -HaveCount 0
        }

        It 'Should plan to delete the [IHD] objects and only the bare objects that carry the marker' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name)

            foreach ($name in $script:Run.TemplateNames) {
                if ($script:NameOnlyType) {
                    $planned | Should -Not -Contain $name -Because 'nothing proves the kit created it'
                } else {
                    $planned | Should -Contain $name -Because 'a bare-named object with the marker is a delete candidate'
                }
            }
            @($planned | Where-Object { $_ -like '`[IHD`] *' }).Count | Should -BeGreaterThan 0
            @($script:Run.DeletePlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete the [IHD] objects and only the bare objects that carry the marker' {
            $deleted = Get-DeletedId -Requests $script:Run.Delete.Requests

            foreach ($id in $script:Run.Tenant.Variants.Prefixed) {
                $deleted | Should -Contain $id
            }
            foreach ($id in $script:Run.Tenant.Variants.Bare) {
                if ($script:NameOnlyType) { $deleted | Should -Not -Contain $id } else { $deleted | Should -Contain $id }
            }
        }

        It 'Should handle every request it was sent' {
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }

    Context 'Strict: the prefix [smokeps]' {
        BeforeAll {
            $script:Run = Invoke-HostileScenario -Type $script:ObjectTypes[$TypeName] -Prefix $script:SmokePrefix
        }

        It 'Should create every template anew with the prefix' {
            $script:Run.Create.Results | Should -HaveCount $script:Run.TemplateNames.Count
            foreach ($result in $script:Run.Create.Results) {
                $result.Action | Should -BeExactly 'Created' -Because "'$($result.Name)' ($($result.Status)) must not match a pre-existing object"
                $result.Name | Should -BeLike '`[smokeps`] *'
            }
            $creates = @(Get-HostileTenantCreate -Tenant $script:Run.Tenant -Requests $script:Run.Create.Requests)
            $creates | Should -HaveCount $script:Run.TemplateNames.Count
            foreach ($create in $creates) {
                $create.Name | Should -BeLike '`[smokeps`] *' -Because "POST $($create.Path) creates a smoke object"
            }
        }

        It 'Should look up only prefixed names' {
            foreach ($name in (Get-NameLookup -Requests $script:Run.Create.Requests)) {
                $name | Should -BeLike '`[smokeps`] *'
            }
        }

        It 'Should not write to or reference a pre-existing object during create' {
            @($script:Run.Create.Requests | Where-Object Method -In @('PATCH', 'PUT', 'DELETE')) | Should -HaveCount 0
            Get-HostileTenantWrite -Tenant $script:Run.Tenant -Id $script:Run.Tenant.SeededIds | Should -HaveCount 0
        }

        It 'Should plan to delete only the objects the create made' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete')

            $planned | Should -HaveCount $script:Run.CreatedIds.Count
            $planned.Name | ForEach-Object { $_ | Should -BeLike '`[smokeps`] *' }
            @($script:Run.DeletePlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete exactly the objects the create made' {
            $deleted = Get-DeletedId -Requests $script:Run.Delete.Requests

            @($deleted | Sort-Object) | Should -Be @($script:Run.CreatedIds | Sort-Object)
            @($script:Run.Delete.Requests | Where-Object Method -In @('PATCH', 'PUT', 'POST')) | Should -HaveCount 0
        }

        It 'Should leave every pre-existing object as it was' {
            foreach ($id in $script:Run.Tenant.SeededIds) {
                $now = Get-HostileTenantObject -Tenant $script:Run.Tenant -Id $id
                $now | Should -Not -BeNullOrEmpty -Because "pre-existing object $id must survive the run"
                ($now | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $script:Run.SeededBefore[$id]
            }
        }

        It 'Should handle every request it was sent' {
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }
}

Describe "A marked '[SMOKEPS] X' next to an unmarked '[smokeps] X' with the prefix [smokeps]: <TypeName>" -ForEach @(
    @{ TypeName = 'device filters' }
    @{ TypeName = 'compliance policies' }
    @{ TypeName = 'app protection policies' }
    @{ TypeName = 'Windows update policies' }
) {
    # These imports key existing objects by name and keep the marked one per name. Names that differ only in
    # case must not share an entry, or the marked variant stands in for the run's own name on create and delete.
    BeforeAll {
        $type = $script:ObjectTypes[$TypeName]
        $set = $type.Sets[0]
        $script:TemplateName = "$script:SmokePrefix$($set.Full[0])"
        $templatePath = & $type.Write (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        $tenant = New-HostileTenant -Collection $script:Collections
        if ($type.SeedExtra) {
            & $type.SeedExtra $tenant
        }
        $script:Seeded = @{}
        foreach ($seed in @(
                @{ Kind = 'HandMade'; Name = $script:TemplateName; Description = 'Made by hand' }
                @{ Kind = 'Variant'; Name = "[SMOKEPS] $($set.Full[0])"; Description = $script:SeedMarker }
            )) {
            $object = @{} + $set.Shape
            $object['displayName'] = $seed.Name
            $object['description'] = $seed.Description
            $script:Seeded[$seed.Kind] = Add-HostileTenantObject -Tenant $tenant -Collection $set.Collection -Object $object -Seeded
        }
        $script:Create = Invoke-HostilePhase -Tenant $tenant -Prefix $script:SmokePrefix -Import $type.Import -TemplatePath $templatePath -Delete $false -DryRun $false
        $script:Delete = Invoke-HostilePhase -Tenant $tenant -Prefix $script:SmokePrefix -Import $type.Import -TemplatePath $templatePath -Delete $true -DryRun $false
        $script:CaseTenant = $tenant
    }

    It 'Should create its own object instead of skipping because of the variant' {
        $result = @($script:Create.Results | Where-Object { $_.Name -ceq $script:TemplateName })

        $result | Should -HaveCount 1
        $result[0].Action | Should -BeExactly 'Created'
    }

    It 'Should neither write to nor delete the variant or the hand-made object' {
        foreach ($id in $script:Seeded.Values) {
            @($script:CaseTenant.Requests | Where-Object Method -NE 'GET' | Where-Object { $_.Path -like "*$id*" }) | Should -HaveCount 0
            Get-HostileTenantObject -Tenant $script:CaseTenant -Id $id | Should -Not -BeNullOrEmpty
        }
        $script:CaseTenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'Device preparation with the prefix [smokeps]' {
    BeforeAll {
        $type = $script:ObjectTypes['enrollment profiles']
        $script:Run = Invoke-HostileScenario -Type $type -Prefix $script:SmokePrefix
        $script:Assignment = @($script:Run.Create.Requests | Where-Object { $_.Path -like '*/setEnrollmentTimeDeviceMembershipTarget' })
    }

    It 'Should look up only the device preparation group with the prefix' {
        $groupLookups = @($script:Run.Create.Requests | Where-Object { $_.Path -eq 'groups' -and $_.Filter })

        $groupLookups | Should -HaveCount 1
        $groupLookups[0].Filter | Should -BeExactly "displayName eq '[smokeps] Windows Autopilot device preparation'"
    }

    It "Should assign the run's own group to the policy it created" {
        $script:Assignment | Should -HaveCount 1
        $script:Assignment[0].Path | Should -BeLike 'deviceManagement/configurationPolicies/new-*/setEnrollmentTimeDeviceMembershipTarget'
        $script:Assignment[0].Body.enrollmentTimeDeviceMembershipTargets[0].targetId | Should -BeExactly 'smoke-device-preparation-group'
    }

    It "Should not assign '[SMOKEPS] Windows Autopilot device preparation', which Graph's name filter also returns" {
        $root = Join-Path $TestDrive 'device-preparation-case-variant'
        Write-HostileTemplate -Path (Join-Path $root 'Windows-Autopilot-Device-Preparation-UserDriven.json') -From 'Enrollment/Windows-Autopilot-Device-Preparation-UserDriven.json'
        $tenant = New-HostileTenant -Collection $script:Collections
        # Listed first, so it is the first match of the case-insensitive name filter.
        $variantId = Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = '[SMOKEPS] Windows Autopilot device preparation'; description = $script:SeedMarker; securityEnabled = $true } -Seeded
        $null = Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ id = 'smoke-device-preparation-group'; displayName = '[smokeps] Windows Autopilot device preparation'; description = $script:SeedMarker; securityEnabled = $true }
        $import = { param($Path, $Delete, $WhatIf) Import-IntuneEnrollmentProfile -TemplatePath $Path -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue }

        $run = Invoke-HostilePhase -Tenant $tenant -Prefix $script:SmokePrefix -Import $import -TemplatePath $root -Delete $false -DryRun $false
        $assignment = @($run.Requests | Where-Object { $_.Path -like '*/setEnrollmentTimeDeviceMembershipTarget' })

        $assignment | Should -HaveCount 1
        $assignment[0].Body.enrollmentTimeDeviceMembershipTargets[0].targetId | Should -BeExactly 'smoke-device-preparation-group'
        Get-HostileTenantWrite -Tenant $tenant -Id $variantId | Should -HaveCount 0
        $tenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'The write check of the hostile-tenant tests' {
    It 'Should report a write whose body names a pre-existing object below level 20' {
        # A settings catalog body nests children deeper than 20 levels; put the seeded id at level 25.
        $tenant = New-HostileTenant -Collection $script:Collections
        $seededId = Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = 'Hostile Deep Group' } -Seeded
        $body = @{ id = $seededId }
        foreach ($level in 1..25) { $body = @{ children = @($body) } }
        $tenant.Requests.Add(@{ Method = 'POST'; Path = 'deviceManagement/configurationPolicies'; Body = $body })

        $writes = @(Get-HostileTenantWrite -Tenant $tenant -Id $tenant.SeededIds)

        $writes | Should -HaveCount 1
        "$($writes[0].Method) $($writes[0].Path)" | Should -BeExactly 'POST deviceManagement/configurationPolicies'
    }
}

Describe 'New-IntuneStaticGroup and New-IntuneDynamicGroup against a hostile tenant' {
    BeforeAll {
        # The static group exists as '[IHD] <name>' and '<name>', the dynamic group only bare, both marked.
        function Invoke-StandaloneGroupRun {
            param([string]$Prefix)

            $tenant = New-HostileTenant -Collection $script:Collections
            $null = Add-HostileTenantObject -Tenant $tenant -Collection 'servicePrincipals' -Object @{ id = 'sp-intune-provisioning'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }
            $staticIds = @(
                Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = '[IHD] Hostile Standalone Static'; description = $script:SeedMarker; securityEnabled = $true } -Seeded
                Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = 'Hostile Standalone Static'; description = $script:SeedMarker; securityEnabled = $true } -Seeded
            )
            $dynamicId = Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = 'Hostile Standalone Dynamic'; description = $script:SeedMarker; groupTypes = @('DynamicMembership') } -Seeded

            $script:HostileTenant = $tenant
            Set-TestImportPrefix -Prefix $Prefix
            try {
                $static = New-IntuneStaticGroup -DisplayName 'Hostile Standalone Static' -RequiresServicePrincipalOwner
                $dynamic = New-IntuneDynamicGroup -DisplayName 'Hostile Standalone Dynamic' -MembershipRule '(device.deviceOSType -eq "Windows")'
            } finally {
                Set-TestImportPrefix -Prefix '[IHD] '
            }
            return @{ Tenant = $tenant; Static = $static; Dynamic = $dynamic; StaticIds = $staticIds; DynamicId = $dynamicId }
        }
    }

    It 'Control: should reuse the pre-existing groups and add the owner to one of them' {
        $run = Invoke-StandaloneGroupRun -Prefix '[IHD] '

        $run.Static.Action | Should -BeExactly 'Updated'
        $run.Static.Id | Should -BeIn $run.StaticIds
        $run.Dynamic.Action | Should -BeExactly 'Skipped'
        $run.Dynamic.Id | Should -BeExactly $run.DynamicId
        @($run.Tenant.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq "groups/$($run.Static.Id)/owners/`$ref" }) | Should -HaveCount 1
    }

    It 'Should skip the group on a second run, because the owner is in place' {
        $tenant = New-HostileTenant -Collection $script:Collections
        $null = Add-HostileTenantObject -Tenant $tenant -Collection 'servicePrincipals' -Object @{ id = 'sp-intune-provisioning'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }
        $script:HostileTenant = $tenant

        $first = New-IntuneStaticGroup -DisplayName 'Hostile Standalone Static' -RequiresServicePrincipalOwner
        $writes = @($tenant.Requests | Where-Object Method -NE 'GET').Count
        $second = New-IntuneStaticGroup -DisplayName 'Hostile Standalone Static' -RequiresServicePrincipalOwner

        $first.Status | Should -BeExactly 'Created with service principal owner'
        $second.Action | Should -BeExactly 'Skipped'
        $second.Status | Should -BeExactly 'Group already exists with correct owner'
        @($tenant.Requests | Where-Object Method -NE 'GET') | Should -HaveCount $writes
        $tenant.Unhandled | Should -HaveCount 0
    }

    It 'Strict: should create its own groups and leave the pre-existing ones alone' {
        $run = Invoke-StandaloneGroupRun -Prefix $script:SmokePrefix

        $run.Static.Action | Should -BeExactly 'Created'
        $run.Static.Name | Should -BeExactly '[smokeps] Hostile Standalone Static'
        $run.Dynamic.Action | Should -BeExactly 'Created'
        $run.Dynamic.Name | Should -BeExactly '[smokeps] Hostile Standalone Dynamic'
        foreach ($name in (Get-NameLookup -Requests $run.Tenant.Requests)) {
            $name | Should -BeLike '`[smokeps`] *'
        }
        foreach ($write in @($run.Tenant.Requests | Where-Object Method -NE 'GET')) {
            foreach ($id in $run.Tenant.SeededIds) {
                $write.Path | Should -Not -BeLike "*$id*"
            }
        }
        $run.Tenant.Unhandled | Should -HaveCount 0
    }

    It "Strict: should not add the owner to '[SMOKEPS] Hostile Standalone Static', which Graph's name filter also returns" {
        $tenant = New-HostileTenant -Collection $script:Collections
        $null = Add-HostileTenantObject -Tenant $tenant -Collection 'servicePrincipals' -Object @{ id = 'sp-intune-provisioning'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }
        $variantId = Add-HostileTenantObject -Tenant $tenant -Collection 'groups' -Object @{ displayName = '[SMOKEPS] Hostile Standalone Static'; description = $script:SeedMarker; securityEnabled = $true } -Seeded

        $script:HostileTenant = $tenant
        Set-TestImportPrefix -Prefix $script:SmokePrefix
        try {
            $static = New-IntuneStaticGroup -DisplayName 'Hostile Standalone Static' -RequiresServicePrincipalOwner
        } finally {
            Set-TestImportPrefix -Prefix '[IHD] '
        }

        $static.Action | Should -BeExactly 'Created'
        $static.Name | Should -BeExactly '[smokeps] Hostile Standalone Static'
        $static.Id | Should -Not -BeExactly $variantId
        @($tenant.Requests | Where-Object { $_.Method -ne 'GET' -and $_.Path -like "*$variantId*" }) | Should -HaveCount 0
        $tenant.Unhandled | Should -HaveCount 0
    }
}
