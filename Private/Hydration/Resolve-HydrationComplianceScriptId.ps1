function Resolve-HydrationComplianceScriptId {
    <#
    .SYNOPSIS
        Reuses an existing compliance discovery script or creates one via Graph.
    .DESCRIPTION
        Resolves the discovery script ID for a custom compliance policy template. Reuses an
        existing script from ExistingScripts when present, fails closed if script listing
        failed, or creates the script via Invoke-HydrationGraphCreate.
    .PARAMETER Template
        Parsed custom compliance policy template object or dictionary.
    .PARAMETER ScriptDefinition
        The deviceCompliancePolicyScriptDefinition object or dictionary.
    .PARAMETER ExistingScripts
        Hashtable mapping existing compliance script display names to IDs.
    .PARAMETER ScriptListFailed
        Indicates whether prefetching existing compliance scripts failed.
    .PARAMETER StrictScriptMatch
        When true, prefixes and marks newly created scripts for strict-prefix isolation.
    .OUTPUTS
        PSCustomObject with Status ('Resolved', 'LookupFailed', 'MissingDefinition'), ScriptId, and Message.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [object]$Template,

        [Parameter()]
        [AllowNull()]
        [object]$ScriptDefinition,

        [Parameter(Mandatory)]
        [hashtable]$ExistingScripts,

        [Parameter()]
        [bool]$ScriptListFailed = $false,

        [Parameter()]
        [bool]$StrictScriptMatch = $false
    )

    function New-ComplianceScriptPayload {
        param(
            [Parameter(Mandatory)][object]$Definition,
            [Parameter(Mandatory)][string]$DisplayName,
            [Parameter(Mandatory)][string]$DetectionBase64,
            [Parameter(Mandatory)][bool]$UseStrictMarker
        )

        $scriptDescription = [string](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'description' -DefaultValue '')
        if ($UseStrictMarker) {
            $scriptDescription = New-HydrationDescription -ExistingText $scriptDescription
        }

        $publisher = [string](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'publisher' -DefaultValue '')
        $runAsAccount = [string](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'runAsAccount' -DefaultValue '')
        $payload = [ordered]@{
            description            = $scriptDescription
            detectionScriptContent = $DetectionBase64
            displayName            = $DisplayName
            enforceSignatureCheck  = [bool](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'enforceSignatureCheck' -DefaultValue $false)
            publisher              = if (-not [string]::IsNullOrWhiteSpace($publisher)) { $publisher } else { 'Publisher' }
            runAs32Bit             = [bool](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'runAs32Bit' -DefaultValue $false)
            runAsAccount           = if (-not [string]::IsNullOrWhiteSpace($runAsAccount)) { $runAsAccount } else { 'system' }
        }

        $scriptPlatform = [string](Get-HydrationPropertyValue -InputObject $Definition -PropertyName 'platform' -DefaultValue '')
        $templateODataType = [string](Get-HydrationPropertyValue -InputObject $Template -PropertyName '@odata.type' -DefaultValue '')
        if ([string]::IsNullOrWhiteSpace($scriptPlatform) -and $templateODataType -eq '#microsoft.graph.macOSCompliancePolicy') {
            $scriptPlatform = 'macOS'
        }
        if (-not [string]::IsNullOrWhiteSpace($scriptPlatform)) {
            $payload['platform'] = $scriptPlatform
        }
        return $payload
    }

    $scriptDisplayName = Get-HydrationComplianceScriptName -Template $Template

    if ($ExistingScripts.ContainsKey($scriptDisplayName)) {
        return [pscustomobject]@{ Status = 'Resolved'; ScriptId = [string]$ExistingScripts[$scriptDisplayName]; Message = $null }
    }

    if ($ScriptListFailed) {
        return [pscustomobject]@{ Status = 'LookupFailed'; ScriptId = $null; Message = 'LookupFailed' }
    }

    $detectionBase64 = [string](Get-HydrationPropertyValue -InputObject $ScriptDefinition -PropertyName 'detectionScriptContentBase64' -DefaultValue '')
    if ([string]::IsNullOrWhiteSpace($detectionBase64)) {
        return [pscustomobject]@{
            Status   = 'MissingDefinition'
            ScriptId = $null
            Message  = 'Missing detectionScriptContentBase64 in deviceCompliancePolicyScriptDefinition'
        }
    }

    $scriptBody = New-ComplianceScriptPayload -Definition $ScriptDefinition -DisplayName $scriptDisplayName -DetectionBase64 $detectionBase64 -UseStrictMarker $StrictScriptMatch
    $newScript = Invoke-HydrationGraphCreate -Uri 'beta/deviceManagement/deviceComplianceScripts' -Body ($scriptBody | ConvertTo-Json -Depth 10) -ContentType 'application/json' -ErrorAction Stop
    $ExistingScripts[$scriptDisplayName] = [string]$newScript.id
    return [pscustomobject]@{ Status = 'Resolved'; ScriptId = [string]$newScript.id; Message = $null }
}
