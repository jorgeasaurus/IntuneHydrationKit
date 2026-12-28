function Import-CISBaseline {
    <#
    .SYNOPSIS
        Imports CIS Baseline policies from bundled templates
    .DESCRIPTION
        Imports CIS Benchmark and industry baseline policies from the Templates/CISBaselines directory.
        Supports Settings Catalog, Compliance, and Device Configuration policies.
        Routes each policy to the correct Graph API endpoint based on its @odata.type property.
    .PARAMETER BaselinePath
        Path to the CISBaselines directory (defaults to Templates/CISBaselines)
    .PARAMETER TenantId
        Target tenant ID (uses connected tenant if not specified)
    .PARAMETER Platform
        Filter imports by platform. Valid values: Windows, macOS, iOS, Android, Linux, All.
        Defaults to 'All'. Filters based on the 'platforms' property inside each JSON policy.
    .PARAMETER ImportMode
        Import mode: SkipIfExists (default - skip policies that already exist)
    .PARAMETER RemoveExisting
        Delete existing CIS baseline policies created by this kit instead of importing
    .EXAMPLE
        Import-CISBaseline
    .EXAMPLE
        Import-CISBaseline -Platform Windows
    .EXAMPLE
        Import-CISBaseline -RemoveExisting
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$BaselinePath,

        [Parameter()]
        [string]$TenantId,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'Linux', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [ValidateSet('SkipIfExists')]
        [string]$ImportMode = 'SkipIfExists',

        [Parameter()]
        [switch]$RemoveExisting
    )

    $baselineContext = Resolve-HydrationBaselineContext `
        -TenantId $TenantId `
        -BaselinePath $BaselinePath `
        -TemplateSubfolder 'CISBaselines' `
        -Label 'CIS Baseline' `
        -RemoveExisting:$RemoveExisting `
        -CommandRuntime $PSCmdlet
    $TenantId = $baselineContext.TenantId
    $BaselinePath = $baselineContext.BaselinePath

    $importMetadata = Get-BaselineImportMetadata -Kind 'CIS'
    $odataTypeToEndpoint = $importMetadata.ODataTypeToEndpoint
    $odataContextToEndpoint = $importMetadata.ODataContextToEndpoint
    $platformValueMapping = $importMetadata.PlatformValueMapping
    $endpointNamePropertyMap = @{
        'deviceManagement/configurationPolicies' = 'name'
        'deviceManagement/compliancePolicies'    = 'name'
    }

    $results = @()

    function Get-CISNameProperty {
        param(
            [Parameter(Mandatory)]
            [string]$Endpoint
        )

        if ($endpointNamePropertyMap.ContainsKey($Endpoint)) {
            return $endpointNamePropertyMap[$Endpoint]
        }

        return 'displayName'
    }

    # Remove existing CIS baseline policies if requested
    if ($RemoveExisting) {
        if ([string]::IsNullOrWhiteSpace($BaselinePath) -or -not (Test-Path -LiteralPath $BaselinePath)) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("A resolvable CIS baseline template path is required when using -RemoveExisting. Unable to load templates from: $BaselinePath"),
                'BaselinePathRequiredForDelete',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $BaselinePath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        $knownTemplateNames = Get-CISBaselineTemplateNameSet -Path $BaselinePath -Platform $Platform -PlatformValueMapping $platformValueMapping
        if (-not $knownTemplateNames -or $knownTemplateNames.Count -eq 0) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("Unable to load CIS baseline template names from '$BaselinePath'. Deletion is blocked to avoid removing hydration-marked objects without template matching."),
                'TemplateNamesRequiredForDelete',
                [System.Management.Automation.ErrorCategory]::InvalidData,
                $BaselinePath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        $deleteEndpoints = @(
            'beta/deviceManagement/configurationPolicies',
            'beta/deviceManagement/groupPolicyConfigurations',
            'beta/deviceManagement/intents',
            'beta/deviceManagement/compliancePolicies',
            'beta/deviceManagement/deviceCompliancePolicies',
            'beta/deviceManagement/deviceConfigurations'
        )

        $listFailures = [System.Collections.Generic.List[object]]::new()
        $policiesToDelete = @(Get-HydrationDeleteCandidates -Endpoint $deleteEndpoints -KnownTemplateNames $knownTemplateNames -ListFailures $listFailures)
        foreach ($failure in $listFailures) {
            if ($failure.PSObject.Properties['IsVerificationFailure'] -and $failure.IsVerificationFailure) {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $failure.ErrorRecord
                $results += New-HydrationResult -Name $failure.Endpoint -Id $failure.Id -Type 'CISBaselinePolicy' -Action 'Failed' -Status $failure.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            } else {
                $results += New-HydrationLookupFailedResult -Name $failure.Endpoint -Type 'CISBaselinePolicy' -Delete -ErrorRecord $failure.ErrorRecord
            }
        }

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose "No CIS baseline policies found to delete"
            return $results
        }

        if (-not $PSCmdlet.ShouldProcess("$($policiesToDelete.Count) CIS baseline policies", "Delete")) {
            if ($WhatIfPreference) {
                foreach ($policy in $policiesToDelete) {
                    Write-HydrationLog -Message "  WouldDelete: $($policy.Name)" -Level Info
                    $results += New-HydrationResult -Name $policy.Name -Type 'CISBaselinePolicy' -Action 'WouldDelete' -Status 'DryRun'
                }
            }
            return $results
        }

        $results += Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -ResultType 'CISBaselinePolicy'

        return $results
    }

    # Collect all JSON files from category folders (flat structure: category/policy.json)
    $categoryFolders = Get-ChildItem -LiteralPath $BaselinePath -Directory | Where-Object {
        $_.Name -notmatch '^\.'
    }

    # Collect all policies with their metadata
    $allPolicies = @()
    foreach ($categoryFolder in $categoryFolders) {
        $jsonFiles = Get-ChildItem -LiteralPath $categoryFolder.FullName -Filter "*.json" -File -Recurse
        foreach ($jsonFile in $jsonFiles) {
            $allPolicies += @{
                File     = $jsonFile
                Category = $categoryFolder.Name
            }
        }
    }

    $totalPolicies = $allPolicies.Count
    if ($totalPolicies -eq 0) {
        Write-Verbose "No CIS baseline policies found to import"
        return $results
    }

    $shouldImport = $PSCmdlet.ShouldProcess("$totalPolicies policies from CIS Baselines", "Import to Intune")
    if (-not $shouldImport -and -not $WhatIfPreference) {
        return $results
    }

    $logParams = @{
        Message = "Discovered $totalPolicies CIS baseline templates across $($categoryFolders.Count) folders"
        Level   = 'Info'
    }
    Write-HydrationLog @logParams

    # Pre-fetch existing policies from all unique endpoints
    $endpointPolicyCache = @{}
    $failedCacheEndpoints = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $uniqueEndpoints = $odataTypeToEndpoint.Values | Sort-Object -Unique
    $cacheIndex = 0
    foreach ($cacheEndpoint in $uniqueEndpoints) {
        $cacheIndex++
        $logParams = @{
            Message = "Caching existing CIS policies ($cacheIndex/$($uniqueEndpoints.Count)): $cacheEndpoint"
            Level   = 'Info'
        }
        Write-HydrationLog @logParams
        $endpointPolicyCache[$cacheEndpoint] = New-HydrationNameTable
        try {
            Get-GraphPagedResults -Uri "beta/$cacheEndpoint" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    $nameProperty = Get-CISNameProperty -Endpoint $cacheEndpoint
                    $policyDisplayName = if ($nameProperty -eq 'name') {
                        if ($policy.name) { $policy.name } elseif ($policy.displayName) { $policy.displayName } else { $null }
                    } else {
                        if ($policy.displayName) { $policy.displayName } elseif ($policy.name) { $policy.name } else { $null }
                    }
                    if ($policyDisplayName -and -not $endpointPolicyCache[$cacheEndpoint].ContainsKey($policyDisplayName)) {
                        $endpointPolicyCache[$cacheEndpoint][$policyDisplayName] = @{
                            Id = $policy.id
                        }
                    }
                }
            }
        } catch {
            Write-Verbose "Could not cache policies from $cacheEndpoint - will check individually"
            [void]$failedCacheEndpoints.Add($cacheEndpoint)
        }
    }

    $logParams = @{
        Message = 'Caching complete. Preparing CIS baseline payloads...'
        Level   = 'Info'
    }
    Write-HydrationLog @logParams

    $policiesToCreate = @()
    $queuedPoliciesByEndpoint = @{}
    # Graph host of the connected cloud, resolved by the first body that carries a commercial @odata.bind reference
    $graphBaseUri = $null

    function Update-CISSecretSettingValues {
        param(
            [Parameter(Mandatory)]
            [object]$Node
        )

        if ($null -eq $Node) {
            return
        }

        $hasProperties = $Node.PSObject -and $Node.PSObject.Properties
        if (-not $hasProperties) {
            return
        }

        if ($Node.PSObject.Properties['settingDefinitionId'] -and $Node.PSObject.Properties['simpleSettingValue']) {
            $settingDefinitionId = [string]$Node.settingDefinitionId
            $settingName = ($settingDefinitionId -split '[_-]')[-1]
            $simpleSettingValue = $Node.simpleSettingValue

            if ($simpleSettingValue -and
                $simpleSettingValue.PSObject.Properties['@odata.type'] -and
                $simpleSettingValue.'@odata.type' -eq '#microsoft.graph.deviceManagementConfigurationStringSettingValue' -and
                $settingName -match '(?i)(password|secret|credential)s?$') {
                $simpleSettingValue.'@odata.type' = '#microsoft.graph.deviceManagementConfigurationSecretSettingValue'
                if ($simpleSettingValue.PSObject.Properties['valueState']) {
                    $simpleSettingValue.valueState = 'notEncrypted'
                } else {
                    $simpleSettingValue | Add-Member -MemberType NoteProperty -Name valueState -Value 'notEncrypted'
                }
            }
        }

        foreach ($property in $Node.PSObject.Properties) {
            $value = $property.Value
            if ($null -eq $value -or $value -is [string]) {
                continue
            }

            if ($value -is [System.Collections.IEnumerable]) {
                foreach ($item in $value) {
                    Update-CISSecretSettingValues -Node $item
                }
                continue
            }

            Update-CISSecretSettingValues -Node $value
        }
    }

    foreach ($policyEntry in $allPolicies) {
        $jsonFile = $policyEntry.File
        $category = $policyEntry.Category
        $policyName = [System.IO.Path]::GetFileNameWithoutExtension($jsonFile.Name)

        try {
            $jsonContent = Get-Content -LiteralPath $jsonFile.FullName -Raw -Encoding utf8
            $jsonContent = $jsonContent.TrimStart([char]0xFEFF)
            # Connect-IntuneHydration also accepts a tenant domain. These settings need the GUID, so without one the
            # token stays and the placeholder check below skips the template.
            if ($TenantId -match '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' -and $jsonContent.IndexOf('%OrganizationId%', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                Write-Verbose "Replacing %OrganizationId% with tenant ID in $policyName"
                $jsonContent = $jsonContent.Replace('%OrganizationId%', $TenantId, [System.StringComparison]::OrdinalIgnoreCase)
            }
            $policyContent = $jsonContent | ConvertFrom-Json
            $odataType = $policyContent.'@odata.type'
            $odataContext = $policyContent.'@odata.context'

            # Some exported templates omit @odata.type but still include enough metadata to infer the endpoint.
            $typeEndpoint = $null
            if ($odataType -and $odataTypeToEndpoint.ContainsKey($odataType)) {
                $typeEndpoint = $odataTypeToEndpoint[$odataType]
            } elseif ($odataContext) {
                foreach ($contextFragment in $odataContextToEndpoint.Keys) {
                    if ($odataContext -like "*$contextFragment*") {
                        $typeEndpoint = $odataContextToEndpoint[$contextFragment]
                        break
                    }
                }
            } elseif ($policyContent.PSObject.Properties['settings'] -and $policyContent.PSObject.Properties['platforms'] -and $policyContent.PSObject.Properties['technologies']) {
                $typeEndpoint = 'deviceManagement/configurationPolicies'
            }

            if (-not $typeEndpoint) {
                $unsupportedType = if ($odataType) { $odataType } else { '<missing>' }
                Write-Verbose "  Skipping $policyName - unsupported @odata.type: $unsupportedType"
                $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "CISBaseline/$category" -Action 'Skipped' -Status "Unsupported @odata.type: $unsupportedType"
                continue
            }

            # Platform filtering is resolved through the same helper used for delete scoping.
            if ($Platform -and $Platform -notcontains 'All') {
                $mappedPlatforms = @(Resolve-CISBaselineTemplatePlatform -TemplateContent $policyContent -TemplateFile $jsonFile -BaselinePath $BaselinePath -PlatformValueMapping $platformValueMapping)
                if ($mappedPlatforms.Count -eq 0) {
                    Write-Verbose "  Skipping $policyName - platform could not be resolved for scoped import"
                    continue
                }

                if (-not ($mappedPlatforms | Where-Object { $_ -in $Platform })) {
                    Write-Verbose "  Skipping $policyName - platform '$($mappedPlatforms -join ', ')' not in filter"
                    continue
                }
            }

            # Get display name with import prefix
            $displayName = if ($policyContent.displayName) {
                "$($script:ImportPrefix)$($policyContent.displayName)"
            } elseif ($policyContent.name) {
                "$($script:ImportPrefix)$($policyContent.name)"
            } else {
                "$($script:ImportPrefix)$policyName"
            }

            # Check if policy exists using pre-fetched cache (prefixed name only in strict prefix mode)
            # Runs before placeholder gating so reruns report already-customized tenant policies as 'Already exists'.
            $unprefixedName = if ($policyContent.displayName) { $policyContent.displayName } elseif ($policyContent.name) { $policyContent.name } else { $policyName }
            $lookupNames = @($displayName)
            if ($script:StrictImportPrefix -ne $true -and $unprefixedName -ne $displayName) {
                $lookupNames += $unprefixedName
            }

            $existingPolicy = $null
            $matchedName = $null
            $lookupFailed = $false
            if ($failedCacheEndpoints.Contains($typeEndpoint)) {
                # Cache unavailable for this endpoint - fall back to per-policy individual existence check.
                # Single quotes in the name are escaped by doubling them, which is the correct OData string escape.
                $nameField = Get-CISNameProperty -Endpoint $typeEndpoint
                foreach ($lookupName in $lookupNames) {
                    $odataFilter = [System.Uri]::EscapeDataString("$nameField eq '$($lookupName -replace "'", "''")'")
                    try {
                        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                            $null = Update-HydrationGraphTokenIfNeeded
                        }
                        $lookupResult = Invoke-MgGraphRequest -Method GET -Uri "beta/$($typeEndpoint)?`$filter=$odataFilter&`$top=1" -ErrorAction Stop
                        if ($lookupResult.value -and $lookupResult.value.Count -gt 0) {
                            $existingPolicy = @{ Id = $lookupResult.value[0].id }
                            break
                        }
                    } catch {
                        Write-Verbose "Individual policy lookup failed for '$lookupName' in $typeEndpoint`: $_"
                        $lookupFailed = $true
                    }
                }
            } else {
                $matchedName = $lookupNames | Where-Object { $endpointPolicyCache[$typeEndpoint].ContainsKey($_) } | Select-Object -First 1
                $existingPolicy = if ($matchedName) { $endpointPolicyCache[$typeEndpoint][$matchedName] } else { $null }
            }

            if ($existingPolicy -and $ImportMode -eq 'SkipIfExists') {
                $verifyUri = "beta/$typeEndpoint/$($existingPolicy.Id)"
                $alreadyExists = Test-GraphResourceExists -Uri $verifyUri
                if (-not $alreadyExists) {
                    Write-Verbose "Policy '$displayName' returned not found on verify - stale data, will create"
                    if ($matchedName) { $null = $endpointPolicyCache[$typeEndpoint].Remove($matchedName) }
                }

                if ($alreadyExists) {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "CISBaseline/$category" -Action 'Skipped' -Status 'Already exists'
                    continue
                }
            }

            if ($lookupFailed -and -not $existingPolicy) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $jsonFile.FullName -Type "CISBaseline/$category"
                continue
            }

            $unfilledPlaceholders = @(Get-HydrationTemplatePlaceholder -PolicyContent $policyContent)
            if ($unfilledPlaceholders.Count -gt 0) {
                $placeholderList = $unfilledPlaceholders -join ', '
                Write-HydrationLog -Message "  Skipped: $displayName - requires customization (unfilled placeholder: $placeholderList)" -Level Warning
                $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "CISBaseline/$category" -Action 'Skipped' -Status "Requires customization: unfilled placeholder(s): $placeholderList"
                continue
            }

            if (-not $queuedPoliciesByEndpoint.ContainsKey($typeEndpoint)) {
                $queuedPoliciesByEndpoint[$typeEndpoint] = New-HydrationNameTable
            }
            $queuedNameKey = if ($script:StrictImportPrefix -eq $true) { $displayName } else { $displayName.Trim() }
            if ($queuedPoliciesByEndpoint[$typeEndpoint].ContainsKey($queuedNameKey)) {
                Write-HydrationLog -Message "  Skipped: $displayName - duplicate template name already queued for $typeEndpoint" -Level Warning
                $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "CISBaseline/$category" -Action 'Skipped' -Status 'Duplicate template name already queued'
                continue
            }

            # Prepare import body using canonical baseline payload builder
            $importBody = ConvertTo-HydrationBaselinePayload `
                -PolicyContent $policyContent `
                -DisplayName $displayName `
                -Endpoint $typeEndpoint `
                -TransformSetting {
                    param($settingNode)
                    Update-CISSecretSettingValues -Node $settingNode
                }

            if ($typeEndpoint -eq 'deviceManagement/groupPolicyConfigurations' -and $importBody.PSObject.Properties['definitionValues']) {
                # Templates name the commercial Graph host in @odata.bind references; send the connected cloud's host.
                # An environment Get-HydrationGraphEnvironmentInfo does not know fails this policy below.
                if ((Convert-HydrationODataBindHost -InputObject $importBody.definitionValues) -gt 0) {
                    if (-not $graphBaseUri) {
                        $graphEnvironment = (Get-MgContext).Environment
                        $graphBaseUri = (Get-HydrationGraphEnvironmentInfo -Environment ($graphEnvironment ? $graphEnvironment : 'Global')).Endpoint
                    }
                    $null = Convert-HydrationODataBindHost -InputObject $importBody.definitionValues -GraphBaseUri $graphBaseUri
                }
            }

            $queuedPoliciesByEndpoint[$typeEndpoint][$queuedNameKey] = $true
            $policiesToCreate += @{
                Name     = $displayName
                Path     = $jsonFile.FullName
                Type     = "CISBaseline/$category"
                Url      = "/$typeEndpoint"
                BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress)
            }
        } catch {
            $errorMsg = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed to prepare: $policyName - $errorMsg" -Level Warning
            $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "CISBaseline/$category" -Action 'Failed' -Status "Prepare error: $errorMsg"
        }
    }

    # Batch create all collected policies
    if ($policiesToCreate.Count -gt 0) {
        if ($shouldImport) {
            $logParams = @{
                Message = "Prepared $($policiesToCreate.Count) CIS baseline payloads. Starting batch import..."
                Level   = 'Info'
            }
            Write-HydrationLog @logParams
            $results += Invoke-GraphBatchOperation -Items $policiesToCreate -Operation 'POST' -ResultType 'CISBaselinePolicy'
        } else {
            $logParams = @{
                Message = "Prepared $($policiesToCreate.Count) CIS baseline payloads. Reporting WhatIf results..."
                Level   = 'Info'
            }
            Write-HydrationLog @logParams

            foreach ($policyToCreate in $policiesToCreate) {
                Write-HydrationLog -Message "  WouldCreate: $($policyToCreate.Name)" -Level Info
                $results += New-HydrationResult -Name $policyToCreate.Name -Path $policyToCreate.Path -Type $policyToCreate.Type -Action 'WouldCreate' -Status 'DryRun'
            }
        }
    }

    return $results
}
