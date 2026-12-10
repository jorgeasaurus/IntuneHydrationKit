function ConvertTo-HydrationBaselinePayload {
    <#
    .SYNOPSIS
        Prepares a Graph API import payload from a baseline policy template object.
    .DESCRIPTION
        Clones the template object, removes read-only and metadata properties, resets
        scope tags, adds the hydration marker description, applies DisplayName, normalizes
        group policy arrays, builds clean Settings Catalog bodies, and sanitizes
        scheduledActionsForRule entries.
    .OUTPUTS
        PSCustomObject ready for ConvertTo-Json.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [psobject]$PolicyContent,

        [Parameter(Mandatory)]
        [string]$DisplayName,

        [Parameter(Mandatory)]
        [string]$Endpoint,

        [Parameter()]
        [string[]]$AdditionalReadOnlyProperties = @(
            'supportsScopeTags',
            'deviceManagementApplicabilityRuleOsEdition',
            'deviceManagementApplicabilityRuleOsVersion',
            'deviceManagementApplicabilityRuleDeviceMode',
            '@odata.id',
            '@odata.editLink',
            'creationSource',
            'settingCount',
            'priorityMetaData',
            'assignments',
            'settingDefinitions',
            'isAssigned'
        ),

        [Parameter()]
        [AllowNull()]
        [scriptblock]$TransformSetting,

        [Parameter()]
        [switch]$PreserveRawStructure
    )

    $importBody = Copy-DeepObject -InputObject $PolicyContent
    Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties $AdditionalReadOnlyProperties

    # Scope tag IDs are tenant-specific; never carry a template's IDs into the destination tenant
    Reset-BaselineScopeTag -InputObject $importBody

    # Add hydration kit tag to description
    $importBody.description = New-HydrationDescription -ExistingText $importBody.description

    # Apply import prefix to body properties
    if ($importBody.displayName) { $importBody.displayName = $DisplayName }
    if ($importBody.name) { $importBody.name = $DisplayName }

    if ($PreserveRawStructure) {
        return $importBody
    }

    # Remove root-level @odata metadata/bind and action properties except @odata.type
    # (nested @odata.bind properties such as definitionValues are preserved)
    $rootMetadataProps = @($importBody.PSObject.Properties | Where-Object {
            ($_.Name -match '@odata\.' -and $_.Name -ne '@odata.type') -or
            ($_.Name -match '^#microsoft\.graph\.')
        })
    foreach ($prop in $rootMetadataProps) {
        $importBody.PSObject.Properties.Remove($prop.Name)
    }

    if ($Endpoint -eq 'deviceManagement/groupPolicyConfigurations' -and $importBody.PSObject.Properties['definitionValues']) {
        $importBody.definitionValues = @($importBody.definitionValues)
        foreach ($definitionValue in $importBody.definitionValues) {
            if ($definitionValue -and $definitionValue.PSObject.Properties['presentationValues']) {
                $definitionValue.presentationValues = @($definitionValue.presentationValues)
            }
        }
    }

    if ($Endpoint -eq 'deviceManagement/configurationPolicies') {
        Write-Verbose "  Processing Settings Catalog policy: $DisplayName"

        $cleanBody = @{
            name         = $importBody.name
            description  = $importBody.description
            platforms    = $importBody.platforms
            technologies = $importBody.technologies
            settings     = @()
        }

        if ($importBody.roleScopeTagIds) {
            $cleanBody.roleScopeTagIds = $importBody.roleScopeTagIds
        }
        if ($importBody.templateReference -and $importBody.templateReference.templateId) {
            $cleanBody.templateReference = @{
                templateId = $importBody.templateReference.templateId
            }
        }

        if ($importBody.settings) {
            foreach ($setting in $importBody.settings) {
                $cleanSetting = $setting | ConvertTo-Json -Depth 100 -Compress | ConvertFrom-Json

                $propsToRemove = @($cleanSetting.PSObject.Properties | Where-Object {
                        $_.Name -eq 'id' -or $_.Name -match '@odata\.' -or $_.Name -eq 'settingDefinitions'
                    })
                foreach ($prop in $propsToRemove) {
                    $cleanSetting.PSObject.Properties.Remove($prop.Name)
                }

                if ($TransformSetting) {
                    & $TransformSetting $cleanSetting
                }

                $cleanBody.settings += $cleanSetting
            }
        }

        $importBody = [PSCustomObject]$cleanBody
    }

    if ($importBody.scheduledActionsForRule) {
        $cleanedActions = @()
        foreach ($action in $importBody.scheduledActionsForRule) {
            $cleanAction = @{
                ruleName = $action.ruleName
            }
            if ($action.scheduledActionConfigurations) {
                $cleanConfigs = @()
                foreach ($config in $action.scheduledActionConfigurations) {
                    $ccList = @()
                    if ($null -ne $config.notificationMessageCCList -and $config.notificationMessageCCList.Count -gt 0) {
                        $ccList = @($config.notificationMessageCCList)
                    }
                    $cleanConfig = @{
                        actionType                = $config.actionType
                        gracePeriodHours          = [int]$config.gracePeriodHours
                        notificationTemplateId    = if ($config.notificationTemplateId) { $config.notificationTemplateId } else { '' }
                        notificationMessageCCList = $ccList
                    }
                    $cleanConfigs += $cleanConfig
                }
                $cleanAction.scheduledActionConfigurations = $cleanConfigs
            }
            $cleanedActions += $cleanAction
        }
        $importBody.scheduledActionsForRule = $cleanedActions
    }

    return $importBody
}
