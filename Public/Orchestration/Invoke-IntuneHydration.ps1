#Requires -Version 7.0

function Invoke-IntuneHydration {
    <#
    .SYNOPSIS
        Main orchestrator function for Intune tenant hydration
    .DESCRIPTION
        Executes the complete hydration workflow including authentication,
        pre-flight checks, and import of all baseline configurations.

        Three mutually exclusive invocation modes:
        1. Interactive TUI Mode: Call without arguments to launch the console wizard
        2. Settings File Mode: Use -SettingsPath to load all configuration from a JSON file
        3. Parameter Mode: Use -Interactive, -ClientId/-ClientSecret or -AccessToken with other parameters

        These modes cannot be mixed - choose one. The one exception is -AccessToken, which a settings file
        with authentication.mode 'accessToken' requires, because a token is never read from the file.
        The token's tenant (tid claim) must equal the tenant ID, or the run stops before connecting.
    .PARAMETER SettingsPath
        Path to the settings JSON file. Use this for settings file-based invocation.
        Cannot be combined with -Interactive, -ClientId, or -ClientSecret.
    .PARAMETER TenantId
        Azure AD tenant ID (GUID format). Required for parameter-based invocation.
    .PARAMETER TenantName
        Tenant name for display purposes (e.g., contoso.onmicrosoft.com)
    .PARAMETER Interactive
        Use interactive authentication (browser-based login).
        Cannot be combined with -SettingsPath.
    .PARAMETER ClientId
        Application (client) ID for service principal authentication.
        Cannot be combined with -SettingsPath.
    .PARAMETER ClientSecret
        Client secret for service principal authentication (SecureString).
        Cannot be combined with -SettingsPath.
    .PARAMETER AccessToken
        Microsoft Graph access token (SecureString) for access token authentication, for example one minted
        by a pipeline through a federated credential. Required with -SettingsPath when the settings file sets
        authentication.mode to 'accessToken', and an error with any other mode. The token is not refreshed,
        is never read from the settings file, and is never written to logs or reports.
    .PARAMETER Environment
        Azure cloud environment. Valid values: Global, USGov, USGovDoD, Germany, China
    .PARAMETER Create
        Enable creation of configurations
    .PARAMETER Delete
        Enable deletion of kit-created configurations
    .PARAMETER Force
        Skip confirmation prompt when running in delete mode (available for both settings-file and parameter modes)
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
        Process static (assigned) groups
    .PARAMETER DeviceFilters
        Process device filters
    .PARAMETER ConditionalAccess
        Process Conditional Access starter pack policies
    .PARAMETER MobileApps
        Process mobile app templates
    .PARAMETER CISBaselines
        Process CIS benchmark baseline policies
    .PARAMETER AppleUpdates
        Process Apple declarative device management (DDM) software update policies for macOS and iOS/iPadOS
    .PARAMETER SecurityBaselines
        Process the Microsoft 365 Apps for Enterprise and Microsoft Defender for Endpoint security baselines (Windows).
        The Defender for Endpoint baseline is skipped when the tenant has no Defender for Endpoint license.
    .PARAMETER CloudPki
        Process the Microsoft Cloud PKI root and issuing CA with trusted certificate and SCEP certificate profiles (requires the Cloud PKI license)
    .PARAMETER MaintenanceWindows
        Process Windows update maintenance window policies (Windows 11 24H2 with KB5077181 or later)
    .PARAMETER Remediations
        Process Windows remediation script packages (device health scripts)
    .PARAMETER EndpointPrivilegeManagement
        Process Windows Endpoint Privilege Management (EPM) elevation settings and elevation rules policies.
        Skipped when the tenant has no Endpoint Privilege Management add-on, Microsoft Intune Suite, or Microsoft 365 E5 license.
    .PARAMETER WindowsUpdates
        Process Windows update policies (feature updates and quality updates, including hotpatch)
    .PARAMETER All
        Enable all targets
    .PARAMETER Platform
        Filter imports by platform. Valid values: Windows, macOS, iOS, Android, Linux, All.
        Defaults to 'All' which imports resources for all platforms.
        Platform-scoped imports are pruned by the workload plan. Platform-neutral imports are unaffected
        during create runs, and skipped during platform-scoped delete runs.
    .PARAMETER ReportOutputPath
        Output directory for reports
    .PARAMETER ReportFormats
        Report formats to generate (markdown, json)
    .PARAMETER ImportPrefix
        Name prefix for the run, a bracketed tag and one space such as '[smokeps] '. Overrides options.importPrefix
        of a settings file. Defaults to '[IHD] '. With any other prefix the run is strict: an existing object counts as
        already created, or as a delete candidate, only when its name starts with exactly this prefix, so unprefixed
        and '[IHD] ' objects are never skipped over, changed or deleted. Mobile apps and WinGet apps are the
        exception: they use the tag as a suffix, such as 'App name - [smokeps]', and match only that exact suffixed name.
    .EXAMPLE
        Invoke-IntuneHydration

        Launch the interactive console wizard. The TUI asks for Azure cloud first and discovers the tenant ID after browser sign-in.
    .EXAMPLE
        Invoke-IntuneHydration -SettingsPath ./settings.json

        Run using settings from a JSON file.
    .EXAMPLE
        Invoke-IntuneHydration -SettingsPath ./settings.json -WhatIf

        Dry-run using settings file.
    .EXAMPLE
        Invoke-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive -Create -All

        Run with all imports enabled using interactive authentication.
    .EXAMPLE
        Invoke-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -ClientId "client-id" -ClientSecret $secret -Create -ComplianceTemplates -DynamicGroups

        Run with service principal authentication and specific imports enabled.
    .EXAMPLE
        Invoke-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive -Delete -All -WhatIf

        Dry-run delete mode with interactive authentication.
    .EXAMPLE
        Invoke-IntuneHydration -SettingsPath ./settings.json -AccessToken $token

        Run a settings file whose authentication.mode is 'accessToken' with a token (SecureString) minted elsewhere.
    .EXAMPLE
        Invoke-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -AccessToken $token -Create -DeviceFilters

        Run with access token authentication and specific imports enabled.
    .EXAMPLE
        Invoke-IntuneHydration -SettingsPath ./settings.json -ImportPrefix '[smokeps] '

        Run a settings file with its own name prefix, leaving objects without that prefix alone.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Declares SupportsShouldProcess to accept -WhatIf/-Confirm and delegates ShouldProcess checks to child Import-* cmdlets.')]
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'InteractiveTui')]
    param(
        # Settings file parameter - exclusive mode
        [Parameter(ParameterSetName = 'SettingsFile', Mandatory = $true, Position = 0)]
        [ValidateScript({ Test-Path $_ })]
        [string]$SettingsPath,

        # Tenant parameters - required for parameter-based modes
        [Parameter(ParameterSetName = 'Interactive', Mandatory = $true)]
        [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
        [Parameter(ParameterSetName = 'AccessToken', Mandatory = $true)]
        [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
        [string]$TenantId,

        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [string]$TenantName,

        # Authentication parameters - Interactive mode
        [Parameter(ParameterSetName = 'Interactive', Mandatory = $true)]
        [switch]$Interactive,

        # Authentication parameters - Service Principal mode
        [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
        [string]$ClientId,

        [Parameter(ParameterSetName = 'ServicePrincipal', Mandatory = $true)]
        [SecureString]$ClientSecret,

        # Authentication parameters - Access token mode, also accepted with -SettingsPath
        [Parameter(ParameterSetName = 'AccessToken', Mandatory = $true)]
        [Parameter(ParameterSetName = 'SettingsFile')]
        [ValidateNotNull()]
        [SecureString]$AccessToken,

        # Environment - available for parameter-based modes only
        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [ValidateSet('Global', 'USGov', 'USGovDoD', 'Germany', 'China')]
        [string]$Environment = 'Global',

        # Options parameters - available for parameter-based modes only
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

        # Target enable switches - available for parameter-based modes only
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

        # Platform filter - available for all parameter sets
        [Parameter(ParameterSetName = 'SettingsFile')]
        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'Linux', 'All')]
        [string[]]$Platform = @('All'),

        # Reporting parameters - available for parameter-based modes only
        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [string]$ReportOutputPath,

        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [ValidateSet('markdown', 'json')]
        [string[]]$ReportFormats,

        # Import prefix - available for all non-TUI parameter sets; overrides the settings file
        [Parameter(ParameterSetName = 'SettingsFile')]
        [Parameter(ParameterSetName = 'Interactive')]
        [Parameter(ParameterSetName = 'ServicePrincipal')]
        [Parameter(ParameterSetName = 'AccessToken')]
        [ValidatePattern('^\[[A-Za-z0-9][A-Za-z0-9-]{0,18}\] $')]
        [string]$ImportPrefix
    )

    $ErrorActionPreference = 'Stop'
    $InformationPreference = 'Continue'

    # Resolve module root via canonical helper (handles both module import and direct dot-sourcing)
    $moduleRoot = Get-HydrationModuleRoot

    #region Main Execution

    $executionStartTime = Get-Date
    $previousImportPrefix = $script:ImportPrefix
    $previousStrictImportPrefix = $script:StrictImportPrefix
    $hydrationCompleted = $false

    try {
        $isInteractiveTui = $PSCmdlet.ParameterSetName -eq 'InteractiveTui'
        $tuiSelection = $null
        if ($isInteractiveTui) {
            $tuiSelection = Invoke-HydrationTuiSession -CommandRuntime $PSCmdlet
            if (-not $tuiSelection) {
                Write-Warning 'Interactive setup cancelled. No hydration actions were run.'
                return $null
            }
        }

        $settings = Resolve-HydrationExecutionSettings `
            -ParameterSetName $PSCmdlet.ParameterSetName `
            -BoundParameters $PSBoundParameters `
            -DefaultEnvironment $Environment `
            -DefaultPlatform $Platform `
            -WhatIfEnabled ([bool]$WhatIfPreference) `
            -CommonVerboseEnabled ($VerbosePreference -eq 'Continue') `
            -TuiSelection $tuiSelection `
            -CommandRuntime $PSCmdlet

        # Module state outlives a call, so every run sets both, back to the defaults when it has no custom prefix.
        $script:ImportPrefix = if ($settings.options.importPrefix) { $settings.options.importPrefix } else { '[IHD] ' }
        $script:StrictImportPrefix = $script:ImportPrefix -cne '[IHD] '

        $effectiveWhatIfEnabled = [bool]$WhatIfPreference -or ($settings.options.dryRun -eq $true)
        $effectiveVerboseEnabled = ($VerbosePreference -eq 'Continue') -or ($settings.options.verbose -eq $true)
        if ($settings.options.verbose -eq $true -and $VerbosePreference -ne 'Continue') {
            $VerbosePreference = 'Continue'
            Write-Verbose 'Verbose output enabled for this hydration run'
        }

        $workloadPlan = Resolve-HydrationWorkloadPlan -Imports $settings.imports -Platforms $settings.platforms -DeleteEnabled:($settings.options.delete -eq $true)
        $platformFilters = $workloadPlan.PlatformFilters
        $settings.imports = $workloadPlan.Imports

        if ($isInteractiveTui -and -not (Confirm-HydrationTuiExecution -Settings $settings)) {
            return $null
        }

        Write-HydrationExecutionSettingsSummary -Settings $settings
        $preflightMobileAppConfiguration = Get-MobileAppImportConfiguration -Settings $settings

        # Apply options from settings
        $createEnabled = $settings.options.create -eq $true
        $deleteEnabled = $settings.options.delete -eq $true
        $forceDelete = $settings.options.force -eq $true
        $RemoveExisting = $deleteEnabled

        $testOperationSettingsParams = @{
            CreateEnabled  = $createEnabled
            DeleteEnabled  = $deleteEnabled
            Force          = $forceDelete
            WhatIfEnabled  = $effectiveWhatIfEnabled
            CommandRuntime = $PSCmdlet
        }
        if (-not (Test-HydrationOperationSettings @testOperationSettingsParams)) {
            return
        }

        # Initialize logging (after applying verbose setting)
        # Uses OS temp directory by default (e.g., $env:TEMP/IntuneHydrationKit/Logs on Windows, /tmp/IntuneHydrationKit/Logs on macOS/Linux)
        Initialize-HydrationLogging -EnableVerbose:$effectiveVerboseEnabled

        Write-HydrationRunStartLog `
            -TenantId $settings.tenant.tenantId `
            -WhatIfEnabled $effectiveWhatIfEnabled `
            -RemoveExisting $RemoveExisting `
            -CreateEnabled $createEnabled

        # Step 1: Authenticate
        $requiredGraphScopes = Connect-HydrationRunSession `
            -Settings $settings `
            -PlatformFilters $platformFilters `
            -MobileAppConfiguration $preflightMobileAppConfiguration `
            -AccessToken $AccessToken `
            -CreateEnabled $createEnabled `
            -DeleteEnabled $deleteEnabled `
            -VerboseEnabled $effectiveVerboseEnabled

        # Step 2: Pre-flight checks
        Write-HydrationLog -Message 'Step 2: Running pre-flight checks' -Level 'Info'

        # Always run pre-flight checks (read-only operations)
        Test-IntunePrerequisites `
            -Imports $settings.imports `
            -MobileAppConfiguration $preflightMobileAppConfiguration `
            -MobileAppPlatforms $platformFilters.MobileApps `
            -AppProtectionPlatforms $platformFilters.AppProtection `
            -BaselinePlatforms $platformFilters.Baseline `
            -RequiredScopes $requiredGraphScopes `
            -Verbose:$effectiveVerboseEnabled | Out-Null

        # Steps 3 through 11c: Execute enabled workloads in declarative catalog order
        $allResults = Invoke-HydrationWorkloadPlan `
            -Settings $settings `
            -PlatformFilters $platformFilters `
            -ModuleRoot $moduleRoot `
            -RemoveExisting $RemoveExisting `
            -WhatIfEnabled $effectiveWhatIfEnabled `
            -VerboseEnabled $effectiveVerboseEnabled

        $summaryOutput = Write-HydrationExecutionSummary `
            -Settings $settings `
            -Results $allResults `
            -StartTime $executionStartTime `
            -WhatIfEnabled $effectiveWhatIfEnabled `
            -Verbose:$effectiveVerboseEnabled
        $summary = $summaryOutput.Summary
        $hydrationCompleted = $true

        # Return summary object (functions shouldn't call exit)
        return @{
            Success            = $summary.Failed -eq 0
            Summary            = $summary
            Results            = $allResults
            ReportPath         = $summaryOutput.ReportPath
            JsonReportPath     = $summaryOutput.JsonReportPath
            ElapsedTime        = $summaryOutput.ElapsedTime
            ElapsedTimeDisplay = $summaryOutput.ElapsedTimeDisplay
        }
    } catch {
        Write-HydrationLog -Message "Fatal error: $_" -Level 'Error'
        throw
    } finally {
        if (-not $hydrationCompleted) {
            $script:ImportPrefix = $previousImportPrefix
            $script:StrictImportPrefix = $previousStrictImportPrefix
        }
    }

    #endregion
}
