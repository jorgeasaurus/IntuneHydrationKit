function Invoke-HydrationCustomComplianceCreate {
    <#
    .SYNOPSIS
        Creates a custom compliance policy along with its discovery script and Base64 rules.
    .DESCRIPTION
        Resolves or creates the discovery script via Resolve-HydrationComplianceScriptId,
        Base64-encodes the compliance rules JSON, populates deviceCompliancePolicyScript,
        removes deviceCompliancePolicyScriptDefinition, and posts the policy to Graph.
    .PARAMETER DisplayName
        Prefixed display name of the custom compliance policy.
    .PARAMETER TemplatePath
        Template file path for hydration result reporting.
    .PARAMETER Endpoint
        Graph endpoint path without leading 'beta/' (for example, 'deviceManagement/deviceCompliancePolicies').
    .PARAMETER ImportBody
        Prepared policy payload dictionary.
    .PARAMETER Template
        Original parsed template object or dictionary.
    .PARAMETER ExistingScripts
        Hashtable mapping existing compliance script display names to IDs.
    .PARAMETER ScriptListFailed
        Indicates whether prefetching existing compliance scripts failed.
    .PARAMETER StrictScriptMatch
        When true, applies strict-prefix naming and hydration markers to created scripts.
    .OUTPUTS
        PSCustomObject hydration result.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$DisplayName,

        [Parameter()]
        [string]$TemplatePath,

        [Parameter(Mandatory)]
        [string]$Endpoint,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$ImportBody,

        [Parameter(Mandatory)]
        [object]$Template,

        [Parameter(Mandatory)]
        [hashtable]$ExistingScripts,

        [Parameter()]
        [bool]$ScriptListFailed = $false,

        [Parameter()]
        [bool]$StrictScriptMatch = $false
    )

    function New-PolicyScriptBinding {
        param(
            [Parameter(Mandatory)][string]$ScriptId,
            [Parameter(Mandatory)][object]$RulesSource
        )

        $rulesJson = $RulesSource | ConvertTo-Json -Depth 100 -Compress
        $binding = [ordered]@{
            deviceComplianceScriptId = $ScriptId
            rulesContent             = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($rulesJson))
        }
        $templateScript = Get-HydrationPropertyValue -InputObject $Template -PropertyName 'deviceCompliancePolicyScript'
        $runInterval = Get-HydrationPropertyValue -InputObject $templateScript -PropertyName 'runIntervalInMinutes'
        if ($null -ne $runInterval -and -not [string]::IsNullOrWhiteSpace([string]$runInterval)) {
            $binding['runIntervalInMinutes'] = [int]$runInterval
        }
        return $binding
    }

    try {
        $scriptDefinition = Get-HydrationPropertyValue -InputObject $Template -PropertyName 'deviceCompliancePolicyScriptDefinition'
        $scriptResolution = Resolve-HydrationComplianceScriptId `
            -Template $Template `
            -ScriptDefinition $scriptDefinition `
            -ExistingScripts $ExistingScripts `
            -ScriptListFailed $ScriptListFailed `
            -StrictScriptMatch $StrictScriptMatch

        if ($scriptResolution.Status -eq 'LookupFailed') {
            return New-HydrationLookupFailedResult -Name $DisplayName -Path $TemplatePath -Type 'CompliancePolicy'
        }
        if ($scriptResolution.Status -eq 'MissingDefinition') {
            Write-Warning "Skipping compliance policy '$DisplayName' - no script definition found with detectionScriptContentBase64"
            return New-HydrationResult -Name $DisplayName -Path $TemplatePath -Type 'CompliancePolicy' -Action 'Failed' -Status $scriptResolution.Message
        }

        $rulesSource = Get-HydrationPropertyValue -InputObject $scriptDefinition -PropertyName 'rules'
        if ($null -eq $rulesSource) {
            Write-Warning "Skipping compliance policy '$DisplayName' - no rules found in deviceCompliancePolicyScriptDefinition"
            return New-HydrationResult -Name $DisplayName -Path $TemplatePath -Type 'CompliancePolicy' -Action 'Failed' -Status 'Missing rules in deviceCompliancePolicyScriptDefinition'
        }

        $ImportBody['deviceCompliancePolicyScript'] = New-PolicyScriptBinding -ScriptId $scriptResolution.ScriptId -RulesSource $rulesSource
        if ($ImportBody.Contains('deviceCompliancePolicyScriptDefinition')) {
            $ImportBody.Remove('deviceCompliancePolicyScriptDefinition')
        }

        $null = Invoke-HydrationGraphCreate -Uri "beta/$($Endpoint.TrimStart('/'))" -Body ($ImportBody | ConvertTo-Json -Depth 100) -ContentType 'application/json' -ErrorAction Stop
        Write-HydrationLog -Message "  Created: $DisplayName" -Level Info
        return New-HydrationResult -Name $DisplayName -Path $TemplatePath -Type 'CompliancePolicy' -Action 'Created' -Status 'Success'
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        Write-HydrationLog -Message "  Failed: $DisplayName - $($errorDetail.Message)" -Level Warning
        return New-HydrationResult -Name $DisplayName -Path $TemplatePath -Type 'CompliancePolicy' -Action 'Failed' -Status $errorDetail.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
    }
}
