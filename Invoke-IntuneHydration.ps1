#Requires -Version 7.0
#Requires -Modules Microsoft.Graph.Authentication

<#
.SYNOPSIS
    Wrapper script for Intune tenant hydration (backward compatibility)
.DESCRIPTION
    This script provides backward compatibility for users who clone the repository
    and run the script directly. It imports the IntuneHydrationKit module and calls
    the Invoke-IntuneHydration function with all provided parameters.

    For new users, consider installing from PSGallery:
        Install-Module IntuneHydrationKit
        Invoke-IntuneHydration
.PARAMETER SettingsPath
    Path to the settings JSON file. Use this for settings file-based invocation.
.PARAMETER TenantId
    Azure AD tenant ID (GUID). Required for parameter-based invocation.
.PARAMETER TenantName
    Tenant name for display purposes (e.g., contoso.onmicrosoft.com)
.PARAMETER Interactive
    Use interactive authentication (browser-based login).
.PARAMETER ClientId
    Application (client) ID for service principal authentication.
.PARAMETER ClientSecret
    Client secret for service principal authentication (SecureString).
.PARAMETER AccessToken
    Microsoft Graph access token (SecureString) for access token authentication. Required with -SettingsPath
    when the settings file sets authentication.mode to 'accessToken', and an error with any other mode.
    The token's tenant (tid claim) must equal the tenant ID. It is never read from the settings file and
    never written to logs or reports.
.PARAMETER Environment
    Azure cloud environment. Valid values: Global, USGov, USGovDoD, Germany, China
.PARAMETER Create
    Enable creation of configurations
.PARAMETER Delete
    Enable deletion of kit-created configurations
.PARAMETER Force
    Skip confirmation prompt when running in delete mode
.PARAMETER VerboseOutput
    Enable verbose logging output
.PARAMETER OpenIntuneBaseline
    Process OpenIntuneBaseline policies
.PARAMETER ComplianceTemplates
    Process compliance policy templates
.PARAMETER AppProtection
    Process app protection policies
.PARAMETER NotificationTemplates
    Process notification templates
.PARAMETER EnrollmentProfiles
    Process enrollment profiles (Windows Autopilot, ESP, Device Preparation, and Apple ADE for iOS/iPadOS and macOS)
.PARAMETER DynamicGroups
    Process dynamic groups
.PARAMETER StaticGroups
    Process static groups
.PARAMETER DeviceFilters
    Process device filters
.PARAMETER ConditionalAccess
    Process Conditional Access starter pack policies
.PARAMETER MobileApps
    Process mobile app templates
.PARAMETER CISBaselines
    Process bundled CIS baseline policies
.PARAMETER AppleUpdates
    Process Apple declarative device management (DDM) software update policies
.PARAMETER SecurityBaselines
    Process the Microsoft 365 Apps for Enterprise and Microsoft Defender for Endpoint security baselines (Windows).
    The Defender for Endpoint baseline is skipped when the tenant has no Defender for Endpoint license.
.PARAMETER CloudPki
    Process the Microsoft Cloud PKI root and issuing CA with trusted certificate and SCEP certificate profiles
.PARAMETER MaintenanceWindows
    Process Windows update maintenance window policies (Windows 11 24H2 with KB5077181 or later)
.PARAMETER Remediations
    Process Windows remediation script packages (device health scripts)
.PARAMETER EndpointPrivilegeManagement
    Process Windows Endpoint Privilege Management (EPM) elevation settings and elevation rules policies
.PARAMETER WindowsUpdates
    Process Windows update policies (feature updates and quality updates, including hotpatch)
.PARAMETER All
    Enable all targets
.PARAMETER Platform
    Filter imports by platform. Valid values: Windows, macOS, iOS, Android, Linux, All.
.PARAMETER ReportOutputPath
    Output directory for reports
.PARAMETER ReportFormats
    Report formats to generate (markdown, json)
.PARAMETER ImportPrefix
    Name prefix for the run, a bracketed tag and one space such as '[smokeps] '. Overrides options.importPrefix
    of a settings file. With a prefix other than the default '[IHD] ', only objects whose name starts with it count
    as already created or as delete candidates. Mobile apps and WinGet apps are the exception: they use the tag as a
    suffix, such as 'App name - [smokeps]', and match only that exact suffixed name.
.PARAMETER WhatIf
    Run in dry-run mode without making changes to Intune
.EXAMPLE
    ./Invoke-IntuneHydration.ps1

    Launch the interactive console wizard.
.EXAMPLE
    ./Invoke-IntuneHydration.ps1 -SettingsPath ./settings.json

    Run using settings from a JSON file.
.EXAMPLE
    ./Invoke-IntuneHydration.ps1 -TenantId "00000000-0000-0000-0000-000000000000" -Interactive -Create -All

    Run with all imports enabled using interactive authentication.
