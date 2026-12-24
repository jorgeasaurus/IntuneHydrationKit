function Get-HydrationCompliancePolicyScriptId {
    <#
    .SYNOPSIS
        Returns the ids of the compliance scripts that the custom compliance policies to delete use.
    .DESCRIPTION
        For runs with a custom import prefix (strict mode) only. Reads each policy whose name is the
        prefixed name of a custom compliance template and returns its
        deviceCompliancePolicyScript.deviceComplianceScriptId. Call it before the policies are deleted.
        The list of compliance scripts can lack a script that was created a moment ago; the policy
        that uses it still names it. Remove-HydrationComplianceScript checks each id before it deletes.
    .PARAMETER TemplateFiles
        The compliance template files in scope.
    .PARAMETER Policies
        The policies to delete, each with Name and Url ('/deviceManagement/deviceCompliancePolicies/<id>').
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [System.IO.FileInfo[]]$TemplateFiles,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [hashtable[]]$Policies
    )

    $policyNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($templateFile in $TemplateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
        } catch {
            Write-Verbose "Skipping compliance script lookup for '$($templateFile.FullName)': $($_.Exception.Message)"
            continue
        }
        if ($template.deviceCompliancePolicyScriptDefinition -and $template.displayName) {
            [void]$policyNames.Add("$($script:ImportPrefix)$($template.displayName)")
        }
    }

    $scriptIds = [System.Collections.Generic.List[string]]::new()
    foreach ($policy in $Policies) {
        if (-not $policyNames.Contains([string]$policy.Name) -or $policy.Url -notlike '/deviceManagement/deviceCompliancePolicies/*') {
            continue
        }
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $fullPolicy = Invoke-MgGraphRequest -Method GET -Uri "beta$($policy.Url)" -ErrorAction Stop
        } catch {
            Write-Verbose "Could not read the compliance script of '$($policy.Name)': $($_.Exception.Message)"
            continue
        }
        $scriptId = [string]$fullPolicy.deviceCompliancePolicyScript.deviceComplianceScriptId
        if ($scriptId -and -not $scriptIds.Contains($scriptId)) {
            $scriptIds.Add($scriptId)
        }
    }

    return $scriptIds.ToArray()
}
