function Get-HydrationSettingsSchema {
    [CmdletBinding()]
    param()

    $moduleRoot = if (Get-Command -Name 'Get-HydrationModuleRoot' -ErrorAction SilentlyContinue) {
        Get-HydrationModuleRoot
    } elseif ($script:ModuleRoot -and (Test-Path -Path $script:ModuleRoot)) {
        $script:ModuleRoot
    } else {
        Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    }
    $schemaPath = Join-Path -Path $moduleRoot -ChildPath 'settings.schema.json'

    if (-not (Test-Path -Path $schemaPath)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Settings schema not found at '$schemaPath'."),
            'SettingsSchemaNotFound',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound,
            $schemaPath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $schemaContent = Get-Content -Path $schemaPath -Raw -Encoding utf8 -ErrorAction Stop
    return $schemaContent | ConvertFrom-Json -AsHashtable
}

function Invoke-HydrationSettingsValidationError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter(Mandatory)]
        [string]$ErrorId,

        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorCategory]$Category,

        [Parameter()]
        [AllowNull()]
        [object]$TargetObject,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    $errorRecord = [System.Management.Automation.ErrorRecord]::new(
        [System.Exception]::new($Message),
        $ErrorId,
        $Category,
        $TargetObject
    )
    $CommandRuntime.ThrowTerminatingError($errorRecord)
}

function Get-HydrationSchemaType {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$TypeValue
    )

    if ($null -eq $TypeValue) {
        return @()
    }

    return @($TypeValue)
}

function Test-HydrationStringSchemaValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [hashtable]$ValueSchema,

        [Parameter(Mandatory)]
        [string]$ValuePath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    $invalidData = [System.Management.Automation.ErrorCategory]::InvalidData
    if ($Value -isnot [string]) {
        Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' must be a string." -ErrorId 'InvalidSettingsType' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
    }

    if ($ValueSchema.enum -and $Value -notin $ValueSchema.enum) {
        Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' must be one of: $($ValueSchema.enum -join ', ')." -ErrorId 'InvalidSettingsEnum' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
    }

    if ($ValueSchema.pattern -and $Value -notmatch $ValueSchema.pattern) {
        Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' does not match the required format." -ErrorId 'InvalidSettingsPattern' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
    }
}

