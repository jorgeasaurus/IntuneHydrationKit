function Remove-HydrationComplianceScript {
    <#
    .SYNOPSIS
        Deletes the compliance scripts of the custom compliance templates.
    .DESCRIPTION
        For runs with a custom import prefix (strict mode) only. A script is deleted when its name is
        the one Get-HydrationComplianceScriptName gives a template and it carries the hydration marker.
        Call it after the compliance policies are deleted: Intune refuses to delete a script a policy
        still uses, and that 400 becomes a Skipped result.
    .PARAMETER TemplateFiles
        The compliance template files in scope.
    .PARAMETER LinkedScriptId
        Ids of the scripts that the policies to delete use, from Get-HydrationCompliancePolicyScriptId.
        A script the list did not return is read by its id, and deleted under the same name and
        marker rule.
    .PARAMETER CommandRuntime
        The calling cmdlet. Its ShouldProcess decides the delete, so -WhatIf, a declined -Confirm and
        'No to All' given earlier in the same call all leave the scripts in place.
    .PARAMETER WhatIfEnabled
        Reports WouldDelete results when ShouldProcess declines.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to the caller CommandRuntime so -WhatIf, -Confirm, and No-to-All match the invoking cmdlet.')]
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)]
        [System.IO.FileInfo[]]$TemplateFiles,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$LinkedScriptId = @(),

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime,

        [Parameter()]
        [bool]$WhatIfEnabled = $false
    )

    $scriptNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($templateFile in $TemplateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
        } catch {
            Write-Verbose "Skipping compliance script lookup for '$($templateFile.FullName)': $($_.Exception.Message)"
            continue
        }
        if ($template.deviceCompliancePolicyScriptDefinition) {
            [void]$scriptNames.Add((Get-HydrationComplianceScriptName -Template $template))
        }
    }

    if ($scriptNames.Count -eq 0) {
        return @()
    }

    $scriptsToDelete = [System.Collections.Generic.List[object]]::new()
    try {
        Get-GraphPagedResults -Uri "beta/deviceManagement/deviceComplianceScripts?`$select=id,displayName,description" -ProcessItems {
            param($items)

            foreach ($complianceScript in $items) {
                if ($scriptNames.Contains([string]$complianceScript.displayName) -and
                    (Test-HydrationKitObject -Description $complianceScript.description -ObjectName $complianceScript.displayName)) {
                    $scriptsToDelete.Add($complianceScript)
                }
            }
        }
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        Write-HydrationLog -Message "  Failed: compliance scripts - $($errorDetail.Message)" -Level Warning
        return @(New-HydrationResult -Name 'Compliance scripts' -Type 'ComplianceScript' -Action 'Failed' -Status "List failed: $($errorDetail.Message)" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode)
    }

    # The list can lack a script that was created a moment ago. The policy that uses it names it.
    $listedIds = @($scriptsToDelete | ForEach-Object { [string]$_.id })
    foreach ($scriptId in $LinkedScriptId) {
        if ($scriptId -in $listedIds) {
            continue
        }
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $complianceScript = Invoke-MgGraphRequest -Method GET -Uri "beta/deviceManagement/deviceComplianceScripts/$scriptId`?`$select=id,displayName,description" -ErrorAction Stop
        } catch {
            Write-Verbose "Could not read compliance script '$scriptId': $($_.Exception.Message)"
            continue
        }
        if ($scriptNames.Contains([string]$complianceScript.displayName) -and
            (Test-HydrationKitObject -Description $complianceScript.description -ObjectName $complianceScript.displayName)) {
            Write-Verbose "Compliance script '$($complianceScript.displayName)' was not in the list and was found through its policy"
            $scriptsToDelete.Add($complianceScript)
            $listedIds += $scriptId
        }
    }

    Write-Verbose "Compliance scripts to delete: $($scriptsToDelete.Count) of $($scriptNames.Count) template script name(s)"
    if ($scriptsToDelete.Count -eq 0) {
        return @()
    }

    if (-not $CommandRuntime.ShouldProcess("$($scriptsToDelete.Count) compliance script(s)", 'Delete')) {
        if (-not $WhatIfEnabled) {
            return @()
        }
        return @(foreach ($complianceScript in $scriptsToDelete) {
                Write-HydrationLog -Message "  WouldDelete: $($complianceScript.displayName)" -Level Info
                New-HydrationResult -Name ([string]$complianceScript.displayName) -Id $complianceScript.id -Type 'ComplianceScript' -Action 'WouldDelete' -Status 'DryRun'
            })
    }

    $results = foreach ($complianceScript in $scriptsToDelete) {
        $name = [string]$complianceScript.displayName
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $null = Invoke-MgGraphRequest -Method DELETE -Uri "beta/deviceManagement/deviceComplianceScripts/$($complianceScript.id)" -ErrorAction Stop
            Write-HydrationLog -Message "  Deleted: $name" -Level Info
            New-HydrationResult -Name $name -Id $complianceScript.id -Type 'ComplianceScript' -Action 'Deleted' -Status 'Success'
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            if (Test-GraphResourceNotFound -ErrorRecord $_) {
                Write-HydrationLog -Message "  Skipped: $name (already deleted)" -Level Info
                New-HydrationResult -Name $name -Id $complianceScript.id -Type 'ComplianceScript' -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                continue
            }
            if ($errorDetail.HttpStatus -eq 400) {
                Write-HydrationLog -Message "  Skipped: $name - in use by a compliance policy ($($errorDetail.Message))" -Level Warning
                New-HydrationResult -Name $name -Id $complianceScript.id -Type 'ComplianceScript' -Action 'Skipped' -Status 'Not deleted: in use by a compliance policy' -HttpStatus 400 -ErrorCode $errorDetail.ErrorCode
                continue
            }

            Write-HydrationLog -Message "  Failed: $name - $($errorDetail.Message)" -Level Warning
            New-HydrationResult -Name $name -Id $complianceScript.id -Type 'ComplianceScript' -Action 'Failed' -Status $errorDetail.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        }
    }

    return @($results)
}
