#Requires -Version 7.0

<#
.SYNOPSIS
    Builds a Security Baseline settings catalog template from a Microsoft baseline template definition.

.DESCRIPTION
    Reads a Microsoft security baseline template definition, as returned by
    GET beta/deviceManagement/configurationPolicyTemplates('{id}')?$expand=settingTemplates,
    and writes a configuration policy JSON file that sets every setting to the Microsoft default.
    That is the policy the Intune admin center creates when an admin accepts the baseline defaults.

    The output keeps the baseline templateReference and each settingInstanceTemplateReference and
    settingValueTemplateReference, so the imported policy stays linked to its baseline version.
    Values inside collections (group, choice, and simple collections) and the children of group
    collection values carry no template reference, as in Defender for Endpoint baseline policies
    exported from Graph.

.PARAMETER TemplatePath
    Path to the baseline template definition JSON. It must contain a settingTemplates array.

.PARAMETER OutputPath
    Path of the policy JSON file to write.

.PARAMETER Name
    Policy name. Defaults to the output file name without its extension.

.EXAMPLE
    ./scripts/ConvertFrom-SecurityBaselineTemplate.ps1 -TemplatePath ./90316f12-246d-44c6-a767-f87692e86083_3.json -OutputPath './Templates/SecurityBaselines/WINDOWS/IntuneManagement/SettingsCatalog/Win - Security Baseline - Microsoft 365 Apps for Enterprise - Version 2512.json'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string]$TemplatePath,

    [Parameter(Mandatory)]
    [string]$OutputPath,

    [Parameter()]
    [string]$Name
)

$ErrorActionPreference = 'Stop'

$graphType = '#microsoft.graph.deviceManagementConfiguration'

function New-InstanceTemplateReference {
    param([string]$Id)
    [ordered]@{
        '@odata.type'             = "${graphType}SettingInstanceTemplateReference"
        settingInstanceTemplateId = $Id
    }
}

function New-ValueTemplateReference {
    param([string]$Id)
    [ordered]@{
        '@odata.type'          = "${graphType}SettingValueTemplateReference"
        settingValueTemplateId = $Id
        useTemplateDefault     = $false
    }
}

function ConvertTo-SimpleSettingValue {
    param(
        [Parameter(Mandatory)]
        [psobject]$ValueTemplate,

        [Parameter()]
        [bool]$WithReference
    )

    $default = $ValueTemplate.defaultValue
    if ($null -eq $default) {
        throw "Value template $($ValueTemplate.settingValueTemplateId) has no default value"
    }

    $valueType = switch -Regex ($ValueTemplate.'@odata.type') {
        'IntegerSettingValueTemplate$' { 'IntegerSettingValue' }
        'StringSettingValueTemplate$' { 'StringSettingValue' }
        default { throw "Unsupported simple value template type: $($ValueTemplate.'@odata.type')" }
    }

    $value = [ordered]@{ '@odata.type' = "$graphType$valueType" }
    $value.settingValueTemplateReference = if ($WithReference) { New-ValueTemplateReference -Id $ValueTemplate.settingValueTemplateId } else { $null }
    $value.value = if ($valueType -eq 'IntegerSettingValue') { [int]$default.constantValue } else { [string]$default.constantValue }
    return $value
}

function ConvertTo-ChoiceSettingValue {
    param(
        [Parameter(Mandatory)]
        [psobject]$ValueTemplate,

        [Parameter()]
        [bool]$WithReference,

        [Parameter()]
        [bool]$ChildReferences
    )

    $default = $ValueTemplate.defaultValue
    if ($null -eq $default -or [string]::IsNullOrEmpty($default.settingDefinitionOptionId)) {
        throw "Value template $($ValueTemplate.settingValueTemplateId) has no default option"
    }

    $value = [ordered]@{ '@odata.type' = "${graphType}ChoiceSettingValue" }
    $value.settingValueTemplateReference = if ($WithReference) { New-ValueTemplateReference -Id $ValueTemplate.settingValueTemplateId } else { $null }
    $value.value = $default.settingDefinitionOptionId
    $value.children = @(foreach ($child in @($default.children)) {
            if ($null -ne $child) { ConvertTo-SettingInstance -InstanceTemplate $child -WithReference $ChildReferences }
        })
    return $value
}

