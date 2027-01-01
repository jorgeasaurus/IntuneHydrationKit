function Import-IntuneConditionalAccessPolicy {
    <#
    .SYNOPSIS
        Imports Conditional Access starter pack
    .DESCRIPTION
        Imports CA policies from templates with state forced to disabled.
        All policies are created in disabled state for safety.
    .PARAMETER TemplatePath
        Path to the CA template directory
    .PARAMETER Prefix
        Optional prefix to add to policy names
    .EXAMPLE
        Import-IntuneConditionalAccessPolicy -TemplatePath ./Templates/ConditionalAccess
    .EXAMPLE
        Import-IntuneConditionalAccessPolicy -TemplatePath ./Templates/ConditionalAccess -Prefix "Hydration - "
    .NOTES
        All policies are imported in disabled state. Before enabling policies, exclude your tenant's
        emergency access (break-glass) accounts under Users > Exclude (all-user templates exclude only
        the built-in Directory Synchronization Accounts role by default). Before enabling
        'Require compliant device', deploy Intune compliance policies. Before enabling
        'Require app protection policy', assign iOS and Android Intune App Protection Policies (such as
        those in Templates/AppProtection/) and ensure devices have the required broker app (Microsoft
        Authenticator on iOS, Intune Company Portal on Android).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [string]$Prefix = $script:ImportPrefix,

        [Parameter()]
        [switch]$RemoveExisting
    )

    function Test-TenantHasPremiumP2 {
        $premiumP2Plans = Get-PremiumP2ServicePlans
        try {
            $enabledPlans = Get-HydrationEnabledServicePlan
            foreach ($plan in $enabledPlans) {
                if ($plan.ServicePlanName -in $premiumP2Plans) { return $true }
            }
            return $false
        } catch {
            Write-Verbose "Failed to check Premium P2 license: $_"
            return $true
        }
    }

    function Get-CurrentConditionalAccessMap {
        return Get-HydrationExistingResourceMap -ResourceLabel 'CA policies' -Endpoints @(
            @{
                Uri          = 'beta/identity/conditionalAccess/policies?$select=id,displayName,state'
                Endpoint     = 'beta/identity/conditionalAccess/policies'
                MarkerField  = 'none'
                IncludeState = $true
            }
        )
    }

    function Get-ConditionalAccessDeletePass {
        param(
            [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$CurrentItems,
            [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][System.Collections.Generic.HashSet[string]]$TemplateNameSet,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$LoggedSkipKeys,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$CompletedDeleteKeys
        )

        return Resolve-HydrationDeleteList `
            -Items $CurrentItems `
            -KnownTemplateNames $TemplateNameSet `
            -ResultType 'ConditionalAccessPolicy' `
            -Strategy 'namePrefixAndTemplate' `
            -DefaultEndpoint 'beta/identity/conditionalAccess/policies' `
            -NamePrefix $Prefix `
            -RequiredState 'disabled' `
            -LoggedSkipKeys $LoggedSkipKeys `
            -CompletedDeleteKeys $CompletedDeleteKeys
    }

    function Add-CompletedDeleteKey {
        param(
            [Parameter(Mandatory)][object[]]$DeletedPolicies,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.HashSet[string]]$CompletedKeys
        )

        foreach ($policy in $DeletedPolicies) {
            $policyKey = if (-not [string]::IsNullOrWhiteSpace([string]$policy.Id)) { [string]$policy.Id } else { [string]$policy.Name }
            [void]$CompletedKeys.Add($policyKey)
        }
    }

    function Invoke-ConditionalAccessDelete {
        param(
            [Parameter(Mandatory)][pscustomobject]$InitialExisting,
            [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][System.Collections.Generic.HashSet[string]]$TemplateNameSet
        )

        $endpoint = 'beta/identity/conditionalAccess/policies'
        $deleteResults = @()
        if ($InitialExisting.FailedEndpoints.Count -gt 0) {
            $deleteResults += New-HydrationLookupFailedResult -Name 'Conditional Access policies' -Type 'ConditionalAccessPolicy' -Delete -ErrorRecord $InitialExisting.FailedErrors[$endpoint]
        }

        $loggedSkipKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $completedDeleteKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $maxDeletePasses = 5

        $deletePlan = Get-ConditionalAccessDeletePass -CurrentItems $InitialExisting.Items -TemplateNameSet $TemplateNameSet -LoggedSkipKeys $loggedSkipKeys -CompletedDeleteKeys $completedDeleteKeys
        $deleteResults += $deletePlan.SkipResults
        $policiesToDelete = $deletePlan.Candidates

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose 'No Conditional Access policies found to delete'
            return $deleteResults
        }

        if (-not $PSCmdlet.ShouldProcess('Conditional Access policies matching hydration templates', 'Delete')) {
            if ($WhatIfPreference) {
                $deleteResults += @($policiesToDelete | ForEach-Object { Add-HydrationDryRunResult -Action WouldDelete -Name $_.Name -Type 'ConditionalAccessPolicy' })
            }
            return $deleteResults
        }

        for ($pass = 0; $pass -lt $maxDeletePasses -and $policiesToDelete.Count -gt 0; $pass++) {
            $deleteResults += @(Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy')
            Add-CompletedDeleteKey -DeletedPolicies $policiesToDelete -CompletedKeys $completedDeleteKeys
            if ($pass -eq ($maxDeletePasses - 1)) { break }

            $refreshed = Get-CurrentConditionalAccessMap
            if ($refreshed.FailedEndpoints.Count -gt 0) {
                $deleteResults += New-HydrationLookupFailedResult -Name 'Conditional Access policies' -Type 'ConditionalAccessPolicy' -Delete -ErrorRecord $refreshed.FailedErrors[$endpoint]
                break
            }
            $deletePlan = Get-ConditionalAccessDeletePass -CurrentItems $refreshed.Items -TemplateNameSet $TemplateNameSet -LoggedSkipKeys $loggedSkipKeys -CompletedDeleteKeys $completedDeleteKeys
            $deleteResults += $deletePlan.SkipResults
            $policiesToDelete = $deletePlan.Candidates
        }
        return $deleteResults
    }

    function ConvertTo-ConditionalAccessBodyJson {
        param(
            [Parameter(Mandatory)][object]$Policy,
            [Parameter(Mandatory)][string]$DisplayName
        )

        $policyBody = @{
            displayName   = $DisplayName
            state         = 'disabled'
            conditions    = $Policy.conditions
            grantControls = $Policy.grantControls
        }
        if ($Policy.sessionControls) { $policyBody.sessionControls = $Policy.sessionControls }

        Remove-ReadOnlyGraphProperties -InputObject $policyBody.conditions -ODataAnnotationsOnly
        Remove-ReadOnlyGraphProperties -InputObject $policyBody.grantControls -ODataAnnotationsOnly
        if ($policyBody.ContainsKey('sessionControls')) {
            Remove-ReadOnlyGraphProperties -InputObject $policyBody.sessionControls -ODataAnnotationsOnly
        }
        return ($policyBody | ConvertTo-Json -Depth 20 -Compress)
    }

    function Resolve-ConditionalAccessCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][pscustomobject]$ExistingState,
            [Parameter(Mandatory)][bool]$HasPremiumP2
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $toCreate = [System.Collections.Generic.List[hashtable]]::new()
        $listFailed = $ExistingState.FailedEndpoints.Count -gt 0

        foreach ($templateFile in $TemplateFiles) {
            $policyName = [System.IO.Path]::GetFileNameWithoutExtension($templateFile.Name)
            $displayName = "$Prefix$policyName"

            try {
                $policy = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json

                if (-not $HasPremiumP2 -and (Test-ConditionalAccessPolicyRequiresP2 -Policy $policy)) {
                    Write-HydrationLog -Message "  Skipped: $displayName - requires Azure AD Premium P2 license (uses risk-based conditions)" -Level Warning
                    $planResults.Add((New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status 'Requires Premium P2 license'))
                    continue
                }

                $previewFeature = Test-ConditionalAccessPolicyRequiresPreview -Policy $policy
                if ($previewFeature) {
                    Write-HydrationLog -Message "  Skipped: $displayName - requires private preview feature: $previewFeature (tenant must be explicitly authorized)" -Level Warning
                    $planResults.Add((New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status "Requires private preview: $previewFeature"))
                    continue
                }

                $match = Select-HydrationPrefetchedMatch -ExistingMap $ExistingState.Lookup -PrefixedName $displayName -LegacyNames @($policyName)
                if ($match.Kind -eq 'Found') {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $planResults.Add((New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Id $match.Id -Action 'Skipped' -Status 'Already exists' -State $match.Item.State))
                    continue
                }

                if ($listFailed) {
                    $planResults.Add((New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'ConditionalAccessPolicy'))
                    continue
                }

                $toCreate.Add(@{
                        Name     = $displayName
                        Path     = $templateFile.FullName
                        BodyJson = (ConvertTo-ConditionalAccessBodyJson -Policy $policy -DisplayName $displayName)
                        State    = 'disabled'
                    })
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed: $displayName - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Failed' -Status $errMessage))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); ItemsToCreate = @($toCreate) }
    }

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'ConditionalAccess'
    }
    if (-not (Test-Path -Path $TemplatePath)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Conditional Access template directory not found: $TemplatePath"),
            'CATemplateNotFound',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound,
            $TemplatePath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $templateFiles = Get-HydrationTemplates -Path $TemplatePath -ResourceType 'Conditional Access template'
    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No Conditional Access templates found in: $TemplatePath"
        return @()
    }

    $hasPremiumP2 = $true
    if (-not $RemoveExisting) {
        $hasPremiumP2 = Test-TenantHasPremiumP2
        if (-not $hasPremiumP2) {
            Write-Warning 'No Azure AD Premium P2 license detected. Risk-based Conditional Access policies will be skipped.'
        }
    }

    $templateNameSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($templateFile in $templateFiles) {
        $policyName = [System.IO.Path]::GetFileNameWithoutExtension($templateFile.Name)
        [void]$templateNameSet.Add($policyName)
        [void]$templateNameSet.Add("$Prefix$policyName")
    }

    $existing = Get-CurrentConditionalAccessMap

    if ($RemoveExisting) {
        return Invoke-ConditionalAccessDelete -InitialExisting $existing -TemplateNameSet $templateNameSet
    }

    $plan = Resolve-ConditionalAccessCreatePlan -TemplateFiles $templateFiles -ExistingState $existing -HasPremiumP2 $hasPremiumP2
    $results = @($plan.Results)
    $policiesToCreate = $plan.ItemsToCreate

    if (-not $PSCmdlet.ShouldProcess("$($policiesToCreate.Count) Conditional Access policies", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($policy in $policiesToCreate) {
                Write-HydrationLog -Message "  WouldCreate: $($policy.Name)" -Level Info
                $results += New-HydrationResult -Name $policy.Name -TemplatePath $policy.Path -Type 'ConditionalAccessPolicy' -Action 'WouldCreate' -Status 'DryRun' -State 'disabled'
            }
        }
        return $results
    }

    if ($policiesToCreate.Count -gt 0) {
        $results += Invoke-GraphBatchOperation -Items $policiesToCreate -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy'
    }

    return $results
}
