function Get-HydrationTuiEnvironmentOption {
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()

    @(
        [pscustomobject]@{ Number = 1; Label = 'Global'; Value = 'Global' }
        [pscustomobject]@{ Number = 2; Label = 'US Government'; Value = 'USGov' }
        [pscustomobject]@{ Number = 3; Label = 'US Government DoD'; Value = 'USGovDoD' }
        [pscustomobject]@{ Number = 4; Label = 'Germany'; Value = 'Germany' }
        [pscustomobject]@{ Number = 5; Label = 'China'; Value = 'China' }
    )
}

function Get-HydrationTuiOperationOption {
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()

    @(
        [pscustomobject]@{ Number = 1; Label = 'Create'; Options = @{ create = $true; delete = $false; dryRun = $false } }
        [pscustomobject]@{ Number = 2; Label = 'Dry-run create'; Options = @{ create = $true; delete = $false; dryRun = $true } }
        [pscustomobject]@{ Number = 3; Label = 'Delete'; Options = @{ create = $false; delete = $true; dryRun = $false } }
    )
}

function Get-HydrationTuiImportOption {
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()

    @(
        [pscustomobject]@{ Number = 1; Key = 'dynamicGroups'; Label = 'Dynamic Groups' }
        [pscustomobject]@{ Number = 2; Key = 'staticGroups'; Label = 'Static Groups' }
        [pscustomobject]@{ Number = 3; Key = 'deviceFilters'; Label = 'Device Filters' }
        [pscustomobject]@{ Number = 4; Key = 'openIntuneBaseline'; Label = 'OpenIntuneBaseline' }
        [pscustomobject]@{ Number = 5; Key = 'cisBaselines'; Label = 'CIS Baselines' }
        [pscustomobject]@{ Number = 6; Key = 'complianceTemplates'; Label = 'Compliance Templates' }
        [pscustomobject]@{ Number = 7; Key = 'appProtection'; Label = 'App Protection' }
        [pscustomobject]@{ Number = 8; Key = 'notificationTemplates'; Label = 'Notification Templates' }
        [pscustomobject]@{ Number = 9; Key = 'enrollmentProfiles'; Label = 'Enrollment Profiles' }
        [pscustomobject]@{ Number = 10; Key = 'conditionalAccess'; Label = 'Conditional Access' }
        [pscustomobject]@{ Number = 11; Key = 'mobileApps'; Label = 'Mobile Apps' }
        [pscustomobject]@{ Number = 12; Key = 'appleUpdates'; Label = 'Apple Software Updates' }
        [pscustomobject]@{ Number = 13; Key = 'remediations'; Label = 'Windows Remediations' }
        [pscustomobject]@{ Number = 14; Key = 'endpointPrivilegeManagement'; Label = 'Endpoint Privilege Management' }
        [pscustomobject]@{ Number = 15; Key = 'maintenanceWindows'; Label = 'Windows Update Maintenance Windows' }
        [pscustomobject]@{ Number = 16; Key = 'windowsUpdates'; Label = 'Windows Updates' }
        [pscustomobject]@{ Number = 17; Key = 'cloudPki'; Label = 'Cloud PKI and SCEP Certificates' }
        [pscustomobject]@{ Number = 18; Key = 'securityBaselines'; Label = 'Security Baselines' }
    )
}

function Get-HydrationTuiPlatformOption {
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()

    @(
        [pscustomobject]@{ Number = 0; Label = 'All'; Value = 'All' }
        [pscustomobject]@{ Number = 1; Label = 'Windows'; Value = 'Windows' }
        [pscustomobject]@{ Number = 2; Label = 'macOS'; Value = 'macOS' }
        [pscustomobject]@{ Number = 3; Label = 'iOS'; Value = 'iOS' }
        [pscustomobject]@{ Number = 4; Label = 'Android'; Value = 'Android' }
        [pscustomobject]@{ Number = 5; Label = 'Linux'; Value = 'Linux' }
    )
}

function ConvertTo-HydrationTuiOperationOption {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [object]$Option
    )

    return $Option.Options
}

