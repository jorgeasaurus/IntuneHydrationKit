function New-HydrationWorkloadEntry {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$ImportKey,

        [Parameter(Mandatory)]
        [string]$SwitchName,

        [Parameter()]
        [AllowNull()]
        [string]$FilterKey,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$Platforms = @(),

        [Parameter()]
        [bool]$PlatformNeutral = $false,

        [Parameter(Mandatory)]
        [string]$StepLabel,

        [Parameter()]
        [string]$StepDescription = '',

        [Parameter()]
        [string]$CreateVerb = 'Importing',

        [Parameter()]
        [ValidateSet('Group', 'Import', 'MobileApps')]
        [string]$StepKind = 'Import',

        [Parameter()]
        [string]$Command = '',

        [Parameter()]
        [string]$GroupType = '',

        [Parameter()]
        [string]$TemplateSubPath = '',

        [Parameter()]
        [string]$TemplateSetName = '',

        [Parameter()]
        [bool]$RefreshToken = $false
    )

    return [pscustomobject]@{
        ImportKey       = $ImportKey
        SwitchName      = $SwitchName
        FilterKey       = $FilterKey
        Platforms       = $Platforms
        PlatformNeutral = $PlatformNeutral
        StepLabel       = $StepLabel
        StepDescription = $StepDescription
        CreateVerb      = $CreateVerb
        StepKind        = $StepKind
        Command         = $Command
        GroupType       = $GroupType
        TemplateSubPath = $TemplateSubPath
        TemplateSetName = $TemplateSetName
        RefreshToken    = $RefreshToken
    }
}

function Get-HydrationWorkloadCatalog {
    [CmdletBinding()]
    param()

    $allFour = @('Windows', 'macOS', 'iOS', 'Android')
    $allFive = @('Windows', 'macOS', 'iOS', 'Android', 'Linux')
    $winOnly = @('Windows')

    @(
        New-HydrationWorkloadEntry -ImportKey 'dynamicGroups' -SwitchName 'DynamicGroups' -FilterKey 'Groups' -Platforms $allFour -StepLabel 'Step 3' -StepKind 'Group' -GroupType 'Dynamic' -TemplateSubPath 'Templates/DynamicGroups'
        New-HydrationWorkloadEntry -ImportKey 'staticGroups' -SwitchName 'StaticGroups' -FilterKey 'Groups' -Platforms $allFour -StepLabel 'Step 3b' -StepKind 'Group' -GroupType 'Static' -TemplateSubPath 'Templates/StaticGroups'
        New-HydrationWorkloadEntry -ImportKey 'deviceFilters' -SwitchName 'DeviceFilters' -FilterKey 'DeviceFilters' -Platforms $allFour -StepLabel 'Step 4' -StepDescription 'Device Filters' -CreateVerb 'Creating' -Command 'Import-IntuneDeviceFilter' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'openIntuneBaseline' -SwitchName 'OpenIntuneBaseline' -FilterKey 'Baseline' -Platforms $allFour -StepLabel 'Step 5' -StepDescription 'OpenIntuneBaseline policies' -Command 'Import-IntuneBaseline'
        New-HydrationWorkloadEntry -ImportKey 'cisBaselines' -SwitchName 'CISBaselines' -FilterKey 'CISBaseline' -Platforms $allFive -StepLabel 'Step 5b' -StepDescription 'CIS Baseline policies' -Command 'Import-CISBaseline'
        New-HydrationWorkloadEntry -ImportKey 'appleUpdates' -SwitchName 'AppleUpdates' -FilterKey 'AppleUpdates' -Platforms @('macOS', 'iOS') -StepLabel 'Step 5c' -StepDescription 'Apple software update policies' -Command 'Import-IntuneBaseline' -TemplateSetName 'AppleUpdates'
        New-HydrationWorkloadEntry -ImportKey 'endpointPrivilegeManagement' -SwitchName 'EndpointPrivilegeManagement' -FilterKey 'EndpointPrivilegeManagement' -Platforms $winOnly -StepLabel 'Step 5d' -StepDescription 'Endpoint Privilege Management policies' -Command 'Import-IntuneBaseline' -TemplateSetName 'EndpointPrivilegeManagement'
        New-HydrationWorkloadEntry -ImportKey 'maintenanceWindows' -SwitchName 'MaintenanceWindows' -FilterKey 'MaintenanceWindows' -Platforms $winOnly -StepLabel 'Step 5e' -StepDescription 'Windows update maintenance window policies' -Command 'Import-IntuneBaseline' -TemplateSetName 'MaintenanceWindows'
        New-HydrationWorkloadEntry -ImportKey 'securityBaselines' -SwitchName 'SecurityBaselines' -FilterKey 'SecurityBaselines' -Platforms $winOnly -StepLabel 'Step 5f' -StepDescription 'Microsoft security baseline policies' -Command 'Import-IntuneBaseline' -TemplateSetName 'SecurityBaselines'
        New-HydrationWorkloadEntry -ImportKey 'complianceTemplates' -SwitchName 'ComplianceTemplates' -FilterKey 'Compliance' -Platforms $allFive -StepLabel 'Step 6' -StepDescription 'Compliance templates' -Command 'Import-IntuneCompliancePolicy' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'notificationTemplates' -SwitchName 'NotificationTemplates' -FilterKey $null -PlatformNeutral $true -StepLabel 'Step 7' -StepDescription 'Notification Templates' -Command 'Import-IntuneNotificationTemplate' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'appProtection' -SwitchName 'AppProtection' -FilterKey 'AppProtection' -Platforms @('iOS', 'Android') -StepLabel 'Step 8' -StepDescription 'App Protection policies' -Command 'Import-IntuneAppProtectionPolicy' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'enrollmentProfiles' -SwitchName 'EnrollmentProfiles' -FilterKey 'EnrollmentProfiles' -Platforms @('Windows', 'macOS', 'iOS') -StepLabel 'Step 9' -StepDescription 'Enrollment Profiles' -Command 'Import-IntuneEnrollmentProfile' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'cloudPki' -SwitchName 'CloudPki' -FilterKey 'CloudPki' -Platforms $allFour -StepLabel 'Step 9b' -StepDescription 'Cloud PKI CAs and SCEP certificate profiles' -Command 'Import-IntuneCloudPki' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'conditionalAccess' -SwitchName 'ConditionalAccess' -FilterKey $null -PlatformNeutral $true -StepLabel 'Step 10' -StepDescription 'Conditional Access Starter Pack' -Command 'Import-IntuneConditionalAccessPolicy' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'mobileApps' -SwitchName 'MobileApps' -FilterKey 'MobileApps' -Platforms @('Windows', 'macOS') -StepLabel 'Step 11' -StepDescription 'Mobile Apps' -StepKind 'MobileApps' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'remediations' -SwitchName 'Remediations' -FilterKey 'Remediations' -Platforms $winOnly -StepLabel 'Step 11b' -StepDescription 'Windows Remediations' -Command 'Import-IntuneRemediation' -RefreshToken $true
        New-HydrationWorkloadEntry -ImportKey 'windowsUpdates' -SwitchName 'WindowsUpdates' -FilterKey 'WindowsUpdates' -Platforms $winOnly -StepLabel 'Step 11c' -StepDescription 'Windows Update Policies' -Command 'Import-IntuneWindowsUpdatePolicy' -RefreshToken $true
    )
}

