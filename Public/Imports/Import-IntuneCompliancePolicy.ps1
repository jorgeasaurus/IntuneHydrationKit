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

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath "Compliance"
    }

    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Compliance template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -Recurse -ResourceType "compliance template"

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No compliance templates found in: $TemplatePath"
        return @()
    }

    # Prefetch existing compliance policies (paged) from both classic and linux endpoints
    # Store full policy objects so we can check descriptions later
    $existingPolicies = New-HydrationNameTable
    $failedListEndpoints = @()
    $failedListErrors = @{}
    # Each endpoint has different property names - use endpoint-specific $select
    $includeAllPlatforms = -not $Platform -or $Platform -contains 'All'
    $includeLinuxCompliance = $includeAllPlatforms -or $Platform -contains 'Linux'
    $includeClassicCompliance = $includeAllPlatforms -or @($Platform | Where-Object { $_ -ne 'Linux' }).Count -gt 0
    $endpointsToList = @()
    if ($includeClassicCompliance) {
        $endpointsToList += @{ Uri = "beta/deviceManagement/deviceCompliancePolicies"; Select = "id,displayName,description" }
    }
    if ($includeLinuxCompliance) {
        $endpointsToList += @{ Uri = "beta/deviceManagement/compliancePolicies"; Select = "id,name,description" }
    }
    $existingPolicyList = [System.Collections.Generic.List[object]]::new()
    $seenPolicyIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ep in $endpointsToList) {
        try {
            Get-GraphPagedResults -Uri "$($ep.Uri)`?`$select=$($ep.Select)" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    $policyName = if ($policy.displayName) { $policy.displayName } elseif ($policy.name) { $policy.name } else { $null }
                    if ($policyName) {
                        $isTagged = Test-HydrationKitObject -Description $policy.description
                        $policyId = [string]$policy.id
                        if ([string]::IsNullOrWhiteSpace($policyId) -or $seenPolicyIds.Add($policyId)) {
                            $existingPolicyList.Add(@{
                                    Name        = $policyName
                                    Id          = $policy.id
                                    Description = $policy.description
                                    Endpoint    = $ep.Uri
                                    IsTagged    = $isTagged
                                })
                        }

                        if (-not $existingPolicies.ContainsKey($policyName)) {
                            $existingPolicies[$policyName] = @{
                                Id          = $policy.id
                                Description = $policy.description
                                Endpoint    = $ep.Uri
                                IsTagged    = $isTagged
                            }
                        } elseif ($isTagged -and -not $existingPolicies[$policyName].IsTagged) {
                            $existingPolicies[$policyName] = @{
                                Id          = $policy.id
                                Description = $policy.description
                                Endpoint    = $ep.Uri
                                IsTagged    = $true
                            }
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Failed to list compliance policies from $($ep.Uri): $_"
            $failedListEndpoints += $ep.Uri
            $failedListErrors[$ep.Uri] = $_
            continue
        }
    }

    $results = @()

    # Remove existing policies if requested
    # SAFETY: Only delete policies that have "Imported by Intune Hydration Kit" in description
    if ($RemoveExisting) {
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles

        foreach ($failedEndpoint in $failedListEndpoints) {
            $results += New-HydrationLookupFailedResult -Name $failedEndpoint -Type 'CompliancePolicy' -Delete -ErrorRecord $failedListErrors[$failedEndpoint]
        }

        # Collect policies to delete (only those with hydration marker and matching template name)
        $policiesToDelete = @()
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
                    $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type 'CompliancePolicy' -Action 'Failed' -Status $deleteDecision.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                } else {
                    Write-Verbose "Skipping '$policyName' - $($deleteDecision.Message)"
                }
                continue
            }

            $policiesToDelete += @{
                Name = $policyName
                Id   = $policyInfo.Id
                Url  = "/$($policyInfo.Endpoint -replace '^beta/', '')/$($policyInfo.Id)"
            }
        }

        # A custom import prefix (strict mode) also deletes the run's own compliance scripts. Each
        # policy names its script, so read that before the policies are gone.
        $linkedScriptIds = @()
        if ($script:StrictImportPrefix -eq $true) {
            $linkedScriptIds = @(Get-HydrationCompliancePolicyScriptId -TemplateFiles $templateFiles -Policies $policiesToDelete)
        }

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose "No compliance policies found to delete"
        } elseif (-not $PSCmdlet.ShouldProcess("$($policiesToDelete.Count) compliance policies", "Delete")) {
            # Handle WhatIf mode
            foreach ($policy in $policiesToDelete) {
                Write-HydrationLog -Message "  WouldDelete: $($policy.Name)" -Level Info
                $results += New-HydrationResult -Name $policy.Name -Type 'CompliancePolicy' -Action 'WouldDelete' -Status 'DryRun'
            }
        } else {
            # Batch delete policies using centralized helper
            $results += Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -ResultType 'CompliancePolicy'
        }

        # The scripts go after the policies that use them. The default prefix never deletes a compliance script.
        if ($script:StrictImportPrefix -eq $true) {
            $results += Remove-HydrationComplianceScript -TemplateFiles $templateFiles -LinkedScriptId $linkedScriptIds -CommandRuntime $PSCmdlet -WhatIfEnabled $WhatIfPreference
        }

        return $results
    }

    # Collect policies to create - separate standard and custom (with scripts)
    $standardPoliciesToCreate = @()
    $customPoliciesToCreate = @()

    foreach ($templateFile in $templateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
            $displayName = "$($script:ImportPrefix)$($template.displayName)"
            if (-not $template.displayName) {
                Write-Warning "Template missing displayName: $($templateFile.FullName)"
                $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status 'Missing displayName'
                continue
            }

            $filenamePlatform = $null
            foreach ($platformName in @('Windows', 'macOS', 'iOS', 'Android', 'Linux')) {
                if ($templateFile.Name -like "$platformName-*") {
                    $filenamePlatform = $platformName
                    break
                }
            }

            $templatePlatformValues = @($template.platforms | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $platformLabels = @{ windows = 'Windows'; windows10 = 'Windows'; macos = 'macOS'; ios = 'iOS'; android = 'Android'; linux = 'Linux' }
            $metadataPlatforms = @($templatePlatformValues | ForEach-Object { $platformLabels[$_.ToLowerInvariant()] } | Where-Object { $_ } | Select-Object -Unique)
            if ($filenamePlatform -and $metadataPlatforms.Count -gt 0 -and
                ($metadataPlatforms -notcontains $filenamePlatform -or $metadataPlatforms.Count -gt 1)) {
                Write-Warning "Template platform metadata '$($metadataPlatforms -join ', ')' does not match file platform '$filenamePlatform': $($templateFile.FullName)"
            }

            # Choose endpoint: Linux uses compliancePolicies, others use deviceCompliancePolicies.
            # If the filename scoped the template to a non-Linux platform, do not let contradictory JSON route it to Linux.
            $templateTechnologies = @($template.technologies | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            $isLinuxCompliance = (-not $filenamePlatform -or $filenamePlatform -eq 'Linux') -and
            $templatePlatformValues.Count -eq 1 -and $templatePlatformValues[0] -eq 'linux' -and
            $templateTechnologies.Count -eq 1 -and $templateTechnologies[0] -eq 'linuxMdm'
            $endpoint = if ($isLinuxCompliance) {
                "deviceManagement/compliancePolicies"
            } else {
                "deviceManagement/deviceCompliancePolicies"
            }

            # Check both prefixed and unprefixed names to avoid duplicates when upgrading from pre-prefix tenants
            # (prefixed name only in strict prefix mode)
            $lookupNames = @($displayName)
            if ($script:StrictImportPrefix -ne $true) {
                if ($template.displayName -and $template.displayName -ne $displayName) {
                    $lookupNames += $template.displayName
                }
                if ($isLinuxCompliance -and $template.name -and $template.name -ne $template.displayName) {
                    $lookupNames += $template.name
                }
            }

            $alreadyExists = $false
            foreach ($ln in $lookupNames) {
                if ($existingPolicies.ContainsKey($ln) -and $existingPolicies[$ln].IsTagged) {
                    $alreadyExists = $true
                    break
                }
            }

            # Verify via targeted GET to guard against stale prefetch data after deletes
            if ($alreadyExists) {
                $matchedName = $lookupNames | Where-Object { $existingPolicies.ContainsKey($_) -and $existingPolicies[$_].IsTagged } | Select-Object -First 1
                $matchedPolicy = $existingPolicies[$matchedName]
                $verifyEndpoint = if ($matchedPolicy.Endpoint -match '^beta/') {
                    $matchedPolicy.Endpoint
                } else {
                    "beta/$($matchedPolicy.Endpoint)"
                }
                $verifyUri = "$verifyEndpoint/$($matchedPolicy.Id)"
                if (-not (Test-GraphResourceExists -Uri $verifyUri)) {
                    Write-Verbose "Policy '$matchedName' returned not found on verify - stale data, will create"
                    $alreadyExists = $false
                }
            }

            if ($alreadyExists) {
                Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Skipped' -Status 'Already exists'
                continue
            }

            if ("beta/$endpoint" -in $failedListEndpoints) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy'
                continue
            }

            $importBody = Copy-DeepObject -InputObject $template
            Remove-ReadOnlyGraphProperties -InputObject $importBody

            # Apply import prefix to body
            if ($importBody.displayName) { $importBody.displayName = $displayName }

            # Add hydration kit tag to description
            $importBody.description = New-HydrationDescription -ExistingText $importBody.description

            # Linux endpoint expects 'name' instead of displayName; ensure it matches the prefixed name
            if ($isLinuxCompliance) {
                $importBody | Add-Member -MemberType NoteProperty -Name name -Value $displayName -Force
            }

            # Custom compliance policies with scripts need sequential processing
            if ($importBody.deviceCompliancePolicyScript) {
                $customPoliciesToCreate += @{
                    Name       = $displayName
                    Path       = $templateFile.FullName
                    Endpoint   = $endpoint
                    ImportBody = $importBody
                    Template   = $template
                }
            } else {
                # Remove internal helper definition before storing
                if ($importBody.PSObject.Properties['deviceCompliancePolicyScriptDefinition']) {
                    $null = $importBody.PSObject.Properties.Remove('deviceCompliancePolicyScriptDefinition')
                }

                # Store body as JSON string to avoid PowerShell serialization issues
                $standardPoliciesToCreate += @{
                    Name     = $displayName
                    Path     = $templateFile.FullName
                    Url      = "/$endpoint"
                    BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                }
            }
        } catch {
            $errMessage = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed to prepare: $($templateFile.Name) - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status "Prepare error: $errMessage"
        }
    }

    # Handle WhatIf mode
    if (-not $PSCmdlet.ShouldProcess("$($standardPoliciesToCreate.Count + $customPoliciesToCreate.Count) compliance policies", "Create")) {
        foreach ($policy in $standardPoliciesToCreate) {
            Write-HydrationLog -Message "  WouldCreate: $($policy.Name)" -Level Info
            $results += New-HydrationResult -Name $policy.Name -Path $policy.Path -Type 'CompliancePolicy' -Action 'WouldCreate' -Status 'DryRun'
        }
        foreach ($policy in $customPoliciesToCreate) {
            Write-HydrationLog -Message "  WouldCreate: $($policy.Name)" -Level Info
            $results += New-HydrationResult -Name $policy.Name -Path $policy.Path -Type 'CompliancePolicy' -Action 'WouldCreate' -Status 'DryRun'
        }
        return $results
    }

    # Batch create standard policies using centralized helper
    if ($standardPoliciesToCreate.Count -gt 0) {
        $results += Invoke-GraphBatchOperation -Items $standardPoliciesToCreate -Operation 'POST' -ResultType 'CompliancePolicy'
    }

    # The default prefix reuses any compliance script with the bare name. A custom import prefix (strict
    # mode) reuses only a script with exactly the prefixed name and the hydration marker.
    $existingComplianceScripts = New-HydrationNameTable
    $scriptListFailed = $false
    $strictScriptMatch = $script:StrictImportPrefix -eq $true
    $scriptSelect = if ($strictScriptMatch) { 'id,displayName,description' } else { 'id,displayName' }
    if ($customPoliciesToCreate.Count -gt 0) {
        try {
            Get-GraphPagedResults -Uri "beta/deviceManagement/deviceComplianceScripts?`$select=$scriptSelect" -ProcessItems {
                param($items)

                foreach ($script in $items) {
                    if ($strictScriptMatch -and -not (Test-HydrationKitObject -Description $script.description)) {
                        continue
                    }
                    if ($script.displayName -and -not $existingComplianceScripts.ContainsKey($script.displayName)) {
                        $existingComplianceScripts[$script.displayName] = $script.id
                    }
                }
            }
        } catch {
            Write-Warning "Failed to prefetch compliance scripts: $_"
            $scriptListFailed = $true
        }
    }

    # Process custom compliance policies with scripts sequentially (require script creation first)
    foreach ($policyInfo in $customPoliciesToCreate) {
        $displayName = $policyInfo.Name
        $templateFile = @{ FullName = $policyInfo.Path }
        $importBody = $policyInfo.ImportBody
        $template = $policyInfo.Template
        $endpoint = "beta/$($policyInfo.Endpoint)"

        try {
            $scriptDefinition = $template.deviceCompliancePolicyScriptDefinition
            $scriptDisplayName = Get-HydrationComplianceScriptName -Template $template

            # Step 1: Check if compliance script already exists or create it
            $scriptId = $null
            if ($existingComplianceScripts.ContainsKey($scriptDisplayName)) {
                $scriptId = $existingComplianceScripts[$scriptDisplayName]
            } elseif ($scriptListFailed) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy'
                continue
            } elseif ($scriptDefinition -and $scriptDefinition.detectionScriptContentBase64) {
                # Create the compliance script
                $scriptDescription = if ($scriptDefinition.description) { $scriptDefinition.description } else { "" }
                if ($strictScriptMatch) {
                    $scriptDescription = New-HydrationDescription -ExistingText $scriptDescription
                }
                $scriptBody = @{
                    description            = $scriptDescription
                    detectionScriptContent = $scriptDefinition.detectionScriptContentBase64
                    displayName            = $scriptDisplayName
                    enforceSignatureCheck  = [bool]$scriptDefinition.enforceSignatureCheck
                    publisher              = if ($scriptDefinition.publisher) { $scriptDefinition.publisher } else { "Publisher" }
                    runAs32Bit             = [bool]$scriptDefinition.runAs32Bit
                    runAsAccount           = if ($scriptDefinition.runAsAccount) { $scriptDefinition.runAsAccount } else { "system" }
                }
                $scriptPlatform = if ($scriptDefinition -is [System.Collections.IDictionary]) {
                    if ($scriptDefinition.Contains('platform')) { $scriptDefinition['platform'] } else { $null }
                } elseif ($scriptDefinition.PSObject.Properties['platform']) {
                    $scriptDefinition.platform
                } else {
                    $null
                }
                if ([string]::IsNullOrWhiteSpace([string]$scriptPlatform) -and [string]$template.'@odata.type' -eq '#microsoft.graph.macOSCompliancePolicy') {
                    $scriptPlatform = 'macOS'
                }
                if (-not [string]::IsNullOrWhiteSpace([string]$scriptPlatform)) {
                    $scriptBody['platform'] = [string]$scriptPlatform
                }

                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $newScript = Invoke-HydrationGraphCreate -Uri "beta/deviceManagement/deviceComplianceScripts" -Body ($scriptBody | ConvertTo-Json -Depth 10) -ContentType "application/json" -ErrorAction Stop
                $scriptId = $newScript.id
                $existingComplianceScripts[$scriptDisplayName] = $scriptId
            } else {
                Write-Warning "Skipping compliance policy '$displayName' - no script definition found with detectionScriptContentBase64"
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status 'Missing detectionScriptContentBase64 in deviceCompliancePolicyScriptDefinition'
                continue
            }

            # Step 2: Convert rules to base64
            $rulesSource = $scriptDefinition.rules
            if (-not $rulesSource) {
                Write-Warning "Skipping compliance policy '$displayName' - no rules found in deviceCompliancePolicyScriptDefinition"
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status 'Missing rules in deviceCompliancePolicyScriptDefinition'
                continue
            }

            $rulesJson = $rulesSource | ConvertTo-Json -Depth 100 -Compress
            $rulesBytes = [System.Text.Encoding]::UTF8.GetBytes($rulesJson)
            $rulesBase64 = [System.Convert]::ToBase64String($rulesBytes)

            # Step 3: Update the policy body with resolved values
            $policyScriptPayload = @{
                deviceComplianceScriptId = $scriptId
                rulesContent             = $rulesBase64
            }
            $runInterval = if ($template.deviceCompliancePolicyScript -is [System.Collections.IDictionary]) {
                if ($template.deviceCompliancePolicyScript.Contains('runIntervalInMinutes')) { $template.deviceCompliancePolicyScript['runIntervalInMinutes'] } else { $null }
            } elseif ($template.deviceCompliancePolicyScript -and $template.deviceCompliancePolicyScript.PSObject.Properties['runIntervalInMinutes']) {
                $template.deviceCompliancePolicyScript.runIntervalInMinutes
            } else {
                $null
            }
            if ($null -ne $runInterval -and -not [string]::IsNullOrWhiteSpace([string]$runInterval)) {
                $policyScriptPayload['runIntervalInMinutes'] = [int]$runInterval
            }
            $importBody.deviceCompliancePolicyScript = $policyScriptPayload

            # Remove internal helper definition before sending
            if ($importBody.PSObject.Properties['deviceCompliancePolicyScriptDefinition']) {
                $null = $importBody.PSObject.Properties.Remove('deviceCompliancePolicyScriptDefinition')
            }

            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $null = Invoke-HydrationGraphCreate -Uri $endpoint -Body ($importBody | ConvertTo-Json -Depth 100) -ContentType 'application/json' -ErrorAction Stop
            Write-HydrationLog -Message "  Created: $displayName" -Level Info
            $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Created' -Status 'Success'
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            $errMessage = $errorDetail.Message
            Write-HydrationLog -Message "  Failed: $displayName - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'CompliancePolicy' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        }
    }

    return $results
}
