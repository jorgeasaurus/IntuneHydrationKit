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
        $tuiSelection = $null
        if ($PSCmdlet.ParameterSetName -eq 'InteractiveTui') {
            if (-not (Test-HydrationTuiHost)) {
                $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new('Invoke-IntuneHydration with zero arguments requires an interactive console. Use -SettingsPath or parameter-based invocation in non-interactive hosts.'),
                    'HydrationTuiRequiresInteractiveHost',
                    [System.Management.Automation.ErrorCategory]::InvalidOperation,
                    $null
                )
                $PSCmdlet.ThrowTerminatingError($errorRecord)
            }

            $tuiSelection = Invoke-HydrationTui
            if (-not $tuiSelection) {
                Write-Warning 'Interactive setup cancelled. No hydration actions were run.'
                return $null
            }
        }

        $resolveSettingsParams = @{
            ParameterSetName      = $PSCmdlet.ParameterSetName
            SettingsPath          = $SettingsPath
            Force                 = $Force
            Platform              = $Platform
            PlatformSpecified     = $PSBoundParameters.ContainsKey('Platform')
            TenantId              = $TenantId
            TenantName            = $TenantName
            Interactive           = $Interactive
            ClientId              = $ClientId
            ClientSecret          = $ClientSecret
            AccessTokenProvided   = $PSBoundParameters.ContainsKey('AccessToken')
            Environment           = $Environment
            Create                = $Create
            Delete                = $Delete
            VerboseOutput         = $VerboseOutput
            OpenIntuneBaseline    = $OpenIntuneBaseline
            ComplianceTemplates   = $ComplianceTemplates
            AppProtection         = $AppProtection
            NotificationTemplates = $NotificationTemplates
            EnrollmentProfiles    = $EnrollmentProfiles
            DynamicGroups         = $DynamicGroups
            StaticGroups          = $StaticGroups
            DeviceFilters         = $DeviceFilters
            ConditionalAccess     = $ConditionalAccess
            MobileApps            = $MobileApps
            CISBaselines          = $CISBaselines
            AppleUpdates          = $AppleUpdates
            SecurityBaselines     = $SecurityBaselines
            CloudPki              = $CloudPki
            MaintenanceWindows    = $MaintenanceWindows
            Remediations          = $Remediations
            EndpointPrivilegeManagement = $EndpointPrivilegeManagement
            WindowsUpdates        = $WindowsUpdates
            All                   = $All
            ReportOutputPath      = $ReportOutputPath
            ReportFormats         = $ReportFormats
            ImportPrefix          = $ImportPrefix
            WhatIfEnabled         = [bool]$WhatIfPreference
            CommonVerboseEnabled  = ($VerbosePreference -eq 'Continue')
            TuiSelection          = $tuiSelection
            CommandRuntime        = $PSCmdlet
        }
        $settings = Resolve-HydrationExecutionSettings @resolveSettingsParams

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

        if ($PSCmdlet.ParameterSetName -eq 'InteractiveTui') {
            $null = Show-HydrationTuiReview -Settings $settings
            $confirmed = Confirm-HydrationTuiChoice -Prompt 'Run hydration with these settings?' -Default:$false -ClearScreen:$false
            if (-not $confirmed) {
                Write-Warning 'Interactive setup cancelled. No hydration actions were run.'
                return $null
            }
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

        $logParams = @{
            Message = '=== Intune Hydration Kit Started ==='
            Level   = 'Info'
        }
        Write-HydrationLog @logParams

        $logParams = @{
            Message = "Loaded settings for tenant: $(Get-HydrationTenantDisplay -TenantId $settings.tenant.tenantId)"
            Level   = 'Info'
        }
        Write-HydrationLog @logParams

        if ($effectiveWhatIfEnabled) {
            $logParams = @{
                Message = 'Running in DRY-RUN mode - no changes will be made'
                Level   = 'Warning'
            }
            Write-HydrationLog @logParams
        }

        if ($RemoveExisting) {
            if (-not $createEnabled) {
                $logParams = @{
                    Message = 'DELETE-ONLY mode - configurations will be deleted without recreation'
                    Level   = 'Warning'
                }
                Write-HydrationLog @logParams
            } else {
                $logParams = @{
                    Message = 'Remove existing enabled - matching configurations will be deleted before import'
                    Level   = 'Warning'
                }
                Write-HydrationLog @logParams
            }
        }

        # Initialize results tracking
        $allResults = @()

        # Step 1: Authenticate
        $logParams = @{
            Message = 'Step 1: Authenticating to Microsoft Graph'
            Level   = 'Info'
        }
        Write-HydrationLog @logParams

        $getAuthParams = @{
            AuthenticationSettings = $settings.authentication
            TenantId               = $settings.tenant.tenantId
            AccessToken            = $AccessToken
        }
        $authParams = Get-HydrationAuthParameters @getAuthParams
        $requiredGraphScopes = Get-HydrationGraphScopes `
            -Imports $settings.imports `
            -Create:$createEnabled `
            -Delete:$deleteEnabled `
            -MobileAppConfiguration $preflightMobileAppConfiguration `
            -MobileAppPlatforms $platformFilters.MobileApps
        if ($settings.authentication.mode -eq 'interactive') {
            $authParams['Scopes'] = $requiredGraphScopes
            $authParams['ForceConsent'] = [bool]$settings.options.forceConsent
        }
        $authParams['Verbose'] = $effectiveVerboseEnabled

        # Always connect to Graph API (needed for dry-run to check existing policies)
        Connect-IntuneHydration @authParams
        if ([string]::IsNullOrWhiteSpace($settings.tenant.tenantId) -and $script:HydrationState.TenantId) {
            $settings.tenant['tenantId'] = $script:HydrationState.TenantId
        }

        # Step 2: Pre-flight checks
        $logParams = @{
            Message = 'Step 2: Running pre-flight checks'
            Level   = 'Info'
        }
        Write-HydrationLog @logParams

        # Always run pre-flight checks (read-only operations)
        Test-IntunePrerequisites `
            -Imports $settings.imports `
            -MobileAppConfiguration $preflightMobileAppConfiguration `
            -MobileAppPlatforms $platformFilters.MobileApps `
            -AppProtectionPlatforms $platformFilters.AppProtection `
            -BaselinePlatforms $platformFilters.Baseline `
            -RequiredScopes $requiredGraphScopes `
            -Verbose:$effectiveVerboseEnabled | Out-Null

        # Step 3: Dynamic Groups
        if ($settings.imports.dynamicGroups) {
            $joinPathParams = @{
                Path      = $moduleRoot
                ChildPath = 'Templates/DynamicGroups'
            }
            $dynamicGroupTemplatePath = Join-Path @joinPathParams
            $dynamicGroupStepParams = @{
                StepLabel      = 'Step 3'
                GroupType      = 'Dynamic'
                TemplatePath   = $dynamicGroupTemplatePath
                Platforms      = $platformFilters.Groups
                RemoveExisting = $RemoveExisting
                WhatIfEnabled  = $effectiveWhatIfEnabled
            }
            $dynamicGroupResults = @((Invoke-HydrationGroupStep @dynamicGroupStepParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'dynamicGroups')
            $allResults += $dynamicGroupResults
        }

        # Step 3b: Static Groups
        if ($settings.imports.staticGroups) {
            $joinPathParams = @{
                Path      = $moduleRoot
                ChildPath = 'Templates/StaticGroups'
            }
            $staticGroupTemplatePath = Join-Path @joinPathParams
            $staticGroupStepParams = @{
                StepLabel      = 'Step 3b'
                GroupType      = 'Static'
                TemplatePath   = $staticGroupTemplatePath
                Platforms      = $platformFilters.Groups
                RemoveExisting = $RemoveExisting
                WhatIfEnabled  = $effectiveWhatIfEnabled
            }
            $staticGroupResults = @((Invoke-HydrationGroupStep @staticGroupStepParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'staticGroups')
            $allResults += $staticGroupResults
        }

        # Step 4: Device Filters
        if ($settings.imports.deviceFilters) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Creating" }
            $logParams = @{
                Message = "Step 4: $stepAction Device Filters"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $filterParams = @{
                Platform       = $platformFilters.DeviceFilters
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $filterResults = @((Import-IntuneDeviceFilter @filterParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'deviceFilters')
            $allResults += $filterResults
        }

        # Step 5: OpenIntuneBaseline
        if ($settings.imports.openIntuneBaseline) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5: $stepAction OpenIntuneBaseline policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $baselineParams = @{}

            # Import function handles ShouldProcess internally for each policy
            $baselineParams['RemoveExisting'] = $RemoveExisting
            $baselineParams['WhatIf'] = $effectiveWhatIfEnabled
            $baselineParams['Platform'] = $platformFilters.Baseline
            $baselineParams['Verbose'] = $effectiveVerboseEnabled
            $baselineResults = @((Import-IntuneBaseline @baselineParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'openIntuneBaseline')
            $allResults += $baselineResults
        }

        # Step 5b: CIS Baselines
        if ($settings.imports.cisBaselines) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5b: $stepAction CIS Baseline policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $cisParams = @{
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Platform       = $platformFilters.CISBaseline
                Verbose        = $effectiveVerboseEnabled
            }
            $cisResults = @((Import-CISBaseline @cisParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'cisBaselines')
            $allResults += $cisResults
        }

        # Step 5c: Apple DDM software updates
        if ($settings.imports.appleUpdates) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5c: $stepAction Apple software update policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $appleUpdateParams = @{
                TemplateSetName = 'AppleUpdates'
                RemoveExisting  = $RemoveExisting
                WhatIf          = $effectiveWhatIfEnabled
                Platform        = $platformFilters.AppleUpdates
                Verbose         = $effectiveVerboseEnabled
            }
            $appleUpdateResults = @((Import-IntuneBaseline @appleUpdateParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'appleUpdates')
            $allResults += $appleUpdateResults
        }

        # Step 5d: Endpoint Privilege Management
        if ($settings.imports.endpointPrivilegeManagement) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5d: $stepAction Endpoint Privilege Management policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $epmParams = @{
                TemplateSetName = 'EndpointPrivilegeManagement'
                RemoveExisting  = $RemoveExisting
                WhatIf          = $effectiveWhatIfEnabled
                Platform        = $platformFilters.EndpointPrivilegeManagement
                Verbose         = $effectiveVerboseEnabled
            }
            $epmResults = @((Import-IntuneBaseline @epmParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'endpointPrivilegeManagement')
            $allResults += $epmResults
        }

        # Step 5e: Windows update maintenance windows
        if ($settings.imports.maintenanceWindows) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5e: $stepAction Windows update maintenance window policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $maintenanceWindowParams = @{
                TemplateSetName = 'MaintenanceWindows'
                RemoveExisting  = $RemoveExisting
                WhatIf          = $effectiveWhatIfEnabled
                Platform        = $platformFilters.MaintenanceWindows
                Verbose         = $effectiveVerboseEnabled
            }
            $maintenanceWindowResults = @((Import-IntuneBaseline @maintenanceWindowParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'maintenanceWindows')
            $allResults += $maintenanceWindowResults
        }

        # Step 5f: Microsoft security baselines (Microsoft 365 Apps, Defender for Endpoint)
        if ($settings.imports.securityBaselines) {
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 5f: $stepAction Microsoft security baseline policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $securityBaselineParams = @{
                TemplateSetName = 'SecurityBaselines'
                RemoveExisting  = $RemoveExisting
                WhatIf          = $effectiveWhatIfEnabled
                Platform        = $platformFilters.SecurityBaselines
                Verbose         = $effectiveVerboseEnabled
            }
            $securityBaselineResults = @((Import-IntuneBaseline @securityBaselineParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'securityBaselines')
            $allResults += $securityBaselineResults
        }

        # Step 6: Compliance Templates
        if ($settings.imports.complianceTemplates) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 6: $stepAction Compliance templates"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $complianceParams = @{
                Platform       = $platformFilters.Compliance
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $complianceResults = @((Import-IntuneCompliancePolicy @complianceParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'complianceTemplates')
            $allResults += $complianceResults
        }

        # Step 7: Notification Templates
        if ($settings.imports.notificationTemplates) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 7: $stepAction Notification Templates"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $notificationParams = @{
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $notificationResults = @((Import-IntuneNotificationTemplate @notificationParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'notificationTemplates')
            $allResults += $notificationResults
        }

        # Step 8: App Protection Policies (MAM)
        if ($settings.imports.appProtection) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 8: $stepAction App Protection policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $mamParams = @{
                Platform       = $platformFilters.AppProtection
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $mamResults = @((Import-IntuneAppProtectionPolicy @mamParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'appProtection')
            $allResults += $mamResults
        }

        # Step 9: Enrollment Profiles
        if ($settings.imports.enrollmentProfiles) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 9: $stepAction Enrollment Profiles"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $enrollmentParams = @{
                Platform       = $platformFilters.EnrollmentProfiles
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $enrollmentResults = @((Import-IntuneEnrollmentProfile @enrollmentParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'enrollmentProfiles')
            $allResults += $enrollmentResults
        }

        # Step 9b: Cloud PKI CAs and SCEP certificate profiles
        if ($settings.imports.cloudPki) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 9b: $stepAction Cloud PKI CAs and SCEP certificate profiles"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $cloudPkiParams = @{
                Platform       = $platformFilters.CloudPki
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $cloudPkiResults = @((Import-IntuneCloudPki @cloudPkiParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'cloudPki')
            $allResults += $cloudPkiResults
        }

        # Step 10: Conditional Access Starter Pack
        if ($settings.imports.conditionalAccess) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 10: $stepAction Conditional Access Starter Pack"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $caParams = @{
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $caResults = @((Import-IntuneConditionalAccessPolicy @caParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'conditionalAccess')
            $allResults += $caResults
        }

        # Step 11: Mobile Apps
        if ($settings.imports.mobileApps) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 11: $stepAction Mobile Apps"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $mobileAppConfiguration = Get-MobileAppImportConfiguration -Settings $settings
            $mobileAppPlatforms = @($platformFilters.MobileApps)
            $includeWindowsMobileApps = $mobileAppPlatforms -contains 'All' -or $mobileAppPlatforms -contains 'Windows'
            $includeMacOSMobileApps = $mobileAppPlatforms -contains 'All' -or $mobileAppPlatforms -contains 'macOS'

            if ($includeWindowsMobileApps) {
                $winGetAppParams = @{
                    RemoveExisting     = $RemoveExisting
                    RemediationEnabled = $mobileAppConfiguration.remediationEnabled
                    WhatIf             = $effectiveWhatIfEnabled
                    Verbose            = $effectiveVerboseEnabled
                }

                if ($mobileAppConfiguration.presetId) {
                    $winGetAppParams['PresetId'] = $mobileAppConfiguration.presetId
                }

                if ($mobileAppConfiguration.templateIds.Count -gt 0) {
                    $winGetAppParams['TemplateId'] = $mobileAppConfiguration.templateIds
                }

                $winGetAppResults = @((Import-IntuneWinGetApp @winGetAppParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
                $allResults += $winGetAppResults
            }

            if ($includeMacOSMobileApps) {
                $macOSMobileAppParams = @{
                    Platform       = @('macOS')
                    RemoveExisting = $RemoveExisting
                    WhatIf         = $effectiveWhatIfEnabled
                    Verbose        = $effectiveVerboseEnabled
                }
                $macOSMobileAppResults = @((Import-IntuneMobileApp @macOSMobileAppParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
                $allResults += $macOSMobileAppResults
            }

            if ($includeWindowsMobileApps) {
                $windowsFallbackMobileAppParams = @{
                    Platform       = @('Windows')
                    TemplateId     = Get-WindowsLegacyMobileAppTemplateId
                    RemoveExisting = $RemoveExisting
                    WhatIf         = $effectiveWhatIfEnabled
                    Verbose        = $effectiveVerboseEnabled
                }
                $windowsFallbackMobileAppResults = @((Import-IntuneMobileApp @windowsFallbackMobileAppParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
                $allResults += $windowsFallbackMobileAppResults
            }
        }

        # Step 11b: Windows Remediations
        if ($settings.imports.remediations) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { 'Deleting' } else { 'Importing' }
            $logParams = @{
                Message = "Step 11b: $stepAction Windows Remediations"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $remediationParams = @{
                Platform       = $platformFilters.Remediations
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $remediationResults = @((Import-IntuneRemediation @remediationParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'remediations')
            $allResults += $remediationResults
        }

        # Step 11c: Windows Updates
        if ($settings.imports.windowsUpdates) {
            $null = Update-HydrationGraphTokenIfNeeded
            $stepAction = if ($RemoveExisting) { "Deleting" } else { "Importing" }
            $logParams = @{
                Message = "Step 11c: $stepAction Windows Update Policies"
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            $windowsUpdateParams = @{
                Platform       = $platformFilters.WindowsUpdates
                RemoveExisting = $RemoveExisting
                WhatIf         = $effectiveWhatIfEnabled
                Verbose        = $effectiveVerboseEnabled
            }
            $windowsUpdateResults = @((Import-IntuneWindowsUpdatePolicy @windowsUpdateParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'windowsUpdates')
            $allResults += $windowsUpdateResults
        }

        $summaryParams = @{
            Settings      = $settings
            Results       = $allResults
            StartTime     = $executionStartTime
            WhatIfEnabled = $effectiveWhatIfEnabled
            Verbose       = $effectiveVerboseEnabled
        }
        $summaryOutput = Write-HydrationExecutionSummary @summaryParams
        $summary = $summaryOutput.Summary
        $reportPath = $summaryOutput.ReportPath
        $jsonReportPath = $summaryOutput.JsonReportPath
        $elapsedTime = $summaryOutput.ElapsedTime
        $elapsedTimeDisplay = $summaryOutput.ElapsedTimeDisplay

        $hydrationCompleted = $true

        # Return summary object (functions shouldn't call exit)
        return @{
            Success            = $summary.Failed -eq 0
            Summary            = $summary
            Results            = $allResults
            ReportPath         = $reportPath
            JsonReportPath     = $jsonReportPath
            ElapsedTime        = $elapsedTime
            ElapsedTimeDisplay = $elapsedTimeDisplay
        }
    } catch {
        $logParams = @{
            Message = "Fatal error: $_"
            Level   = 'Error'
        }
        Write-HydrationLog @logParams
        throw
    } finally {
        if (-not $hydrationCompleted) {
            $script:ImportPrefix = $previousImportPrefix
            $script:StrictImportPrefix = $previousStrictImportPrefix
        }
    }

    #endregion
}