.EXAMPLE
    ./Invoke-IntuneHydration.ps1 -SettingsPath ./settings.json -AccessToken $token

    Run a settings file whose authentication.mode is 'accessToken' with a token (SecureString) minted elsewhere.
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'InteractiveTui')]
param(
    [Parameter(ParameterSetName = 'SettingsFile', Mandatory = $true, Position = 0)]
    [ValidateScript({ Test-Path $_ })]
    [string]$SettingsPath,

    [Parameter(ParameterSetName = 'Interactive', Mandatory = $true)]
    [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
    [Parameter(ParameterSetName = 'AccessToken', Mandatory = $true)]
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
    [string]$TenantId,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [string]$TenantName,

    [Parameter(ParameterSetName = 'Interactive', Mandatory = $true)]
    [switch]$Interactive,

    [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
    [string]$ClientId,

    [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
    [SecureString]$ClientSecret,

    [Parameter(ParameterSetName = 'AccessToken', Mandatory = $true)]
    [Parameter(ParameterSetName = 'SettingsFile')]
    [ValidateNotNull()]
    [SecureString]$AccessToken,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
    [string]$Environment = 'Global',

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$Create,

    [Parameter(ParameterSetName = 'SettingsFile')]
    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$Delete,

    [Parameter(ParameterSetName = 'SettingsFile')]
    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$VerboseOutput,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$OpenIntuneBaseline,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$ComplianceTemplates,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$AppProtection,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$NotificationTemplates,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$EnrollmentProfiles,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$DynamicGroups,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$StaticGroups,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$DeviceFilters,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$ConditionalAccess,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$MobileApps,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$CISBaselines,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$AppleUpdates,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$SecurityBaselines,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$CloudPki,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$MaintenanceWindows,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$Remediations,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$EndpointPrivilegeManagement,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$WindowsUpdates,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [switch]$All,

    [Parameter(ParameterSetName = 'SettingsFile')]
    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'Linux', 'All')]
    [string[]]$Platform = @('All'),

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [string]$ReportOutputPath,

    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [ValidateSet('markdown', 'json')]
    [string[]]$ReportFormats,

    [Parameter(ParameterSetName = 'SettingsFile')]
    [Parameter(ParameterSetName = 'Interactive')]
    [Parameter(ParameterSetName = 'ServicePrincipal')]
    [Parameter(ParameterSetName = 'AccessToken')]
    [ValidatePattern('^\[[A-Za-z0-9][A-Za-z0-9-]{0,18}\] $')]
    [string]$ImportPrefix
)

$ErrorActionPreference = 'Stop'

# Import the module from the same directory as this script
$modulePath = Join-Path -Path $PSScriptRoot -ChildPath 'IntuneHydrationKit.psd1'
if (Test-Path -Path $modulePath) {
    Import-Module -Name $modulePath -Force
} else {
    throw "Module not found at: $modulePath. Ensure IntuneHydrationKit.psd1 is in the same directory as this script."
}

# Build parameters to pass to the function
$invokeParams = @{}

# Forward all bound parameters except stream/pipeline plumbing parameters.
# Explicitly propagate Confirm, Verbose, Debug, and WhatIf because module functions
# do not inherit caller script preference variables across session-state boundaries.
$excludedCommonParameters = @(
    'ErrorAction', 'WarningAction', 'InformationAction',
    'ErrorVariable', 'WarningVariable', 'InformationVariable',
    'OutVariable', 'OutBuffer', 'PipelineVariable',
    'WhatIf', 'Confirm', 'Verbose', 'Debug'
)
$PSBoundParameters.GetEnumerator() | ForEach-Object {
    if ($_.Key -notin $excludedCommonParameters) {
        $invokeParams[$_.Key] = $_.Value
    }
}

foreach ($forwardedCommonParam in @('Confirm', 'Verbose', 'Debug', 'WhatIf')) {
    if ($PSBoundParameters.ContainsKey($forwardedCommonParam)) {
        $invokeParams[$forwardedCommonParam] = $PSBoundParameters[$forwardedCommonParam]
    }
}

# Preserve caller preference variables when not explicitly bound on the command line
if (-not $invokeParams.ContainsKey('WhatIf') -and $WhatIfPreference) {
    $invokeParams['WhatIf'] = $true
}
if (-not $invokeParams.ContainsKey('Verbose') -and $VerbosePreference -eq 'Continue') {
    $invokeParams['Verbose'] = $true
}
if (-not $invokeParams.ContainsKey('Debug') -and $DebugPreference -eq 'Continue') {
    $invokeParams['Debug'] = $true
}
if (-not $invokeParams.ContainsKey('Confirm')) {
    if ($ConfirmPreference -in @('Low', 'Medium')) {
        $invokeParams['Confirm'] = $true
    } elseif ($ConfirmPreference -eq 'None') {
        $invokeParams['Confirm'] = $false
    }
}

# Call the module function
$result = Invoke-IntuneHydration @invokeParams

# Exit with appropriate code based on result
if ($result.Success) {
    exit 0
} else {
    exit 1
}
