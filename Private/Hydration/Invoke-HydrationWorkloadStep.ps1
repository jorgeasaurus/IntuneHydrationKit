function Write-HydrationRunStartLog {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$TenantId,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$RemoveExisting,

        [Parameter()]
        [bool]$CreateEnabled
    )

    Write-HydrationLog -Message '=== Intune Hydration Kit Started ===' -Level 'Info'
    Write-HydrationLog -Message "Loaded settings for tenant: $(Get-HydrationTenantDisplay -TenantId $TenantId)" -Level 'Info'

    if ($WhatIfEnabled) {
        Write-HydrationLog -Message 'Running in DRY-RUN mode - no changes will be made' -Level 'Warning'
    }

    if ($RemoveExisting) {
        $modeMessage = if (-not $CreateEnabled) {
            'DELETE-ONLY mode - configurations will be deleted without recreation'
        } else {
            'Remove existing enabled - matching configurations will be deleted before import'
        }
        Write-HydrationLog -Message $modeMessage -Level 'Warning'
    }
}

function Invoke-HydrationTuiSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if (-not (Test-HydrationTuiHost)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new('Invoke-IntuneHydration with zero arguments requires an interactive console. Use -SettingsPath or parameter-based invocation in non-interactive hosts.'),
            'HydrationTuiRequiresInteractiveHost',
            [System.Management.Automation.ErrorCategory]::InvalidOperation,
            $null
        )
        $CommandRuntime.ThrowTerminatingError($errorRecord)
    }

    return Invoke-HydrationTui
}

