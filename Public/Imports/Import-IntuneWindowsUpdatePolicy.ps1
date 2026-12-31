function Import-IntuneWindowsUpdatePolicy {
    <#
    .SYNOPSIS
        Imports Windows update policies from templates
    .DESCRIPTION
        Reads JSON templates from Templates/WindowsUpdates and creates unassigned Windows update
        policies via Microsoft Graph API. Each template is routed by @odata.type: Windows feature update
        profiles go to windowsFeatureUpdateProfiles, and Windows quality update policies (standard and
        hotpatch) go to windowsQualityUpdatePolicies.
        Skips policies with a clear message when the required Windows Autopatch entitlement is missing.
    .PARAMETER TemplatePath
        Path to the Windows updates template directory (defaults to Templates/WindowsUpdates)
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, All.
        Defaults to 'All' which imports all Windows update templates.
    .PARAMETER RemoveExisting
        If specified, removes existing Windows update policies created by this kit instead of creating new ones
    .EXAMPLE
        Import-IntuneWindowsUpdatePolicy
    .EXAMPLE
        Import-IntuneWindowsUpdatePolicy -WhatIf
    .EXAMPLE
        Import-IntuneWindowsUpdatePolicy -RemoveExisting -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'WindowsUpdates'
    }

    if (-not (Test-Path -LiteralPath $TemplatePath)) {
        Write-Warning "Windows updates template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -Recurse -ResourceType 'Windows update template'

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No Windows update templates found in: $TemplatePath"
        return @()
    }

    $typeRouting = @{
        '#microsoft.graph.windowsFeatureUpdateProfile' = @{
            Endpoint           = 'beta/deviceManagement/windowsFeatureUpdateProfiles'
            ResultType         = 'WindowsFeatureUpdateProfile'
            RequiresAutopatch  = $true
            ReadOnlyProperties = @(
                'assignments'
                'deployableContentDisplayName'
                'endOfSupportDate'
            )
        }
        '#microsoft.graph.windowsQualityUpdatePolicy'  = @{
            Endpoint           = 'beta/deviceManagement/windowsQualityUpdatePolicies'
            ResultType         = 'WindowsQualityUpdatePolicy'
            RequiresAutopatch  = $true
            ReadOnlyProperties = @(
                'assignments'
            )
        }
    }

    $results = @()

    # Remove existing Windows update policies if requested
    # SAFETY: Only delete policies that have the hydration kit marker in description AND match a template name
    if ($RemoveExisting) {
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles

        $deleteEndpointMap = [ordered]@{}
        foreach ($templateFile in $templateFiles) {
            try {
                $template = Get-Content -LiteralPath $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                $odataType = [string]$template.'@odata.type'
                if ($odataType -and $typeRouting.ContainsKey($odataType)) {
                    $route = $typeRouting[$odataType]
                    if (-not $deleteEndpointMap.Contains($route.Endpoint)) {
                        $deleteEndpointMap[$route.Endpoint] = $route
                    }
                }
            } catch {
                Write-Verbose "Could not inspect Windows update template '$($templateFile.Name)' during delete planning: $_"
            }
        }

        if ($deleteEndpointMap.Count -eq 0) {
            foreach ($route in $typeRouting.Values) {
                if (-not $deleteEndpointMap.Contains($route.Endpoint)) {
                    $deleteEndpointMap[$route.Endpoint] = $route
                }
            }
        }

        # Graph rejects listing Autopatch-gated collections (400/403/404) on unlicensed tenants, and such a tenant
        # cannot hold kit policies there, so skip the lookup instead of reporting a lookup failure.
        $hasAutopatchLicense = $null

        $policiesByEndpoint = [ordered]@{}
        foreach ($endpoint in $deleteEndpointMap.Keys) {
            $route = $deleteEndpointMap[$endpoint]
            $resultType = $route.ResultType

            if ($route.RequiresAutopatch) {
                if ($null -eq $hasAutopatchLicense) {
                    Write-Verbose 'Checking Windows Autopatch license...'
                    $hasAutopatchLicense = Test-WindowsAutopatchLicense
                }

                if (-not $hasAutopatchLicense) {
                    Write-HydrationLog -Message "  Skipped delete lookup: $endpoint - Missing Windows Autopatch license" -Level Info
                    continue
                }
            }

            $existingPolicyList = [System.Collections.Generic.List[object]]::new()
            $seenPolicyIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

            try {
                Get-GraphPagedResults -Uri $endpoint -ProcessItems {
                    param($items)
                    foreach ($policy in $items) {
                        $policyName = if ($policy.displayName) { [string]$policy.displayName } elseif ($policy.name) { [string]$policy.name } else { $null }
                        if (-not $policyName) {
                            continue
                        }

                        $policyId = [string]$policy.id
                        if ([string]::IsNullOrWhiteSpace($policyId) -or $seenPolicyIds.Add($policyId)) {
                            $existingPolicyList.Add(@{
                                    Name        = $policyName
                                    Id          = $policy.id
                                    Description = $policy.description
                                    Endpoint    = $endpoint
                                })
                        }
                    }
                }
            } catch {
                Write-Warning "Could not retrieve existing Windows update policies from $endpoint`: $_"
                $results += New-HydrationLookupFailedResult -Name $endpoint -Type $resultType -Delete -ErrorRecord $_
            }

            foreach ($policyInfo in $existingPolicyList) {
                $policyName = $policyInfo.Name
                $deleteDecision = Resolve-HydrationMarkedDeleteCandidate `
                    -Name $policyName `
                    -Description $policyInfo.Description `
                    -KnownTemplateNames $knownTemplateNames `
                    -FullObjectUri "$($policyInfo.Endpoint)/$($policyInfo.Id)"

                if (-not $deleteDecision.IsMatch) {
                    if ($deleteDecision.PSObject.Properties['VerificationFailed'] -and $deleteDecision.VerificationFailed) {
                        Write-HydrationLog -Message "  Failed: $policyName - $($deleteDecision.Message)" -Level Warning
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $deleteDecision.ErrorRecord
                        $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'Failed' -Status $deleteDecision.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    } else {
                        Write-Verbose "Skipping '$policyName' - $($deleteDecision.Message)"
                    }
                    continue
                }

                $relativePath = $endpoint -replace '^beta/', ''
                if (-not $policiesByEndpoint.Contains($relativePath)) {
                    $policiesByEndpoint[$relativePath] = @{
                        ResultType = $resultType
                        Items      = @()
                    }
                }
                $policiesByEndpoint[$relativePath].Items += @{
                    Name = $policyName
                    Id   = $policyInfo.Id
                }
            }
        }

        $totalPolicies = 0
        foreach ($entry in $policiesByEndpoint.Values) {
            $totalPolicies += $entry.Items.Count
        }

        if ($totalPolicies -eq 0) {
            Write-Verbose 'No Windows update policies found to delete'
            return $results
        }

        if (-not $PSCmdlet.ShouldProcess("$totalPolicies Windows update policy/policies", 'Delete')) {
            if ($WhatIfPreference) {
                foreach ($entry in $policiesByEndpoint.Values) {
                    foreach ($policy in $entry.Items) {
                        Write-HydrationLog -Message "  WouldDelete: $($policy.Name)" -Level Info
                        $results += New-HydrationResult -Name $policy.Name -Type $entry.ResultType -Action 'WouldDelete' -Status 'DryRun'
                    }
                }
            }
            return $results
        }

        foreach ($relativePath in $policiesByEndpoint.Keys) {
            $entry = $policiesByEndpoint[$relativePath]
            $results += Invoke-GraphBatchOperation -Items $entry.Items -Operation 'DELETE' -BaseUrl "/$relativePath" -ResultType $entry.ResultType
        }

        return $results
    }

    # Parse and validate templates before querying Graph endpoints
    $parsedTemplates = [System.Collections.Generic.List[object]]::new()
    foreach ($templateFile in $templateFiles) {
        try {
            $template = Get-Content -LiteralPath $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
            $odataType = [string]$template.'@odata.type'

            if (-not $template.displayName -or -not $odataType) {
                Write-Warning "Template missing displayName or @odata.type: $($templateFile.FullName)"
                $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Failed' -Status 'Missing displayName or @odata.type'
                continue
            }

            $displayName = "$($script:ImportPrefix)$($template.displayName)"

            if (-not $typeRouting.ContainsKey($odataType)) {
                Write-Warning "Unsupported @odata.type '$odataType' in $($templateFile.FullName) - skipping"
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Skipped' -Status "Unsupported @odata.type: $odataType"
                continue
            }

            $parsedTemplates.Add(@{
                    File        = $templateFile
                    Template    = $template
                    DisplayName = $displayName
                    Route       = $typeRouting[$odataType]
                })
        } catch {
            $errMessage = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed to parse: $($templateFile.Name) - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Failed' -Status "Parse error: $errMessage"
        }
    }

    # Check Windows Autopatch license lazily before listing endpoints that require it
    $hasAutopatchLicense = $null
    $eligibleTemplates = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $parsedTemplates) {
        $route = $entry.Route
        if ($route.RequiresAutopatch) {
            if ($null -eq $hasAutopatchLicense) {
                Write-Verbose 'Checking Windows Autopatch license...'
                $hasAutopatchLicense = Test-WindowsAutopatchLicense
                if (-not $hasAutopatchLicense) {
                    Write-HydrationLog -Message 'Windows feature and quality update policies require a Windows Autopatch entitlement (Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 Business Premium, or Microsoft 365 F3)' -Level Warning
                }
            }

            if (-not $hasAutopatchLicense) {
                Write-HydrationLog -Message "  Skipped: $($entry.DisplayName) - Missing Windows Autopatch license" -Level Warning
                $results += New-HydrationResult `
                    -Name $entry.DisplayName `
                    -Path $entry.File.FullName `
                    -Platform 'Windows' `
                    -Type $route.ResultType `
                    -Action 'Skipped' `
                    -Status 'Missing Windows Autopatch license (requires Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 Business Premium, or Microsoft 365 F3)'
                continue
            }
        }

        $eligibleTemplates.Add($entry)
    }

    if ($eligibleTemplates.Count -eq 0) {
        return $results
    }

    # Prefetch existing policies only for endpoints that have eligible templates
    $existingByEndpoint = @{}
    $failedListEndpoints = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $endpointsToList = @($eligibleTemplates | ForEach-Object { $_.Route.Endpoint } | Select-Object -Unique)

    foreach ($endpoint in $endpointsToList) {
        $existingByEndpoint[$endpoint] = New-HydrationNameTable
        try {
            Get-GraphPagedResults -Uri $endpoint -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    $policyName = if ($policy.displayName) { [string]$policy.displayName } elseif ($policy.name) { [string]$policy.name } else { $null }
                    if (-not $policyName) {
                        continue
                    }

                    $isTagged = Test-HydrationKitObject -Description $policy.description
                    if (-not $existingByEndpoint[$endpoint].ContainsKey($policyName)) {
                        $existingByEndpoint[$endpoint][$policyName] = @{
                            Id          = $policy.id
                            Description = $policy.description
                            IsTagged    = $isTagged
                        }
                    } elseif ($isTagged -and -not $existingByEndpoint[$endpoint][$policyName].IsTagged) {
                        $existingByEndpoint[$endpoint][$policyName] = @{
                            Id          = $policy.id
                            Description = $policy.description
                            IsTagged    = $true
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Could not retrieve existing Windows update policies from $endpoint`: $_"
            [void]$failedListEndpoints.Add($endpoint)
        }
    }

    # Build creation payloads
    $policiesToCreate = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $eligibleTemplates) {
        $templateFile = $entry.File
        $template = $entry.Template
        $displayName = $entry.DisplayName
        $route = $entry.Route
        $endpoint = $route.Endpoint

        try {
            $lookupNames = if ($script:StrictImportPrefix -eq $true) { @($displayName) } else { @($displayName, [string]$template.displayName) }
            $matchedExistingName = $null
            foreach ($lookupName in $lookupNames) {
                if ($lookupName -and $existingByEndpoint[$endpoint].ContainsKey($lookupName) -and $existingByEndpoint[$endpoint][$lookupName].IsTagged) {
                    $matchedExistingName = $lookupName
                    break
                }
            }

            if ($matchedExistingName) {
                Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                $results += New-HydrationResult `
                    -Name $displayName `
                    -Id $existingByEndpoint[$endpoint][$matchedExistingName].Id `
                    -Path $templateFile.FullName `
                    -Platform 'Windows' `
                    -Type $route.ResultType `
                    -Action 'Skipped' `
                    -Status 'Already exists'
                continue
            }

            if ($failedListEndpoints.Contains($endpoint)) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type $route.ResultType
                continue
            }

            $importBody = Copy-DeepObject -InputObject $template
            Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties $route.ReadOnlyProperties

            $importBody.displayName = $displayName
            $importBody.description = New-HydrationDescription -ExistingText $importBody.description

            if ($importBody.PSObject.Properties['roleScopeTagIds']) {
                $importBody.roleScopeTagIds = @('0')
            } else {
                $importBody | Add-Member -MemberType NoteProperty -Name 'roleScopeTagIds' -Value @('0') -Force
            }

            $policiesToCreate.Add(@{
                    Name       = $displayName
                    Path       = $templateFile.FullName
                    Platform   = 'Windows'
                    Endpoint   = $endpoint
                    ResultType = $route.ResultType
                    BodyJson   = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                })
        } catch {
            $errMessage = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed to prepare: $($templateFile.Name) - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Platform 'Windows' -Type $route.ResultType -Action 'Failed' -Status "Prepare error: $errMessage"
        }
    }

    if ($policiesToCreate.Count -eq 0) {
        return $results
    }

    if (-not $PSCmdlet.ShouldProcess("$($policiesToCreate.Count) Windows update policy/policies", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($policy in $policiesToCreate) {
                Write-HydrationLog -Message "  WouldCreate: $($policy.Name)" -Level Info
                $results += New-HydrationResult -Name $policy.Name -Path $policy.Path -Platform $policy.Platform -Type $policy.ResultType -Action 'WouldCreate' -Status 'DryRun'
            }
        }
        return $results
    }

    $batchByEndpoint = [ordered]@{}
    foreach ($policy in $policiesToCreate) {
        $relativePath = $policy.Endpoint -replace '^beta/', ''
        if (-not $batchByEndpoint.Contains($relativePath)) {
            $batchByEndpoint[$relativePath] = @{
                ResultType = $policy.ResultType
                Items      = @()
            }
        }
        $batchByEndpoint[$relativePath].Items += @{
            Name     = $policy.Name
            Path     = $policy.Path
            Platform = $policy.Platform
            Type     = $policy.ResultType
            BodyJson = $policy.BodyJson
        }
    }

    foreach ($relativePath in $batchByEndpoint.Keys) {
        $entry = $batchByEndpoint[$relativePath]
        $results += Invoke-GraphBatchOperation -Items $entry.Items -Operation 'POST' -BaseUrl "/$relativePath" -ResultType $entry.ResultType
    }

    return $results
}