function ConvertTo-HydrationTuiImportMap {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Option
    )

    $options = @(Get-HydrationTuiImportOption)
    $imports = @{}
    foreach ($availableOption in $options) {
        $imports[$availableOption.Key] = $false
    }

    $selectedOptions = @($Option)

    if ($selectedOptions.Count -eq 0) {
        throw 'Select at least one import target.'
    }

    foreach ($selectedOption in $selectedOptions) {
        $imports[$selectedOption.Key] = $true
    }

    return $imports
}

function ConvertTo-HydrationTuiPlatformList {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Option
    )

    $selectedOptions = @($Option)

    $selectedPlatforms = [System.Collections.Generic.List[string]]::new()
    foreach ($selectedOption in $selectedOptions) {
        $platform = $selectedOption.Value
        if ($platform -ne 'All' -and -not $selectedPlatforms.Contains($platform)) {
            $selectedPlatforms.Add($platform)
        }
    }

    if ($selectedPlatforms.Count -eq 0) {
        return @('All')
    }

    return $selectedPlatforms.ToArray()
}

function Read-HydrationTuiEnvironment {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $options = @(Get-HydrationTuiEnvironmentOption)
    Read-HydrationTuiSingleOption `
        -Title 'Azure cloud environment' `
        -Options $options `
        -Prompt 'Select environment' `
        -ConvertOption { param($option) $option.Value }
}

function Read-HydrationTuiOperation {
    [CmdletBinding()]
    param()

    $options = @(Get-HydrationTuiOperationOption)
    Read-HydrationTuiSingleOption `
        -Title 'Operation mode' `
        -Options $options `
        -Prompt 'Select operation' `
        -ConvertOption { param($option) ConvertTo-HydrationTuiOperationOption -Option $option }
}

function Read-HydrationTuiImport {
    [CmdletBinding()]
    param()

    $options = @(Get-HydrationTuiImportOption)
    Read-HydrationTuiMultiOption `
        -Title 'Import targets' `
        -Options $options `
        -Prompt 'Select one or more targets by number, separated by commas' `
        -EmptySelectionWarning 'Select at least one import target.' `
        -ConvertOptions { param($selectedOptions) ConvertTo-HydrationTuiImportMap -Option $selectedOptions }
}

function Read-HydrationTuiPlatform {
    [CmdletBinding()]
    param()

    $options = @(Get-HydrationTuiPlatformOption)
    Read-HydrationTuiMultiOption `
        -Title 'Platform filter' `
        -Options $options `
        -Prompt 'Select one or more platforms by number, separated by commas; use all for All' `
        -ExclusiveFirst `
        -AllowAllKeyword `
        -ConvertOptions { param($selectedOptions) ConvertTo-HydrationTuiPlatformList -Option $selectedOptions }
}

function Invoke-HydrationTui {
    [CmdletBinding()]
    param()

    $headerLines = @(
        'Bootstrap your Intune environment with best practice defaults.'
        'Interactive setup'
        'Type q at any prompt to cancel.'
    )

    $null = Show-HydrationTuiHeader -Lines $headerLines

    $environment = Read-HydrationTuiEnvironment
    if (-not $environment) {
        return $null
    }

    $operation = Read-HydrationTuiOperation
    if (-not $operation) {
        return $null
    }

    $imports = Read-HydrationTuiImport
    if (-not $imports) {
        return $null
    }

    $platforms = Read-HydrationTuiPlatform
    if (-not $platforms) {
        return $null
    }

    $consentPromptEnabled = Confirm-HydrationTuiChoice -Prompt 'Request Microsoft Graph consent prompt?' -Default:$false
    if ($null -eq $consentPromptEnabled) {
        return $null
    }

    $verboseEnabled = Confirm-HydrationTuiChoice -Prompt 'Enable verbose logging?' -Default:$false
    if ($null -eq $verboseEnabled) {
        return $null
    }

    return @{
        Environment          = $environment
        Operation            = $operation
        Imports              = $imports
        Platforms            = $platforms
        ConsentPromptEnabled = $consentPromptEnabled
        VerboseEnabled       = $verboseEnabled
    }
}
