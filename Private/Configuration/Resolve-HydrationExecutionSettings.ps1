function Resolve-HydrationExecutionSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ParameterSetName,

        [Parameter()]
        [string]$SettingsPath,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [string[]]$Platform,

        [Parameter()]
        [bool]$PlatformSpecified,

        [Parameter()]
        [string]$TenantId,

        [Parameter()]
        [string]$TenantName,

        [Parameter()]
        [switch]$Interactive,

        [Parameter()]
        [string]$ClientId,

        [Parameter()]
        [SecureString]$ClientSecret,

        [Parameter()]
        [bool]$AccessTokenProvided,

        [Parameter()]
        [string]$Environment,

        [Parameter()]
        [switch]$Create,

        [Parameter()]
        [switch]$Delete,

        [Parameter()]
        [switch]$VerboseOutput,

        [Parameter()]
        [switch]$OpenIntuneBaseline,

        [Parameter()]
        [switch]$ComplianceTemplates,

        [Parameter()]
        [switch]$AppProtection,

        [Parameter()]
        [switch]$NotificationTemplates,

        [Parameter()]
        [switch]$EnrollmentProfiles,

        [Parameter()]
        [switch]$DynamicGroups,

        [Parameter()]
        [switch]$StaticGroups,

        [Parameter()]
        [switch]$DeviceFilters,

        [Parameter()]
        [switch]$ConditionalAccess,

        [Parameter()]
        [switch]$MobileApps,

        [Parameter()]
        [switch]$CISBaselines,

        [Parameter()]
        [switch]$AppleUpdates,

        [Parameter()]
        [switch]$SecurityBaselines,

        [Parameter()]
        [switch]$CloudPki,

        [Parameter()]
        [switch]$MaintenanceWindows,

        [Parameter()]
        [switch]$Remediations,

        [Parameter()]
        [switch]$EndpointPrivilegeManagement,

        [Parameter()]
        [switch]$WindowsUpdates,

        [Parameter()]
        [switch]$All,

        [Parameter()]
        [string]$ReportOutputPath,

        [Parameter()]
        [string[]]$ReportFormats,

        [Parameter()]
        [string]$ImportPrefix,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$CommonVerboseEnabled,

        [Parameter()]
        [hashtable]$TuiSelection,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if ($ParameterSetName -eq 'InteractiveTui') {
        if (-not $TuiSelection) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new('TUI selection data is required for interactive TUI invocation.'),
                'TuiSelectionRequired',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $null
            )
            $CommandRuntime.ThrowTerminatingError($errorRecord)
        }

        $operation = $TuiSelection.Operation
        $options = @{
            create       = [bool]$operation.create
            delete       = [bool]$operation.delete
            force        = $false
            dryRun       = [bool]$operation.dryRun -or $WhatIfEnabled
            verbose      = [bool]$TuiSelection.VerboseEnabled -or $CommonVerboseEnabled
            forceConsent = [bool]$TuiSelection.ConsentPromptEnabled
        }
        $resolvedPlatforms = if ($TuiSelection.Platforms) { $TuiSelection.Platforms } else { @('All') }
        $resolvedEnvironment = if ($TuiSelection.Environment) { $TuiSelection.Environment } else { 'Global' }

        return New-HydrationExecutionSetting `
            -TenantId $TuiSelection.TenantId `
            -AuthenticationMode 'interactive' `
            -Environment $resolvedEnvironment `
            -Options $options `
            -Imports $TuiSelection.Imports `
            -Platforms $resolvedPlatforms `
            -ReportFormats @('markdown')
    }

    if ($ParameterSetName -eq 'SettingsFile') {
        $settings = Import-HydrationSettings -Path $SettingsPath
        Write-Information (Format-HydrationDisplayMessage -Message "Loaded settings from: $SettingsPath" -Style 'Info' -Emoji '📄') -InformationAction Continue

        $authenticationMode = $settings.authentication.mode
        if ($authenticationMode -eq 'accessToken' -and -not $AccessTokenProvided) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("The settings file sets authentication.mode to 'accessToken'. Pass the token with -AccessToken; it is never read from the settings file."),
                'AccessTokenRequired',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $SettingsPath
            )
            $CommandRuntime.ThrowTerminatingError($errorRecord)
        }
        if ($AccessTokenProvided -and $authenticationMode -ne 'accessToken') {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("-AccessToken needs authentication.mode 'accessToken' in the settings file, which sets '$authenticationMode'."),
                'AccessTokenModeMismatch',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $SettingsPath
            )
            $CommandRuntime.ThrowTerminatingError($errorRecord)
        }

        if (-not $settings.options) {
            $settings['options'] = @{}
        }

        $settings.options.force = $Force.IsPresent -or ($settings.options.Contains('force') -and $settings.options.force)
        if ($ImportPrefix) {
            $settings.options['importPrefix'] = $ImportPrefix
        }
        if ($Delete.IsPresent) {
            $settings.options.create = $false
            $settings.options.delete = $true
        }

        if ($PlatformSpecified) {
            $settings['platforms'] = $Platform
        } elseif (-not $settings.platforms) {
            $settings['platforms'] = @('All')
        }

        return New-HydrationExecutionSetting `
            -TenantId $settings.tenant.tenantId `
            -TenantName $settings.tenant.tenantName `
            -AuthenticationMode $settings.authentication.mode `
            -ClientId $settings.authentication.clientId `
            -ClientSecret $settings.authentication.clientSecret `
            -Environment $settings.authentication.environment `
            -Options $settings.options `
            -Imports $settings.imports `
            -Platforms $settings.platforms `
            -ReportOutputPath $settings.reporting.outputPath `
            -ReportFormats $settings.reporting.formats `
            -MobileApps $settings.mobileApps
    }

    Write-Information (Format-HydrationDisplayMessage -Message 'Using parameter-based configuration' -Style 'Info' -Emoji '🧩') -InformationAction Continue

    $importsEnabled = @{
        dynamicGroups         = $All.IsPresent -or $DynamicGroups.IsPresent
        staticGroups          = $All.IsPresent -or $StaticGroups.IsPresent
        deviceFilters         = $All.IsPresent -or $DeviceFilters.IsPresent
        conditionalAccess     = $All.IsPresent -or $ConditionalAccess.IsPresent
        complianceTemplates   = $All.IsPresent -or $ComplianceTemplates.IsPresent
        openIntuneBaseline    = $All.IsPresent -or $OpenIntuneBaseline.IsPresent
        enrollmentProfiles    = $All.IsPresent -or $EnrollmentProfiles.IsPresent
        appProtection         = $All.IsPresent -or $AppProtection.IsPresent
        notificationTemplates = $All.IsPresent -or $NotificationTemplates.IsPresent
        mobileApps            = $All.IsPresent -or $MobileApps.IsPresent
        cisBaselines          = $All.IsPresent -or $CISBaselines.IsPresent
        appleUpdates          = $All.IsPresent -or $AppleUpdates.IsPresent
        securityBaselines     = $All.IsPresent -or $SecurityBaselines.IsPresent
        cloudPki              = $All.IsPresent -or $CloudPki.IsPresent
        maintenanceWindows    = $All.IsPresent -or $MaintenanceWindows.IsPresent
        remediations          = $All.IsPresent -or $Remediations.IsPresent
        endpointPrivilegeManagement = $All.IsPresent -or $EndpointPrivilegeManagement.IsPresent
        windowsUpdates        = $All.IsPresent -or $WindowsUpdates.IsPresent
    }

    if ($All.IsPresent) {
        Write-Warning 'The -All parameter includes CIS Baselines. This will significantly increase the number of imported items and import time.'
        Write-Warning 'The -All parameter includes Cloud PKI. On a tenant with the Cloud PKI license it creates a root and an issuing CA, which can be deleted only after you revoke them.'
    }

    if (-not ($importsEnabled.Values -contains $true)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("At least one target must be enabled. Use -All or specify a target switch (e.g., -DynamicGroups, -DeviceFilters, etc.)."),
            'NoTargetsEnabled',
            [System.Management.Automation.ErrorCategory]::InvalidArgument,
            $null
        )
        $CommandRuntime.ThrowTerminatingError($errorRecord)
    }

    $options = @{
        create       = $Create.IsPresent
        delete       = $Delete.IsPresent
        force        = $Force.IsPresent
        dryRun       = $WhatIfEnabled
        verbose      = $VerboseOutput.IsPresent -or $CommonVerboseEnabled
        forceConsent = $false
    }
    if ($ImportPrefix) {
        $options['importPrefix'] = $ImportPrefix
    }
    $authenticationMode = if ($Interactive) { 'interactive' } elseif ($AccessTokenProvided) { 'accessToken' } else { 'clientSecret' }
    $resolvedPlatforms = if ($Platform) { $Platform } else { @('All') }
    $resolvedReportFormats = if ($ReportFormats) { $ReportFormats } else { @('markdown') }

    New-HydrationExecutionSetting `
        -TenantId $TenantId `
        -TenantName $TenantName `
        -AuthenticationMode $authenticationMode `
        -ClientId $ClientId `
        -ClientSecret $ClientSecret `
        -Environment $Environment `
        -Options $options `
        -Imports $importsEnabled `
        -Platforms $resolvedPlatforms `
        -ReportOutputPath $ReportOutputPath `
        -ReportFormats $resolvedReportFormats
}
