function Import-IntuneCompliancePolicy {
    <#
    .SYNOPSIS
        Imports device compliance policies from templates
    .DESCRIPTION
        Reads JSON templates from Templates/Compliance and creates compliance policies via Graph.
        Custom compliance templates (Windows PowerShell and macOS Bash discovery scripts) create or
        reuse their discovery script under beta/deviceManagement/deviceComplianceScripts (forwarding
        platform when defined), resolve deviceComplianceScriptId and Base64 rulesContent, and remove
        custom-prefix scripts during -RemoveExisting cleanup after deleting the policies that
        reference them.
    .PARAMETER TemplatePath
        Path to the compliance template directory (defaults to Templates/Compliance)
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, macOS, iOS, Android, Linux, All.
        Defaults to 'All' which imports all compliance templates regardless of platform.
    .EXAMPLE
        Import-IntuneCompliancePolicy
    .EXAMPLE
        Import-IntuneCompliancePolicy -Platform Windows,macOS
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'Linux', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    function Get-CompliancePrefetchEndpoint {
        param([Parameter()][string[]]$TargetPlatforms)

        $includeAll = -not $TargetPlatforms -or $TargetPlatforms -contains 'All'
        $includeLinux = $includeAll -or $TargetPlatforms -contains 'Linux'
        $includeClassic = $includeAll -or @($TargetPlatforms | Where-Object { $_ -ne 'Linux' }).Count -gt 0
        $endpoints = @()
        if ($includeClassic) {
            $endpoints += @{
                Uri         = 'beta/deviceManagement/deviceCompliancePolicies?$select=id,displayName,description'
                Endpoint    = 'beta/deviceManagement/deviceCompliancePolicies'
                NameField   = 'displayName'
                MarkerField = 'description'
            }
        }
        if ($includeLinux) {
            $endpoints += @{
                Uri         = 'beta/deviceManagement/compliancePolicies?$select=id,name,description'
                Endpoint    = 'beta/deviceManagement/compliancePolicies'
                NameField   = 'name'
                MarkerField = 'description'
            }
        }
        return $endpoints
    }

    function Test-IsLinuxComplianceTemplate {
        param(
            [Parameter(Mandatory)][object]$Template,
            [Parameter(Mandatory)][object]$TemplateFile
        )

        $filenamePlatform = $null
        foreach ($platformName in @('Windows', 'macOS', 'iOS', 'Android', 'Linux')) {
            if ($TemplateFile.Name -like "$platformName-*") { $filenamePlatform = $platformName; break }
        }

        $templatePlatforms = @($Template.platforms | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        $platformLabels = @{ windows = 'Windows'; windows10 = 'Windows'; macos = 'macOS'; ios = 'iOS'; android = 'Android'; linux = 'Linux' }
        $metadataPlatforms = @($templatePlatforms | ForEach-Object { $platformLabels[$_.ToLowerInvariant()] } | Where-Object { $_ } | Select-Object -Unique)
        if ($filenamePlatform -and $metadataPlatforms.Count -gt 0 -and ($metadataPlatforms -notcontains $filenamePlatform -or $metadataPlatforms.Count -gt 1)) {
            Write-Warning "Template platform metadata '$($metadataPlatforms -join ', ')' does not match file platform '$filenamePlatform': $($TemplateFile.FullName)"
        }

        $templateTech = @($Template.technologies | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        return ((-not $filenamePlatform -or $filenamePlatform -eq 'Linux') -and
            $templatePlatforms.Count -eq 1 -and $templatePlatforms[0] -eq 'linux' -and
            $templateTech.Count -eq 1 -and $templateTech[0] -eq 'linuxMdm')
    }

    function Test-VerifiedExistingCompliance {
        param(
            [Parameter(Mandatory)][hashtable]$ExistingLookup,
            [Parameter(Mandatory)][string]$DisplayName,
            [Parameter(Mandatory)][object]$Template,
            [Parameter(Mandatory)][bool]$IsLinuxCompliance
        )

        $legacyNames = @([string]$Template.displayName)
        if ($IsLinuxCompliance -and $Template.name) { $legacyNames += [string]$Template.name }

        $match = Select-HydrationPrefetchedMatch -ExistingMap $ExistingLookup -PrefixedName $DisplayName -LegacyNames $legacyNames -RequireTagged
        if ($match.Kind -ne 'Found') { return $false }

        $matchedEndpoint = [string]$match.Item.Endpoint
        $verifyEndpoint = if ($matchedEndpoint -match '^beta/') { $matchedEndpoint } else { "beta/$matchedEndpoint" }
        if (-not (Test-GraphResourceExists -Uri "$verifyEndpoint/$($match.Id)")) {
            Write-Verbose "Policy '$($match.DisplayName)' returned not found on verify - stale data, will create"
            return $false
        }
        return $true
    }

    function Get-ExistingComplianceScriptMap {
        param([Parameter(Mandatory)][bool]$StrictScriptMatch)

        $scripts = New-HydrationNameTable
        $listFailed = $false
        $select = if ($StrictScriptMatch) { 'id,displayName,description' } else { 'id,displayName' }
        try {
            Get-GraphPagedResults -Uri "beta/deviceManagement/deviceComplianceScripts?`$select=$select" -ProcessItems {
                param($items)
                foreach ($scriptItem in $items) {
                    if ($StrictScriptMatch -and -not (Test-HydrationKitObject -Description $scriptItem.description)) { continue }
                    if ($scriptItem.displayName -and -not $scripts.ContainsKey($scriptItem.displayName)) {
                        $scripts[$scriptItem.displayName] = $scriptItem.id
                    }
                }
            }
        } catch {
            Write-Warning "Failed to prefetch compliance scripts: $_"
            $listFailed = $true
        }
        return [pscustomobject]@{ Scripts = $scripts; Failed = $listFailed }
    }

    function New-PreparedComplianceBody {
        param(
            [Parameter(Mandatory)][object]$Template,
            [Parameter(Mandatory)][string]$DisplayName,
            [Parameter(Mandatory)][bool]$IsLinuxCompliance
        )

        $importBody = ConvertTo-HydrationOrderedHashtable -InputObject (Copy-DeepObject -InputObject $Template)
        Remove-ReadOnlyGraphProperties -InputObject $importBody
        if ($importBody.Contains('displayName') -and $importBody['displayName']) { $importBody['displayName'] = $DisplayName }
        $existingDesc = [string](Get-HydrationPropertyValue -InputObject $importBody -PropertyName 'description' -DefaultValue '')
        $importBody['description'] = New-HydrationDescription -ExistingText $existingDesc
        if ($IsLinuxCompliance) { $importBody['name'] = $DisplayName }
        return $importBody
    }

    function Add-ComplianceTemplateEntry {
        param(
            [Parameter(Mandatory)][object]$TemplateFile,
            [Parameter(Mandatory)][pscustomobject]$ExistingState,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$PlanResults,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[hashtable]]$Standard,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[hashtable]]$Custom
        )

        $template = Get-Content -Path $TemplateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
        if (-not $template.displayName) {
            Write-Warning "Template missing displayName: $($TemplateFile.FullName)"
            $PlanResults.Add((New-HydrationResult -Name $TemplateFile.Name -Path $TemplateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status 'Missing displayName'))
            return
        }

        $displayName = "$($script:ImportPrefix)$($template.displayName)"
        $isLinuxCompliance = Test-IsLinuxComplianceTemplate -Template $template -TemplateFile $TemplateFile
        $endpoint = if ($isLinuxCompliance) { 'deviceManagement/compliancePolicies' } else { 'deviceManagement/deviceCompliancePolicies' }

        if (Test-VerifiedExistingCompliance -ExistingLookup $ExistingState.Lookup -DisplayName $displayName -Template $template -IsLinuxCompliance $isLinuxCompliance) {
            Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
            $PlanResults.Add((New-HydrationResult -Name $displayName -Path $TemplateFile.FullName -Type 'CompliancePolicy' -Action 'Skipped' -Status 'Already exists'))
            return
        }

        if ("beta/$endpoint" -in $ExistingState.FailedEndpoints) {
            $PlanResults.Add((New-HydrationLookupFailedResult -Name $displayName -Path $TemplateFile.FullName -Type 'CompliancePolicy'))
            return
        }

        $importBody = New-PreparedComplianceBody -Template $template -DisplayName $displayName -IsLinuxCompliance $isLinuxCompliance
        if ($importBody.Contains('deviceCompliancePolicyScript') -and $null -ne $importBody['deviceCompliancePolicyScript']) {
            $Custom.Add(@{ Name = $displayName; Path = $TemplateFile.FullName; Endpoint = $endpoint; ImportBody = $importBody; Template = $template })
            return
        }

        if ($importBody.Contains('deviceCompliancePolicyScriptDefinition')) { $importBody.Remove('deviceCompliancePolicyScriptDefinition') }
        $Standard.Add(@{ Name = $displayName; Path = $TemplateFile.FullName; Url = "/$endpoint"; BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress) })
    }

    function Resolve-ComplianceCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][pscustomobject]$ExistingState
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $standard = [System.Collections.Generic.List[hashtable]]::new()
        $custom = [System.Collections.Generic.List[hashtable]]::new()

        foreach ($templateFile in $TemplateFiles) {
            try {
                Add-ComplianceTemplateEntry -TemplateFile $templateFile -ExistingState $ExistingState -PlanResults $planResults -Standard $standard -Custom $custom
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed to prepare: $($templateFile.Name) - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status "Prepare error: $errMessage"))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); Standard = @($standard); Custom = @($custom) }
    }

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'Compliance'
    }
    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Compliance template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -Recurse -ResourceType 'compliance template'
    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No compliance templates found in: $TemplatePath"
        return @()
    }

    $existing = Get-HydrationExistingResourceMap -Endpoints (Get-CompliancePrefetchEndpoint -TargetPlatforms $Platform) -ResourceLabel 'compliance policies'
    $results = @()

    if ($RemoveExisting) {
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles
        foreach ($failedEndpoint in $existing.FailedEndpoints) {
            $results += New-HydrationLookupFailedResult -Name $failedEndpoint -Type 'CompliancePolicy' -Delete -ErrorRecord $existing.FailedErrors[$failedEndpoint]
        }

        $deletePlan = Resolve-HydrationDeleteList -Items $existing.Items -KnownTemplateNames $knownTemplateNames -ResultType 'CompliancePolicy'
        $results += $deletePlan.FailedResults
        $policiesToDelete = $deletePlan.Candidates

        $linkedScriptIds = @()
        if ($script:StrictImportPrefix -eq $true) {
            $linkedScriptIds = @(Get-HydrationCompliancePolicyScriptId -TemplateFiles $templateFiles -Policies $policiesToDelete)
        }

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose 'No compliance policies found to delete'
        } elseif (-not $PSCmdlet.ShouldProcess("$($policiesToDelete.Count) compliance policies", 'Delete')) {
            foreach ($policy in $policiesToDelete) {
                $results += Add-HydrationDryRunResult -Action WouldDelete -Name $policy.Name -Type 'CompliancePolicy'
            }
        } else {
            $results += Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -ResultType 'CompliancePolicy'
        }

        if ($script:StrictImportPrefix -eq $true) {
            $results += Remove-HydrationComplianceScript -TemplateFiles $templateFiles -LinkedScriptId $linkedScriptIds -CommandRuntime $PSCmdlet -WhatIfEnabled $WhatIfPreference
        }
        return $results
    }

    $plan = Resolve-ComplianceCreatePlan -TemplateFiles $templateFiles -ExistingState $existing
    $results += $plan.Results
    $totalToCreate = $plan.Standard.Count + $plan.Custom.Count

    if (-not $PSCmdlet.ShouldProcess("$totalToCreate compliance policies", 'Create')) {
        foreach ($policy in @($plan.Standard) + @($plan.Custom)) {
            $results += Add-HydrationDryRunResult -Action WouldCreate -Name $policy.Name -Path $policy.Path -Type 'CompliancePolicy'
        }
        return $results
    }

    if ($plan.Standard.Count -gt 0) {
        $results += Invoke-GraphBatchOperation -Items $plan.Standard -Operation 'POST' -ResultType 'CompliancePolicy'
    }

    if ($plan.Custom.Count -gt 0) {
        $strictScriptMatch = $script:StrictImportPrefix -eq $true
        $scriptState = Get-ExistingComplianceScriptMap -StrictScriptMatch $strictScriptMatch
        foreach ($policyInfo in $plan.Custom) {
            $results += Invoke-HydrationCustomComplianceCreate `
                -DisplayName $policyInfo.Name `
                -TemplatePath $policyInfo.Path `
                -Endpoint $policyInfo.Endpoint `
                -ImportBody $policyInfo.ImportBody `
                -Template $policyInfo.Template `
                -ExistingScripts $scriptState.Scripts `
                -ScriptListFailed $scriptState.Failed `
                -StrictScriptMatch $strictScriptMatch
        }
    }

    return $results
}