function ConvertTo-SettingInstance {
    param(
        [Parameter(Mandatory)]
        [psobject]$InstanceTemplate,

        [Parameter()]
        [bool]$WithReference = $true
    )

    $templateType = $InstanceTemplate.'@odata.type'
    $instanceType = $templateType -replace '^#microsoft\.graph\.deviceManagementConfiguration', '' -replace 'Template$', ''

    $instance = [ordered]@{
        '@odata.type'                    = "$graphType$instanceType"
        settingDefinitionId              = $InstanceTemplate.settingDefinitionId
        settingInstanceTemplateReference = if ($WithReference) { New-InstanceTemplateReference -Id $InstanceTemplate.settingInstanceTemplateId } else { $null }
    }

    switch ($instanceType) {
        'ChoiceSettingInstance' {
            $instance.choiceSettingValue = ConvertTo-ChoiceSettingValue -ValueTemplate $InstanceTemplate.choiceSettingValueTemplate -WithReference $WithReference -ChildReferences $WithReference
        }
        'SimpleSettingInstance' {
            $instance.simpleSettingValue = ConvertTo-SimpleSettingValue -ValueTemplate $InstanceTemplate.simpleSettingValueTemplate -WithReference $WithReference
        }
        'ChoiceSettingCollectionInstance' {
            $instance.choiceSettingCollectionValue = @(foreach ($valueTemplate in @($InstanceTemplate.choiceSettingCollectionValueTemplate)) {
                    ConvertTo-ChoiceSettingValue -ValueTemplate $valueTemplate -WithReference $false -ChildReferences $false
                })
        }
        'SimpleSettingCollectionInstance' {
            $instance.simpleSettingCollectionValue = @(foreach ($valueTemplate in @($InstanceTemplate.simpleSettingCollectionValueTemplate)) {
                    ConvertTo-SimpleSettingValue -ValueTemplate $valueTemplate -WithReference $false
                })
        }
        'GroupSettingCollectionInstance' {
            $instance.groupSettingCollectionValue = @(foreach ($valueTemplate in @($InstanceTemplate.groupSettingCollectionValueTemplate)) {
                    [ordered]@{
                        '@odata.type'                 = "${graphType}GroupSettingValue"
                        settingValueTemplateReference = $null
                        children                      = @(foreach ($child in @($valueTemplate.children)) {
                                ConvertTo-SettingInstance -InstanceTemplate $child -WithReference $false
                            })
                    }
                })
        }
        default { throw "Unsupported setting instance template type: $templateType" }
    }

    return $instance
}

$template = Get-Content -LiteralPath $TemplatePath -Raw | ConvertFrom-Json
if (-not $template.settingTemplates) {
    throw "Template file '$TemplatePath' has no settingTemplates. Expand settingTemplates when exporting it."
}
if ($template.templateFamily -ne 'baseline') {
    throw "Template '$($template.id)' is not a security baseline (templateFamily: $($template.templateFamily))"
}

if (-not $Name) {
    $Name = [System.IO.Path]::GetFileNameWithoutExtension($OutputPath)
}

$settingIndex = 0
$settings = @(foreach ($settingTemplate in @($template.settingTemplates)) {
        [ordered]@{
            '@odata.type'   = "${graphType}Setting"
            id              = [string]($settingIndex++)
            settingInstance = ConvertTo-SettingInstance -InstanceTemplate $settingTemplate.settingInstanceTemplate
        }
    })

$policy = [ordered]@{
    '@odata.type'     = "${graphType}Policy"
    name              = $Name
    description       = "$($template.displayName) ($($template.displayVersion)) with the Microsoft default values."
    platforms         = $template.platforms
    technologies      = $template.technologies
    roleScopeTagIds   = @('0')
    templateReference = [ordered]@{
        '@odata.type'          = "${graphType}PolicyTemplateReference"
        templateId             = $template.id
        templateFamily         = $template.templateFamily
        templateDisplayName    = $template.displayName
        templateDisplayVersion = $template.displayVersion
    }
    settings          = $settings
}

if ($PSCmdlet.ShouldProcess($OutputPath, "Write $($settings.Count) settings from $($template.id)")) {
    $json = $policy | ConvertTo-Json -Depth 100
    [System.IO.File]::WriteAllText($OutputPath, ($json -replace "`r`n", "`n") + "`n", [System.Text.UTF8Encoding]::new($false))
    Write-Output "Wrote $($settings.Count) settings to $OutputPath"
}