function Invoke-HydrationMobileAppsStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings,

        [Parameter(Mandatory)]
        [string[]]$Platforms,

        [Parameter()]
        [bool]$RemoveExisting,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$VerboseEnabled
    )

    $results = @()
    $mobileAppConfiguration = Get-MobileAppImportConfiguration -Settings $Settings
    $includeWindows = $Platforms -contains 'All' -or $Platforms -contains 'Windows'
    $includeMacOS = $Platforms -contains 'All' -or $Platforms -contains 'macOS'

    if ($includeWindows) {
        $winGetAppParams = @{
            RemoveExisting     = $RemoveExisting
            RemediationEnabled = $mobileAppConfiguration.remediationEnabled
            WhatIf             = $WhatIfEnabled
            Verbose            = $VerboseEnabled
        }
        if ($mobileAppConfiguration.presetId) {
            $winGetAppParams['PresetId'] = $mobileAppConfiguration.presetId
        }
        if ($mobileAppConfiguration.templateIds.Count -gt 0) {
            $winGetAppParams['TemplateId'] = $mobileAppConfiguration.templateIds
        }

        $results += @((Import-IntuneWinGetApp @winGetAppParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
    }

    if ($includeMacOS) {
        $macOSParams = @{
            Platform       = @('macOS')
            RemoveExisting = $RemoveExisting
            WhatIf         = $WhatIfEnabled
            Verbose        = $VerboseEnabled
        }
        $results += @((Import-IntuneMobileApp @macOSParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
    }

    if ($includeWindows) {
        $windowsFallbackParams = @{
            Platform       = @('Windows')
            TemplateId     = Get-WindowsLegacyMobileAppTemplateId
            RemoveExisting = $RemoveExisting
            WhatIf         = $WhatIfEnabled
            Verbose        = $VerboseEnabled
        }
        $results += @((Import-IntuneMobileApp @windowsFallbackParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey 'mobileApps')
    }

    return $results
}

function Invoke-HydrationWorkloadStep {
    <#
    .SYNOPSIS
        Executes a single catalog-defined hydration workload step and tags results with its ImportKey.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Workload,

        [Parameter(Mandatory)]
        [hashtable]$Settings,

        [Parameter(Mandatory)]
        [hashtable]$PlatformFilters,

        [Parameter(Mandatory)]
        [string]$ModuleRoot,

        [Parameter()]
        [bool]$RemoveExisting,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$VerboseEnabled
    )

    if ($Workload.StepKind -eq 'Group') {
        $groupStepParams = @{
            StepLabel      = $Workload.StepLabel
            GroupType      = $Workload.GroupType
            TemplatePath   = (Join-Path -Path $ModuleRoot -ChildPath $Workload.TemplateSubPath)
            Platforms      = $PlatformFilters[$Workload.FilterKey]
            RemoveExisting = $RemoveExisting
            WhatIfEnabled  = $WhatIfEnabled
        }
        return @((Invoke-HydrationGroupStep @groupStepParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey $Workload.ImportKey)
    }

    if ($Workload.RefreshToken) {
        $null = Update-HydrationGraphTokenIfNeeded
    }

    $stepAction = if ($RemoveExisting) { 'Deleting' } else { $Workload.CreateVerb }
    Write-HydrationLog -Message "$($Workload.StepLabel): $stepAction $($Workload.StepDescription)" -Level 'Info'

    if ($Workload.StepKind -eq 'MobileApps') {
        return Invoke-HydrationMobileAppsStep `
            -Settings $Settings `
            -Platforms @($PlatformFilters[$Workload.FilterKey]) `
            -RemoveExisting $RemoveExisting `
            -WhatIfEnabled $WhatIfEnabled `
            -VerboseEnabled $VerboseEnabled
    }

    $stepParams = @{
        RemoveExisting = $RemoveExisting
        WhatIf         = $WhatIfEnabled
        Verbose        = $VerboseEnabled
    }
    if (-not $Workload.PlatformNeutral) {
        $stepParams['Platform'] = $PlatformFilters[$Workload.FilterKey]
    }
    if (-not [string]::IsNullOrWhiteSpace($Workload.TemplateSetName)) {
        $stepParams['TemplateSetName'] = $Workload.TemplateSetName
    }

    return @((& $Workload.Command @stepParams) | Where-Object { $null -ne $_ } | Add-HydrationResultImportKey -ImportKey $Workload.ImportKey)
}

function Confirm-HydrationTuiExecution {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings
    )

    $null = Show-HydrationTuiReview -Settings $Settings
    $confirmed = Confirm-HydrationTuiChoice -Prompt 'Run hydration with these settings?' -Default:$false -ClearScreen:$false
    if (-not $confirmed) {
        Write-Warning 'Interactive setup cancelled. No hydration actions were run.'
        return $false
    }

    return $true
}

function Invoke-HydrationWorkloadPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings,

        [Parameter(Mandatory)]
        [hashtable]$PlatformFilters,

        [Parameter(Mandatory)]
        [string]$ModuleRoot,

        [Parameter()]
        [bool]$RemoveExisting,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$VerboseEnabled
    )

    $allResults = @()
    foreach ($workload in (Get-HydrationWorkloadCatalog)) {
        if (-not $Settings.imports[$workload.ImportKey]) {
            continue
        }

        $allResults += @(Invoke-HydrationWorkloadStep `
                -Workload $workload `
                -Settings $Settings `
                -PlatformFilters $PlatformFilters `
                -ModuleRoot $ModuleRoot `
                -RemoveExisting $RemoveExisting `
                -WhatIfEnabled $WhatIfEnabled `
                -VerboseEnabled $VerboseEnabled)
    }

    return , $allResults
}

function Connect-HydrationRunSession {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings,

        [Parameter(Mandatory)]
        [hashtable]$PlatformFilters,

        [Parameter(Mandatory)]
        [hashtable]$MobileAppConfiguration,

        [Parameter()]
        [AllowNull()]
        [SecureString]$AccessToken,

        [Parameter()]
        [bool]$CreateEnabled,

        [Parameter()]
        [bool]$DeleteEnabled,

        [Parameter()]
        [bool]$VerboseEnabled
    )

    Write-HydrationLog -Message 'Step 1: Authenticating to Microsoft Graph' -Level 'Info'

    $authParams = Get-HydrationAuthParameters `
        -AuthenticationSettings $Settings.authentication `
        -TenantId $Settings.tenant.tenantId `
        -AccessToken $AccessToken
    $requiredGraphScopes = Get-HydrationGraphScopes `
        -Imports $Settings.imports `
        -Create:$CreateEnabled `
        -Delete:$DeleteEnabled `
        -MobileAppConfiguration $MobileAppConfiguration `
        -MobileAppPlatforms $PlatformFilters.MobileApps

    if ($Settings.authentication.mode -eq 'interactive') {
        $authParams['Scopes'] = $requiredGraphScopes
        $authParams['ForceConsent'] = [bool]$Settings.options.forceConsent
    }
    $authParams['Verbose'] = $VerboseEnabled

    # Always connect to Graph API (needed for dry-run to check existing policies)
    Connect-IntuneHydration @authParams
    if ([string]::IsNullOrWhiteSpace($Settings.tenant.tenantId) -and $script:HydrationState.TenantId) {
        $Settings.tenant['tenantId'] = $script:HydrationState.TenantId
    }

    return , [string[]]$requiredGraphScopes
}
