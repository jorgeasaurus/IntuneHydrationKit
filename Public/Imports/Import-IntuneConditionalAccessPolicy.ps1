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

    # Use default template path if not specified
    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath "ConditionalAccess"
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

    # Get all CA policy templates (non-recursive for CA policies)
    $templateFiles = Get-HydrationTemplates -Path $TemplatePath -ResourceType "Conditional Access template"

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No Conditional Access templates found in: $TemplatePath"
        return @()
    }

    # Check for Premium P2 license only when creating policies (not needed for delete)
    $hasPremiumP2 = $true
    if (-not $RemoveExisting) {
        $premiumP2ServicePlans = Get-PremiumP2ServicePlans
        $hasPremiumP2 = $false
        try {
            $enabledPlans = Get-HydrationEnabledServicePlan
            foreach ($plan in $enabledPlans) {
                if ($plan.ServicePlanName -in $premiumP2ServicePlans) {
                    $hasPremiumP2 = $true
                    break
                }
            }
        } catch {
            Write-Verbose "Failed to check Premium P2 license: $_"
            $hasPremiumP2 = $true  # Allow attempt if check fails
        }

        if (-not $hasPremiumP2) {
            Write-Warning "No Azure AD Premium P2 license detected. Risk-based Conditional Access policies will be skipped."
        }
    }

    $results = @()

    $listState = @{ Failed = $false; ErrorRecord = $null }

    function Get-ExistingConditionalAccessPolicies {
        $policies = New-HydrationNameTable
        $policyList = [System.Collections.Generic.List[object]]::new()
        $seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $listState.Failed = $false
        $listState.ErrorRecord = $null

        try {
            Get-GraphPagedResults -Uri "beta/identity/conditionalAccess/policies?`$select=id,displayName,state" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    if (-not $policy.displayName) {
                        continue
                    }

                    $policyId = [string]$policy.id
                    if ([string]::IsNullOrWhiteSpace($policyId) -or $seenIds.Add($policyId)) {
                        $policyList.Add(@{
                                Name  = $policy.displayName
                                Id    = $policy.id
                                State = $policy.state
                            })
                    }

                    if (-not $policies.ContainsKey($policy.displayName)) {
                        $policies[$policy.displayName] = @{
                            Id    = $policy.id
                            State = $policy.state
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Could not retrieve existing CA policies: $_"
            $listState.Failed = $true
            $listState.ErrorRecord = $_
        }

        return @{
            Lookup = $policies
            Items  = @($policyList)
        }
    }

    $templateNameSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($templateFile in $templateFiles) {
        $policyName = [System.IO.Path]::GetFileNameWithoutExtension($templateFile.Name)
        $null = $templateNameSet.Add($policyName)
        $null = $templateNameSet.Add("$Prefix$policyName")
    }

    # Prefetch existing CA policies
    $existingPolicyData = Get-ExistingConditionalAccessPolicies
    $existingPolicies = $existingPolicyData.Lookup

    # Remove existing CA policies if requested
    # SAFETY: Conditional Access policies do not have a description field, so we identify
    # policies by the import prefix plus a template name. A policy with a bare template name may be
    # an admin's own, so it is never deleted. Additionally, we ONLY delete policies that are
    # in disabled state to prevent accidental deletion of enabled policies.
    if ($RemoveExisting) {
        if ($listState.Failed) {
            $results += New-HydrationLookupFailedResult -Name 'Conditional Access policies' -Type 'ConditionalAccessPolicy' -Delete -ErrorRecord $listState.ErrorRecord
        }

        $loggedSkipKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $completedDeleteKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $maxDeletePasses = 5

        function Get-ConditionalAccessPoliciesToDelete {
            param(
                [Parameter(Mandatory)]
                [AllowEmptyCollection()]
                [object[]]$CurrentPolicies
            )

            $policiesToDelete = @()
            $skipResults = @()

            foreach ($policyInfo in $CurrentPolicies) {
                $policyName = $policyInfo.Name
                $policyKey = if (-not [string]::IsNullOrWhiteSpace([string]$policyInfo.Id)) { [string]$policyInfo.Id } else { [string]$policyName }

                $deleteDecision = Resolve-HydrationDeleteDecision -Name $policyName -KnownTemplateNames $templateNameSet -NameOnly -NamePrefix $Prefix
                if (-not $deleteDecision.IsMatch) {
                    if ($deleteDecision.Reason -eq 'ImportPrefixMissing' -and $loggedSkipKeys.Add($policyKey)) {
                        Write-HydrationLog -Message "  Skipped: $policyName - not deleted because the $($deleteDecision.Message)" -Level Warning
                        $skipResults += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status "Not deleted: $($deleteDecision.Message). Delete it by hand if the kit created it"
                    }
                    Write-Verbose "Skipping '$policyName' - $($deleteDecision.Message)"
                    continue
                }

                if ($completedDeleteKeys.Contains($policyKey)) {
                    continue
                }

                if ($policyInfo.State -ne 'disabled') {
                    if ($loggedSkipKeys.Add($policyKey)) {
                        Write-HydrationLog -Message "  Skipped: $policyName - policy is not disabled (state: $($policyInfo.State))" -Level Warning
                        $skipResults += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status "Not deleted: policy is $($policyInfo.State) (must be disabled)"
                    }
                    continue
                }

                $policiesToDelete += @{
                    Name = $policyName
                    Id   = $policyInfo.Id
                }
            }

            return @{
                PoliciesToDelete = @($policiesToDelete)
                SkipResults      = @($skipResults)
            }
        }

        $deleteCandidateState = Get-ConditionalAccessPoliciesToDelete -CurrentPolicies $existingPolicyData.Items
        $results += $deleteCandidateState.SkipResults
        $policiesToDelete = $deleteCandidateState.PoliciesToDelete

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose "No Conditional Access policies found to delete"
            return $results
        }

        if (-not $PSCmdlet.ShouldProcess('Conditional Access policies matching hydration templates', 'Delete')) {
            if ($WhatIfPreference) {
                foreach ($policy in $policiesToDelete) {
                    Write-HydrationLog -Message "  WouldDelete: $($policy.Name)" -Level Info
                    $results += New-HydrationResult -Name $policy.Name -Type 'ConditionalAccessPolicy' -Action 'WouldDelete' -Status 'DryRun'
                }
            }
            return $results
        }

        for ($deletePass = 0; $deletePass -lt $maxDeletePasses -and $policiesToDelete.Count -gt 0; $deletePass++) {
            $deleteResults = @(Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy')
            $results += $deleteResults

            foreach ($policy in $policiesToDelete) {
                $policyKey = if (-not [string]::IsNullOrWhiteSpace([string]$policy.Id)) { [string]$policy.Id } else { [string]$policy.Name }
                $null = $completedDeleteKeys.Add($policyKey)
            }

            if ($deletePass -eq ($maxDeletePasses - 1)) {
                break
            }

            $currentPolicyData = Get-ExistingConditionalAccessPolicies
            if ($listState.Failed) {
                $results += New-HydrationLookupFailedResult -Name 'Conditional Access policies' -Type 'ConditionalAccessPolicy' -Delete -ErrorRecord $listState.ErrorRecord
                break
            }
            $deleteCandidateState = Get-ConditionalAccessPoliciesToDelete -CurrentPolicies $currentPolicyData.Items
            $results += $deleteCandidateState.SkipResults
            $policiesToDelete = $deleteCandidateState.PoliciesToDelete
        }

        return $results
    }

    # Collect policies to create
    $policiesToCreate = @()
    foreach ($templateFile in $templateFiles) {
        $policyName = [System.IO.Path]::GetFileNameWithoutExtension($templateFile.Name)
        $displayName = "$Prefix$policyName"

        try {
            # Load template
            $templateContent = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8
            $policy = $templateContent | ConvertFrom-Json

            # Check if policy requires P2 and tenant doesn't have it
            if (-not $hasPremiumP2 -and (Test-ConditionalAccessPolicyRequiresP2 -Policy $policy)) {
                Write-HydrationLog -Message "  Skipped: $displayName - requires Azure AD Premium P2 license (uses risk-based conditions)" -Level Warning
                $results += New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status 'Requires Premium P2 license'
                continue
            }

            # Check if policy requires private preview features
            $previewFeature = Test-ConditionalAccessPolicyRequiresPreview -Policy $policy
            if ($previewFeature) {
                Write-HydrationLog -Message "  Skipped: $displayName - requires private preview feature: $previewFeature (tenant must be explicitly authorized)" -Level Warning
                $results += New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status "Requires private preview: $previewFeature"
                continue
            }

            # Check if policy already exists using prefetched list.
            # Check both current prefixed and legacy unprefixed names to avoid duplicates
            # (prefixed name only in strict prefix mode).
            $existingPolicyName = if ($existingPolicies.ContainsKey($displayName)) {
                $displayName
            } elseif ($script:StrictImportPrefix -ne $true -and $policyName -and $existingPolicies.ContainsKey($policyName)) {
                $policyName
            } else {
                $null
            }
            if ($existingPolicyName) {
                $existingPolicy = $existingPolicies[$existingPolicyName]
                Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Id $existingPolicy.Id -Action 'Skipped' -Status 'Already exists' -State $existingPolicy.State
                continue
            }

            if ($listState.Failed) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'ConditionalAccessPolicy'
                continue
            }

            # Build the policy body - force state to disabled
            $policyBody = @{
                displayName   = $displayName
                state         = "disabled"  # Always disabled for safety
                conditions    = $policy.conditions
                grantControls = $policy.grantControls
            }

            # Add session controls if present
            if ($policy.sessionControls) {
                $policyBody.sessionControls = $policy.sessionControls
            }

            # Remove OData annotation properties (including prefixed ones like
            # 'authenticationStrength@odata.context') that Graph rejects on create.
            # Keeps '@odata.type' which is required for polymorphic types.
            Remove-ReadOnlyGraphProperties -InputObject $policyBody.conditions -ODataAnnotationsOnly
            Remove-ReadOnlyGraphProperties -InputObject $policyBody.grantControls -ODataAnnotationsOnly
            if ($policyBody.ContainsKey('sessionControls')) {
                Remove-ReadOnlyGraphProperties -InputObject $policyBody.sessionControls -ODataAnnotationsOnly
            }
            $jsonBody = $policyBody | ConvertTo-Json -Depth 20 -Compress

            $policiesToCreate += @{
                Name     = $displayName
                Path     = $templateFile.FullName
                BodyJson = $jsonBody
                State    = 'disabled'
            }
        } catch {
            $errMessage = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed: $displayName - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $displayName -TemplatePath $templateFile.FullName -Type 'ConditionalAccessPolicy' -Action 'Failed' -Status $errMessage
        }
    }

    if (-not $PSCmdlet.ShouldProcess("$($policiesToCreate.Count) Conditional Access policies", "Create")) {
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