function Test-HydrationArraySchemaValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Value,

        [Parameter(Mandatory)]
        [hashtable]$ValueSchema,

        [Parameter(Mandatory)]
        [string]$ValuePath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if ($Value -isnot [System.Array]) {
        Invoke-HydrationSettingsValidationError `
            -Message "Property '$ValuePath' must be an array." `
            -ErrorId 'InvalidSettingsType' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
            -TargetObject $ValuePath `
            -CommandRuntime $CommandRuntime
    }

    if (-not $ValueSchema.items) {
        return
    }

    for ($i = 0; $i -lt $Value.Count; $i++) {
        Test-HydrationValueMatchesSchema -Value $Value[$i] -ValueSchema $ValueSchema.items -ValuePath "$ValuePath[$i]" -CommandRuntime $CommandRuntime
    }
}

function Test-HydrationValueMatchesSchema {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Value,

        [Parameter(Mandatory)]
        [hashtable]$ValueSchema,

        [Parameter(Mandatory)]
        [string]$ValuePath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    $invalidData = [System.Management.Automation.ErrorCategory]::InvalidData
    $schemaTypes = Get-HydrationSchemaType -TypeValue $ValueSchema.type

    if ($null -eq $Value) {
        if ('null' -notin $schemaTypes) {
            Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' cannot be null." -ErrorId 'InvalidSettingsNull' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
        }
        return
    }

    if ('object' -in $schemaTypes) {
        if ($Value -isnot [System.Collections.IDictionary]) {
            Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' must be an object." -ErrorId 'InvalidSettingsType' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
        }
        Resolve-HydrationSettingsObject -SettingsObject $Value -ObjectSchema $ValueSchema -ObjectPath $ValuePath -CommandRuntime $CommandRuntime
        return
    }

    if ('array' -in $schemaTypes) {
        Test-HydrationArraySchemaValue -Value $Value -ValueSchema $ValueSchema -ValuePath $ValuePath -CommandRuntime $CommandRuntime
        return
    }

    if ('string' -in $schemaTypes) {
        Test-HydrationStringSchemaValue -Value $Value -ValueSchema $ValueSchema -ValuePath $ValuePath -CommandRuntime $CommandRuntime
        return
    }

    if ('boolean' -in $schemaTypes -and $Value -isnot [bool]) {
        Invoke-HydrationSettingsValidationError -Message "Property '$ValuePath' must be a boolean." -ErrorId 'InvalidSettingsType' -Category $invalidData -TargetObject $ValuePath -CommandRuntime $CommandRuntime
    }
}

function Assert-HydrationNoUnknownSettingKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$SettingsObject,

        [Parameter(Mandatory)]
        [hashtable]$ObjectSchema,

        [Parameter(Mandatory)]
        [string]$ObjectPath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    # Key lookups are case-sensitive, so a misspelled or mis-cased key would silently take the schema
    # default: "dryrun": true would run live. The message names keys only, never their values.
    if (-not $ObjectSchema.ContainsKey('additionalProperties') -or $ObjectSchema.additionalProperties -ne $false) {
        return
    }

    $knownKeys = @($ObjectSchema.properties.Keys)
    $unknownKeys = [System.Collections.Generic.List[string]]::new()
    foreach ($key in @($SettingsObject.Keys | Sort-Object)) {
        if ($key -cin $knownKeys) {
            continue
        }
        $suggestion = $knownKeys | Where-Object { $_ -eq $key } | Select-Object -First 1
        $label = if ($suggestion) { "$ObjectPath.$key (did you mean '$suggestion'?)" } else { "$ObjectPath.$key" }
        $unknownKeys.Add($label)
    }

    if ($unknownKeys.Count -gt 0) {
        Invoke-HydrationSettingsValidationError `
            -Message "Unknown setting(s): $($unknownKeys -join ', '). Keys are case-sensitive." `
            -ErrorId 'UnknownSetting' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
            -TargetObject $ObjectPath `
            -CommandRuntime $CommandRuntime
    }
}

function Initialize-HydrationMissingSettingDefault {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$SettingsObject,

        [Parameter(Mandatory)]
        [string]$PropertyName,

        [Parameter(Mandatory)]
        [hashtable]$PropertySchema
    )

    if ($PropertySchema.ContainsKey('default')) {
        $SettingsObject[$PropertyName] = $PropertySchema.default
        return $true
    }

    $isObjectSchema = ((Get-HydrationSchemaType -TypeValue $PropertySchema.type) -contains 'object') -and $PropertySchema.properties
    if (-not $isObjectSchema) {
        return $false
    }

    foreach ($nestedName in @($PropertySchema.properties.Keys)) {
        if ($PropertySchema.properties[$nestedName].ContainsKey('default')) {
            $SettingsObject[$PropertyName] = @{}
            return $true
        }
    }

    return $false
}