function Get-HydrationPlatformFilterMap {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [object[]]$WorkloadCatalog,

        [Parameter(Mandatory)]
        [string[]]$SelectedPlatforms
    )

    $allSelected = $SelectedPlatforms -contains 'All'
    $platformFilters = @{}

    foreach ($workload in $WorkloadCatalog) {
        if ($workload.PlatformNeutral -or $platformFilters.ContainsKey($workload.FilterKey)) {
            continue
        }

        $platformFilters[$workload.FilterKey] = if ($allSelected) {
            @('All')
        } else {
            @($SelectedPlatforms | Where-Object { $_ -in $workload.Platforms })
        }
    }

    return $platformFilters
}

function Resolve-HydrationWorkloadPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Imports,

        [Parameter(Mandatory)]
        [string[]]$Platforms,

        [Parameter()]
        [bool]$DeleteEnabled
    )

    $workloadCatalog = @(Get-HydrationWorkloadCatalog)
    $deleteIsPlatformScoped = $DeleteEnabled -and $Platforms -and -not ($Platforms -contains 'All')
    $platformFilters = Get-HydrationPlatformFilterMap -WorkloadCatalog $workloadCatalog -SelectedPlatforms $Platforms

    $effectiveImports = @{}
    foreach ($importKey in $Imports.Keys) {
        $effectiveImports[$importKey] = [bool]$Imports[$importKey]
    }

    foreach ($workload in $workloadCatalog) {
        $importKey = $workload.ImportKey
        if (-not $effectiveImports.ContainsKey($importKey) -or -not $effectiveImports[$importKey]) {
            continue
        }

        if ($workload.PlatformNeutral -and $deleteIsPlatformScoped) {
            $effectiveImports[$importKey] = $false
            Write-Verbose "Skipping $importKey because platform-scoped delete cannot safely target platform-neutral resources."
        } elseif (-not $workload.PlatformNeutral -and @($platformFilters[$workload.FilterKey]).Count -eq 0) {
            $effectiveImports[$importKey] = $false
            Write-Verbose "Skipping $importKey because selected platform(s) are not supported for that workload."
        }
    }

    return @{
        Imports         = $effectiveImports
        PlatformFilters = $platformFilters
    }
}