function Resolve-HydrationSettingsObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$SettingsObject,

        [Parameter(Mandatory)]
        [hashtable]$ObjectSchema,

        [Parameter(Mandatory)]
        [string]$ObjectPath,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    Assert-HydrationNoUnknownSettingKey -SettingsObject $SettingsObject -ObjectSchema $ObjectSchema -ObjectPath $ObjectPath -CommandRuntime $CommandRuntime

    foreach ($requiredProperty in @($ObjectSchema.required | Where-Object { $null -ne $_ })) {
        if (-not $SettingsObject.Contains($requiredProperty)) {
            Invoke-HydrationSettingsValidationError `
                -Message "Missing required field: $ObjectPath.$requiredProperty" `
                -ErrorId 'MissingRequiredSetting' `
                -Category ([System.Management.Automation.ErrorCategory]::InvalidData) `
                -TargetObject "$ObjectPath.$requiredProperty" `
                -CommandRuntime $CommandRuntime
        }
    }

    foreach ($propertyName in @($ObjectSchema.properties.Keys | Where-Object { $null -ne $_ })) {
        $propertySchema = $ObjectSchema.properties[$propertyName]
        $hasProperty = $SettingsObject.Contains($propertyName)

        if (-not $hasProperty) {
            $hasProperty = Initialize-HydrationMissingSettingDefault -SettingsObject $SettingsObject -PropertyName $propertyName -PropertySchema $propertySchema
        }

        if ($hasProperty) {
            Test-HydrationValueMatchesSchema -Value $SettingsObject[$propertyName] -ValueSchema $propertySchema -ValuePath "$ObjectPath.$propertyName" -CommandRuntime $CommandRuntime
        }
    }
}

function Resolve-HydrationSettingsSchema {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings,

        [Parameter(Mandatory)]
        [hashtable]$Schema,

        [Parameter()]
        [string]$SchemaPath = 'root'
    )

    Resolve-HydrationSettingsObject -SettingsObject $Settings -ObjectSchema $Schema -ObjectPath $SchemaPath -CommandRuntime $PSCmdlet

    if ($Settings.authentication.mode -eq 'clientSecret') {
        $invalidData = [System.Management.Automation.ErrorCategory]::InvalidData
        if ([string]::IsNullOrWhiteSpace($Settings.authentication.clientId)) {
            Invoke-HydrationSettingsValidationError -Message 'Missing required field for clientSecret authentication: root.authentication.clientId' -ErrorId 'MissingClientId' -Category $invalidData -TargetObject 'root.authentication.clientId' -CommandRuntime $PSCmdlet
        }

        if ([string]::IsNullOrWhiteSpace($Settings.authentication.clientSecret)) {
            Invoke-HydrationSettingsValidationError -Message 'Missing required field for clientSecret authentication: root.authentication.clientSecret' -ErrorId 'MissingClientSecret' -Category $invalidData -TargetObject 'root.authentication.clientSecret' -CommandRuntime $PSCmdlet
        }
    }

    return $Settings
}

function Resolve-HydrationMobileAppSetting {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [AllowNull()]
        [System.Collections.IDictionary]$MobileApps
    )

    $mobileAppSettings = @{
        presetId    = $null
        templateIds = @()
        remediation = @{
            enabled = $true
        }
    }

    if (-not $MobileApps) {
        return $mobileAppSettings
    }

    if ($MobileApps.Contains('presetId')) {
        $mobileAppSettings.presetId = $MobileApps.presetId
    }

    if ($MobileApps.Contains('templateIds') -and $null -ne $MobileApps.templateIds) {
        $mobileAppSettings.templateIds = @($MobileApps.templateIds)
    }

    if ($MobileApps.Contains('remediation') -and $MobileApps.remediation -and $MobileApps.remediation.Contains('enabled')) {
        $mobileAppSettings.remediation.enabled = [bool]$MobileApps.remediation.enabled
    }

    return $mobileAppSettings
}

function New-HydrationExecutionSetting {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [string]$TenantId,

        [Parameter()]
        [string]$TenantName,

        [Parameter(Mandatory)]
        [ValidateSet('interactive', 'clientSecret', 'accessToken')]
        [string]$AuthenticationMode,

        [Parameter()]
        [string]$ClientId,

        [Parameter()]
        [object]$ClientSecret,

        [Parameter()]
        [string]$Environment = 'Global',

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Options,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Imports,

        [Parameter()]
        [string[]]$Platforms = @('All'),

        [Parameter()]
        [string]$ReportOutputPath,

        [Parameter()]
        [string[]]$ReportFormats = @('markdown'),

        [Parameter()]
        [System.Collections.IDictionary]$MobileApps
    )

    $mobileAppSettings = Resolve-HydrationMobileAppSetting -MobileApps $MobileApps

    $importSettings = @{}
    foreach ($importKey in $Imports.Keys) {
        $importSettings[$importKey] = [bool]$Imports[$importKey]
    }

    $executionSetting = @{
        tenant         = @{
            tenantId   = $TenantId
            tenantName = $TenantName
        }
        authentication = @{
            mode         = $AuthenticationMode
            clientId     = $ClientId
            clientSecret = $ClientSecret
            environment  = if ($Environment) { $Environment } else { 'Global' }
        }
        options        = @{
            create       = [bool]$Options.create
            delete       = [bool]$Options.delete
            force        = [bool]$Options.force
            dryRun       = [bool]$Options.dryRun
            verbose      = [bool]$Options.verbose
            forceConsent = [bool]$Options.forceConsent
        }
        imports        = $importSettings
        mobileApps     = $mobileAppSettings
        reporting      = @{
            outputPath = if ($ReportOutputPath) { $ReportOutputPath } else { $null }
            formats    = if ($ReportFormats) { $ReportFormats } else { @('markdown') }
        }
        platforms      = if ($Platforms) { $Platforms } else { @('All') }
    }

    # Present only for a custom prefix, so a default run's settings stay as they were
    if ($Options.Contains('importPrefix') -and -not [string]::IsNullOrEmpty($Options.importPrefix) -and $Options.importPrefix -cne '[IHD] ') {
        $executionSetting.options['importPrefix'] = [string]$Options.importPrefix
    }

    return $executionSetting
}

function Resolve-HydrationTuiExecutionSetting {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [AllowNull()]
        [hashtable]$TuiSelection,

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$CommonVerboseEnabled,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if (-not $TuiSelection) {
        Invoke-HydrationSettingsValidationError `
            -Message 'TUI selection data is required for interactive TUI invocation.' `
            -ErrorId 'TuiSelectionRequired' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $null `
            -CommandRuntime $CommandRuntime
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

    return New-HydrationExecutionSetting `
        -TenantId $TuiSelection.TenantId `
        -AuthenticationMode 'interactive' `
        -Environment $(if ($TuiSelection.Environment) { $TuiSelection.Environment } else { 'Global' }) `
        -Options $options `
        -Imports $TuiSelection.Imports `
        -Platforms $(if ($TuiSelection.Platforms) { $TuiSelection.Platforms } else { @('All') }) `
        -ReportFormats @('markdown')
}

function Resolve-HydrationFileExecutionSetting {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$BoundParameters,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    $settingsPath = [string]$BoundParameters['SettingsPath']
    $settings = Import-HydrationSettings -Path $settingsPath
    Write-Information (Format-HydrationDisplayMessage -Message "Loaded settings from: $settingsPath" -Style 'Info' -Emoji '📄') -InformationAction Continue

    $accessTokenProvided = $BoundParameters.ContainsKey('AccessToken')
    $authenticationMode = $settings.authentication.mode
    if ($authenticationMode -eq 'accessToken' -and -not $accessTokenProvided) {
        Invoke-HydrationSettingsValidationError `
            -Message "The settings file sets authentication.mode to 'accessToken'. Pass the token with -AccessToken; it is never read from the settings file." `
            -ErrorId 'AccessTokenRequired' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $settingsPath `
            -CommandRuntime $CommandRuntime
    }
    if ($accessTokenProvided -and $authenticationMode -ne 'accessToken') {
        Invoke-HydrationSettingsValidationError `
            -Message "-AccessToken needs authentication.mode 'accessToken' in the settings file, which sets '$authenticationMode'." `
            -ErrorId 'AccessTokenModeMismatch' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $settingsPath `
            -CommandRuntime $CommandRuntime
    }

    if (-not $settings.options) {
        $settings['options'] = @{}
    }

    $settings.options.force = [bool]$BoundParameters['Force'] -or ($settings.options.Contains('force') -and $settings.options.force)
    if ($BoundParameters['ImportPrefix']) {
        $settings.options['importPrefix'] = [string]$BoundParameters['ImportPrefix']
    }
    if ([bool]$BoundParameters['Delete']) {
        $settings.options.create = $false
        $settings.options.delete = $true
    }

    if ($BoundParameters.ContainsKey('Platform')) {
        $settings['platforms'] = [string[]]$BoundParameters['Platform']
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

function Resolve-HydrationParameterExecutionSetting {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$BoundParameters,

        [Parameter()]
        [string]$DefaultEnvironment = 'Global',

        [Parameter()]
        [string[]]$DefaultPlatform = @('All'),

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$CommonVerboseEnabled,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    Write-Information (Format-HydrationDisplayMessage -Message 'Using parameter-based configuration' -Style 'Info' -Emoji '🧩') -InformationAction Continue

    $allSelected = [bool]$BoundParameters['All']
    $importsEnabled = @{}
    foreach ($workload in (Get-HydrationWorkloadCatalog)) {
        $importsEnabled[$workload.ImportKey] = $allSelected -or [bool]$BoundParameters[$workload.SwitchName]
    }

    if ($allSelected) {
        Write-Warning 'The -All parameter includes CIS Baselines. This will significantly increase the number of imported items and import time.'
        Write-Warning 'The -All parameter includes Cloud PKI. On a tenant with the Cloud PKI license it creates a root and an issuing CA, which can be deleted only after you revoke them.'
    }

    if (-not ($importsEnabled.Values -contains $true)) {
        Invoke-HydrationSettingsValidationError `
            -Message 'At least one target must be enabled. Use -All or specify a target switch (e.g., -DynamicGroups, -DeviceFilters, etc.).' `
            -ErrorId 'NoTargetsEnabled' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $null `
            -CommandRuntime $CommandRuntime
    }

    $options = @{
        create       = [bool]$BoundParameters['Create']
        delete       = [bool]$BoundParameters['Delete']
        force        = [bool]$BoundParameters['Force']
        dryRun       = $WhatIfEnabled
        verbose      = [bool]$BoundParameters['VerboseOutput'] -or $CommonVerboseEnabled
        forceConsent = $false
    }
    if ($BoundParameters['ImportPrefix']) {
        $options['importPrefix'] = [string]$BoundParameters['ImportPrefix']
    }

    $authenticationMode = if ([bool]$BoundParameters['Interactive']) {
        'interactive'
    } elseif ($BoundParameters.ContainsKey('AccessToken')) {
        'accessToken'
    } else {
        'clientSecret'
    }

    $resolvedEnvironment = if ($BoundParameters.ContainsKey('Environment')) { [string]$BoundParameters['Environment'] } else { $DefaultEnvironment }
    $resolvedPlatforms = if ($BoundParameters.ContainsKey('Platform')) { [string[]]$BoundParameters['Platform'] } else { $DefaultPlatform }
    $resolvedReportFormats = if ($BoundParameters['ReportFormats']) { [string[]]$BoundParameters['ReportFormats'] } else { @('markdown') }

    return New-HydrationExecutionSetting `
        -TenantId ([string]$BoundParameters['TenantId']) `
        -TenantName ([string]$BoundParameters['TenantName']) `
        -AuthenticationMode $authenticationMode `
        -ClientId ([string]$BoundParameters['ClientId']) `
        -ClientSecret $BoundParameters['ClientSecret'] `
        -Environment $resolvedEnvironment `
        -Options $options `
        -Imports $importsEnabled `
        -Platforms $resolvedPlatforms `
        -ReportOutputPath ([string]$BoundParameters['ReportOutputPath']) `
        -ReportFormats $resolvedReportFormats
}

function Resolve-HydrationExecutionSettings {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$ParameterSetName,

        [Parameter()]
        [System.Collections.IDictionary]$BoundParameters = @{},

        [Parameter()]
        [string]$DefaultEnvironment = 'Global',

        [Parameter()]
        [string[]]$DefaultPlatform = @('All'),

        [Parameter()]
        [bool]$WhatIfEnabled,

        [Parameter()]
        [bool]$CommonVerboseEnabled,

        [Parameter()]
        [AllowNull()]
        [hashtable]$TuiSelection,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if ($ParameterSetName -eq 'InteractiveTui') {
        return Resolve-HydrationTuiExecutionSetting `
            -TuiSelection $TuiSelection `
            -WhatIfEnabled $WhatIfEnabled `
            -CommonVerboseEnabled $CommonVerboseEnabled `
            -CommandRuntime $CommandRuntime
    }

    if ($ParameterSetName -eq 'SettingsFile') {
        return Resolve-HydrationFileExecutionSetting `
            -BoundParameters $BoundParameters `
            -CommandRuntime $CommandRuntime
    }

    return Resolve-HydrationParameterExecutionSetting `
        -BoundParameters $BoundParameters `
        -DefaultEnvironment $DefaultEnvironment `
        -DefaultPlatform $DefaultPlatform `
        -WhatIfEnabled $WhatIfEnabled `
        -CommonVerboseEnabled $CommonVerboseEnabled `
        -CommandRuntime $CommandRuntime
}

function Test-HydrationOperationSettings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [bool]$CreateEnabled,

        [Parameter(Mandatory)]
        [bool]$DeleteEnabled,

        [Parameter(Mandatory)]
        [Alias('ForceDelete')]
        [bool]$Force,

        [Parameter(Mandatory)]
        [bool]$WhatIfEnabled,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    if ($CreateEnabled -and $DeleteEnabled) {
        Invoke-HydrationSettingsValidationError `
            -Message "Only one of 'create' or 'delete' options can be true. Current settings: create=$CreateEnabled, delete=$DeleteEnabled" `
            -ErrorId 'MutuallyExclusiveOptions' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $null `
            -CommandRuntime $CommandRuntime
    }

    if (-not $CreateEnabled -and -not $DeleteEnabled) {
        Invoke-HydrationSettingsValidationError `
            -Message "At least one of 'create' or 'delete' options must be true. Current settings: create=$CreateEnabled, delete=$DeleteEnabled" `
            -ErrorId 'NoOperationSelected' `
            -Category ([System.Management.Automation.ErrorCategory]::InvalidArgument) `
            -TargetObject $null `
            -CommandRuntime $CommandRuntime
    }

    if ($DeleteEnabled -and -not $Force -and -not $WhatIfEnabled) {
        if (-not $CommandRuntime.ShouldContinue('Proceed with delete operations?', 'Delete mode will remove Intune configurations created by the hydration kit.')) {
            Write-Warning 'Delete operation cancelled by user confirmation.'
            return $false
        }
    }

    return $true
}

function Write-HydrationExecutionSettingsSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings
    )

    $summaryLines = @(
        (Format-HydrationDisplayMessage -Message "Target Tenant: $(Get-HydrationTenantDisplay -TenantId $Settings.tenant.tenantId)" -Style 'Info' -Emoji '🎯')
    )

    if ($Settings.tenant.tenantName) {
        $summaryLines += Format-HydrationDisplayMessage -Message "Tenant Name: $($Settings.tenant.tenantName)" -Style 'Info' -Emoji '🏢'
    }

    $summaryLines += @(
        (Format-HydrationDisplayMessage -Message "Authentication Mode: $($Settings.authentication.mode)" -Style 'Info' -Emoji '🔐')
        (Format-HydrationDisplayMessage -Message 'Options:' -Style 'Section' -Emoji '⚙️')
        (Format-HydrationDisplayMessage -Message (($Settings.options | Out-String -Width 120).TrimEnd()) -Style 'Muted')
        (Format-HydrationDisplayMessage -Message 'Imports Enabled:' -Style 'Section' -Emoji '📦')
        (Format-HydrationDisplayMessage -Message (($Settings.imports | Out-String -Width 120).TrimEnd()) -Style 'Muted')
        (Format-HydrationDisplayMessage -Message "Platform Filter: $($Settings.platforms -join ', ')" -Style 'Info' -Emoji '🧭')
    )

    if ($Settings.options.importPrefix) {
        $summaryLines += Format-HydrationDisplayMessage -Message "Import Prefix: '$($Settings.options.importPrefix)' (only objects named with it count as existing or are deleted)" -Style 'Warning' -Emoji '🏷️'
    }

    foreach ($summaryLine in $summaryLines) {
        Write-Information $summaryLine -InformationAction Continue
    }
}
