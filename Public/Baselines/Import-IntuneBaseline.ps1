function Import-IntuneBaseline {
    <#
    .SYNOPSIS
        Imports OpenIntuneBaseline, Apple software update, Microsoft security baseline, Endpoint Privilege Management, or Windows maintenance window policies from bundled templates
    .DESCRIPTION
        Imports OpenIntuneBaseline policies from the Templates/OpenIntuneBaseline directory,
        Apple declarative device management (DDM) software update policies from Templates/AppleUpdates,
        the Microsoft 365 Apps for Enterprise and Microsoft Defender for Endpoint security baselines from
        Templates/SecurityBaselines, Windows Endpoint Privilege Management (EPM) policies from
        Templates/EndpointPrivilegeManagement, or Windows update maintenance window policies from
        Templates/MaintenanceWindows. Security baselines keep their baseline template reference.
        Templates with unfilled placeholders (such as REPLACE_TARGET_OS_VERSION) are skipped.
        The Defender for Endpoint security baseline is skipped when the tenant has no
        Defender for Endpoint license (WINDEFATP, MDE_LITE, or MDE_SMB service plan).
        EPM templates are skipped when the tenant has no Endpoint Privilege Management add-on,
        Microsoft Intune Suite, or Microsoft 365 E5 license.
        Supports Settings Catalog, Device Configuration, Compliance, and Update policies.
    .PARAMETER BaselinePath
        Path to the template directory (defaults to Templates/<TemplateSetName>)
    .PARAMETER TemplateSetName
        Bundled template set to import: OpenIntuneBaseline (default), AppleUpdates, SecurityBaselines,
        EndpointPrivilegeManagement, or MaintenanceWindows. Sets the default BaselinePath and the
        names used in logs and results. Sets other than OpenIntuneBaseline use the result type
        '<TemplateSetName>/<OS>/<folder>' and '<TemplateSetName>Policy', such as 'AppleUpdatesPolicy'
        or 'SecurityBaselinesPolicy'.
    .PARAMETER TenantId
        Target tenant ID (uses connected tenant if not specified)
    .PARAMETER ImportMode
        Import mode: SkipIfExists (default - skip policies that already exist)
    .PARAMETER Platform
        Filter baseline imports by platform. Valid values: Windows, macOS, iOS, Android, All.
        Defaults to 'All' which imports all baseline policies regardless of platform.
        - Windows: Imports from WINDOWS/ and WINDOWS365/ folders
        - macOS: Imports from MACOS/ folder
        - iOS: Imports from IOS/ and BYOD/ folders
        - Android: Imports from BYOD/ folder (app protection policies)
    .EXAMPLE
        Import-IntuneBaseline
    .EXAMPLE
        Import-IntuneBaseline -BaselinePath ./OpenIntuneBaseline -ImportMode SkipIfExists
    .EXAMPLE
        Import-IntuneBaseline -Platform Windows,macOS
    .EXAMPLE
        Import-IntuneBaseline -TemplateSetName AppleUpdates -Platform iOS -WhatIf
    .EXAMPLE
        Import-IntuneBaseline -TemplateSetName SecurityBaselines -WhatIf
    .EXAMPLE
        Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement -WhatIf
    .EXAMPLE
        Import-IntuneBaseline -TemplateSetName MaintenanceWindows -Platform Windows -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$BaselinePath,

        [Parameter()]
        [string]$TenantId,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [ValidateSet('SkipIfExists')]
        [string]$ImportMode = 'SkipIfExists',

        [Parameter()]
        [switch]$RemoveExisting,

        [Parameter()]
        [ValidateSet('OpenIntuneBaseline', 'AppleUpdates', 'SecurityBaselines', 'EndpointPrivilegeManagement', 'MaintenanceWindows')]
        [string]$TemplateSetName = 'OpenIntuneBaseline'
    )

    $baselineContext = Resolve-HydrationBaselineContext `
        -TenantId $TenantId `
        -BaselinePath $BaselinePath `
        -TemplateSubfolder $TemplateSetName `
        -Label $TemplateSetName `
        -RemoveExisting:$RemoveExisting `
        -CommandRuntime $PSCmdlet
    $TenantId = $baselineContext.TenantId
    $BaselinePath = $baselineContext.BaselinePath

    # OpenIntuneBaseline keeps its historical result types; other sets get their own so reports keep them apart
    $resultTypePrefix = if ($TemplateSetName -eq 'OpenIntuneBaseline') { '' } else { "$TemplateSetName/" }
    $policyResultType = if ($TemplateSetName -eq 'OpenIntuneBaseline') { 'BaselinePolicy' } else { "${TemplateSetName}Policy" }

    # OpenIntuneBaseline uses OS-based folder structure:
    # - OS/IntuneManagement/ - Exported by IntuneManagement tool (requires Windows GUI to import)
    # - OS/NativeImport/ - Settings Catalog policies that can be imported via Graph API
    # - BYOD/IntuneManagement/AppProtection/ - App protection policies (routed by @odata.type)

    $importMetadata = Get-BaselineImportMetadata -Kind 'OpenIntune'
    $endpointMap = $importMetadata.EndpointMap
    $odataTypeToEndpoint = $importMetadata.ODataTypeToEndpoint
    $intuneManagementFolders = $importMetadata.IntuneManagementFolders
    $skipFolders = $importMetadata.SkipFolders
    $appProtectionODataTypes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($endpointInfo in (Get-AppProtectionEndpointInfo)) {
        [void]$appProtectionODataTypes.Add($endpointInfo.ODataType)
    }
    $appProtectionODataTypesInScope = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($endpointInfo in (Get-AppProtectionEndpointInfo -Platform $Platform)) {
        [void]$appProtectionODataTypesInScope.Add($endpointInfo.ODataType)
    }

    $results = @()

    # Check Windows Driver Update license upfront (cached for all driver update profiles)
    $hasDriverUpdateLicense = $null  # Lazy-loaded when needed
    $hasEpmLicense = $null  # Lazy-loaded when an Endpoint Privilege Management template is prepared

    # The Microsoft Defender for Endpoint security baseline needs a Defender for Endpoint license
    $defenderBaselineTemplateBaseId = '49b8320f-e179-472e-8e2c-2fde00289ca2'
    $hasDefenderLicense = $null  # Lazy-loaded when needed

    # Remove existing baseline policies if requested
    # SAFETY: Only delete policies that have "Imported by Intune Hydration Kit" in description
    if ($RemoveExisting) {
        # Load template names to scope deletes to only policies this kit would create
        $deleteTemplateFiles = Get-FilteredTemplates -Path $BaselinePath -Platform $Platform -FilterMode 'Folder' -Recurse -ResourceType "$TemplateSetName template"
        if (-not $deleteTemplateFiles -or $deleteTemplateFiles.Count -eq 0) {
            Write-Verbose "No $TemplateSetName templates in scope for deletion"
            return $results
        }
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $deleteTemplateFiles

        # Delete from all endpoints used by baselines
        # Shared endpoints always included; platform-specific endpoints scoped by -Platform
        $deleteEndpoints = @(
            'beta/deviceManagement/configurationPolicies',
            'beta/deviceManagement/deviceConfigurations',
            'beta/deviceManagement/deviceCompliancePolicies'
        )

        # Add platform-specific endpoints only when that platform is in scope
        if (-not $Platform -or $Platform -contains 'All' -or $Platform -contains 'Windows') {
            $deleteEndpoints += 'beta/deviceManagement/windowsDriverUpdateProfiles'
        }
        if (-not $Platform -or $Platform -contains 'All' -or $Platform -contains 'Android') {
            $deleteEndpoints += 'beta/deviceAppManagement/androidManagedAppProtections'
        }
        if (-not $Platform -or $Platform -contains 'All' -or $Platform -contains 'iOS') {
            $deleteEndpoints += 'beta/deviceAppManagement/iosManagedAppProtections'
        }

        $listFailures = [System.Collections.Generic.List[object]]::new()
        $policiesToDelete = @(Get-HydrationDeleteCandidates -Endpoint $deleteEndpoints -KnownTemplateNames $knownTemplateNames -ListFailures $listFailures)
        foreach ($failure in $listFailures) {
            if ($failure.PSObject.Properties['IsVerificationFailure'] -and $failure.IsVerificationFailure) {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $failure.ErrorRecord
                $results += New-HydrationResult -Name $failure.Endpoint -Id $failure.Id -Type $policyResultType -Action 'Failed' -Status $failure.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            } else {
                $results += New-HydrationLookupFailedResult -Name $failure.Endpoint -Type $policyResultType -Delete -ErrorRecord $failure.ErrorRecord
            }
        }

        if ($policiesToDelete.Count -eq 0) {
            Write-Verbose "No baseline policies found to delete"
            return $results
        }

        # Handle WhatIf mode
        if (-not $PSCmdlet.ShouldProcess("$($policiesToDelete.Count) baseline policies", "Delete")) {
            if ($WhatIfPreference) {
                foreach ($policy in $policiesToDelete) {
                    Write-HydrationLog -Message "  WouldDelete: $($policy.Name)" -Level Info
                    $results += New-HydrationResult -Name $policy.Name -Type $policyResultType -Action 'WouldDelete' -Status 'DryRun'
                }
            }
            return $results
        }

        # Batch delete policies using centralized helper
        $results += Invoke-GraphBatchOperation -Items $policiesToDelete -Operation 'DELETE' -ResultType $policyResultType

        return $results
    }

    # Find all policy type subfolders within OS folders (WINDOWS, MACOS, IOS, BYOD, WINDOWS365)
    # OpenIntuneBaseline structure: OS/PolicyType/policy.json

    # Platform to folder mapping for filtering
    $platformFolderMapping = @{
        'Windows' = @('WINDOWS', 'WINDOWS365', 'Windows', 'Windows365')
        'macOS'   = @('MACOS', 'macOS', 'MacOS')
        'iOS'     = @('IOS', 'iOS', 'BYOD', 'byod')
        'Android' = @('BYOD', 'byod')
    }

    $osFolders = Get-ChildItem -LiteralPath $BaselinePath -Directory | Where-Object {
        $_.Name -notmatch '^\.'
    }

    # Filter OS folders by platform if specified
    if ($Platform -and $Platform -notcontains 'All') {
        $allowedFolders = @()
        foreach ($plat in $Platform) {
            if ($platformFolderMapping.ContainsKey($plat)) {
                $allowedFolders += $platformFolderMapping[$plat]
            }
        }
        $allowedFolders = $allowedFolders | Select-Object -Unique

        $osFolders = $osFolders | Where-Object {
            $folderName = $_.Name
            $allowedFolders -contains $folderName
        }

        Write-Verbose "Platform filter active: Processing folders: $($osFolders.Name -join ', ')"
    }

    $totalPolicies = 0
    $policyTypefolders = @()

    foreach ($osFolder in $osFolders) {
        # Get policy type subfolders within each OS folder
        $subFolders = Get-ChildItem -LiteralPath $osFolder.FullName -Directory | Where-Object {
            $_.Name -notmatch '^\.' -and (Get-ChildItem -LiteralPath $_.FullName -Filter "*.json" -File -Recurse).Count -gt 0
        }

        foreach ($subFolder in $subFolders) {
            $jsonFiles = Get-ChildItem -LiteralPath $subFolder.FullName -Filter "*.json" -File -Recurse
            $totalPolicies += $jsonFiles.Count
            $policyTypefolders += @{
                Folder     = $subFolder
                OsFolder   = $osFolder.Name
                PolicyType = $subFolder.Name
            }
        }
    }

    $shouldImport = $PSCmdlet.ShouldProcess("$totalPolicies policies from $TemplateSetName", "Import to Intune")
    if (-not $shouldImport -and -not $WhatIfPreference) {
        return $results
    }

    $logParams = @{
        Message = "Discovered $totalPolicies $TemplateSetName templates across $($policyTypefolders.Count) folders"
        Level   = 'Info'
    }
    Write-HydrationLog @logParams

    $activePolicyFolders = @($policyTypefolders | Where-Object { $_.PolicyType -notin $skipFolders })

    # Pre-fetch existing policies from selected template endpoints to avoid repeated API calls
    $endpointPolicyCache = @{}
    $failedCacheEndpoints = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $uniqueEndpointSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($policyFolder in $activePolicyFolders) {
        $folderName = $policyFolder.PolicyType
        $jsonFiles = Get-ChildItem -LiteralPath $policyFolder.Folder.FullName -Filter "*.json" -File -Recurse

        if ($folderName -in $intuneManagementFolders) {
            foreach ($jsonFile in $jsonFiles) {
                try {
                    $templateContent = Get-Content -LiteralPath $jsonFile.FullName -Raw | ConvertFrom-Json
                    $odataType = $templateContent.'@odata.type'
                    if ($appProtectionODataTypes.Contains($odataType) -and -not $appProtectionODataTypesInScope.Contains($odataType)) {
                        continue
                    }

                    $typeEndpoint = $odataTypeToEndpoint[$odataType]
                    if ($typeEndpoint) {
                        [void]$uniqueEndpointSet.Add($typeEndpoint)
                    }
                } catch {
                    Write-Verbose "Could not determine endpoint for $($jsonFile.FullName) during cache planning"
                }
            }
            continue
        }

        $endpoint = $endpointMap[$folderName]
        if ($endpoint) {
            [void]$uniqueEndpointSet.Add($endpoint)
        }
    }
    $uniqueEndpoints = @($uniqueEndpointSet) | Sort-Object
    $cacheIndex = 0
    foreach ($cacheEndpoint in $uniqueEndpoints) {
        $cacheIndex++
        $logParams = @{
            Message = "Caching existing policies ($cacheIndex/$($uniqueEndpoints.Count)): $cacheEndpoint"
            Level   = 'Info'
        }
        Write-HydrationLog @logParams
        $endpointPolicyCache[$cacheEndpoint] = New-HydrationNameTable
        try {
            Get-GraphPagedResults -Uri "beta/$cacheEndpoint" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    # Use 'name' for configurationPolicies, 'displayName' for others
                    $policyDisplayName = if ($cacheEndpoint -eq 'deviceManagement/configurationPolicies') {
                        $policy.name
                    } else {
                        if ($policy.displayName) { $policy.displayName } elseif ($policy.name) { $policy.name } else { $null }
                    }
                    if ($policyDisplayName -and -not $endpointPolicyCache[$cacheEndpoint].ContainsKey($policyDisplayName)) {
                        $endpointPolicyCache[$cacheEndpoint][$policyDisplayName] = $policy.id
                    }
                }
            }
        } catch {
            Write-Warning "Could not list existing policies from $cacheEndpoint`: $_"
            [void]$failedCacheEndpoints.Add($cacheEndpoint)
        }
    }

    $logParams = @{
        Message = "Caching complete. Preparing $TemplateSetName payloads..."
        Level   = 'Info'
    }
    Write-HydrationLog @logParams

    # Collect all policies to create with their prepared bodies
    $policiesToCreate = @()
    $folderIndex = 0

    foreach ($policyFolder in $policyTypefolders) {
        $folder = $policyFolder.Folder
        $folderName = $policyFolder.PolicyType
        $osName = $policyFolder.OsFolder

        # Skip folders that duplicate content from other folders (e.g., NativeImport duplicates IntuneManagement)
        if ($folderName -in $skipFolders) {
            Write-Verbose "Skipping $osName/$folderName - duplicates content from IntuneManagement folder"
            continue
        }

        $jsonFiles = Get-ChildItem -LiteralPath $folder.FullName -Filter "*.json" -File -Recurse
        $folderIndex++
        $logParams = @{
            Message = "Preparing $TemplateSetName folder ($folderIndex/$($activePolicyFolders.Count)): $osName/$folderName ($($jsonFiles.Count) templates)"
            Level   = 'Info'
        }
        Write-HydrationLog @logParams

        # For IntuneManagement folders, try to import using @odata.type routing
        if ($folderName -in $intuneManagementFolders) {
            foreach ($jsonFile in $jsonFiles) {
                $policyName = [System.IO.Path]::GetFileNameWithoutExtension($jsonFile.Name)

                try {
                    # Read JSON content and replace %OrganizationId% placeholder with actual tenant ID
                    $jsonContent = Get-Content -LiteralPath $jsonFile.FullName -Raw
                    if ($jsonContent -match '%OrganizationId%' -and $TenantId -match '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
                        Write-Verbose "Replacing %OrganizationId% with tenant ID in $policyName"
                        $jsonContent = $jsonContent -replace '%OrganizationId%', $TenantId
                    }
                    $policyContent = $jsonContent | ConvertFrom-Json
                    $odataType = $policyContent.'@odata.type'

                    if ($appProtectionODataTypes.Contains($odataType) -and -not $appProtectionODataTypesInScope.Contains($odataType)) {
                        Write-Verbose "Skipping $policyName - app protection template is outside selected platform filter"
                        continue
                    }

                    # Determine endpoint from @odata.type
                    $typeEndpoint = $odataTypeToEndpoint[$odataType]
                    if (-not $typeEndpoint) {
                        Write-Warning "  Skipping $policyName - unsupported @odata.type: $odataType"
                        $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status "Unsupported @odata.type: $odataType"
                        continue
                    }

                    # Check for Windows Driver Update license requirement
                    if ($typeEndpoint -eq 'deviceManagement/windowsDriverUpdateProfiles') {
                        # Lazy-load the license check (only check once)
                        if ($null -eq $hasDriverUpdateLicense) {
                            Write-Verbose "Checking Windows Driver Update license..."
                            $hasDriverUpdateLicense = Test-WindowsDriverUpdateLicense
                            if (-not $hasDriverUpdateLicense) {
                                Write-HydrationLog -Message "Windows Driver Update profiles require additional licensing (Windows E3/E5, M365 Business Premium, etc.)" -Level Warning
                            }
                        }

                        if (-not $hasDriverUpdateLicense) {
                            Write-HydrationLog -Message "  Skipped: $policyName - Missing Windows Driver Update license" -Level Warning
                            $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Missing Windows Driver Update license (requires Windows E3/E5, M365 Business Premium, or equivalent)'
                            continue
                        }
                    }

                    # Check for Microsoft Defender for Endpoint license requirement (security baseline)
                    $baselineTemplateId = if ($policyContent.PSObject.Properties['templateReference'] -and $policyContent.templateReference) { [string]$policyContent.templateReference.templateId } else { '' }
                    if ($baselineTemplateId -like "${defenderBaselineTemplateBaseId}_*") {
                        if ($null -eq $hasDefenderLicense) {
                            Write-Verbose "Checking Microsoft Defender for Endpoint license..."
                            $hasDefenderLicense = Test-DefenderForEndpointLicense
                            if (-not $hasDefenderLicense) {
                                Write-HydrationLog -Message "The Microsoft Defender for Endpoint security baseline requires a Microsoft Defender for Endpoint license (Plan 1, Plan 2, or Defender for Business)" -Level Warning
                            }
                        }

                        if (-not $hasDefenderLicense) {
                            Write-HydrationLog -Message "  Skipped: $policyName - Missing Microsoft Defender for Endpoint license" -Level Warning
                            $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Missing Microsoft Defender for Endpoint license (requires Defender for Endpoint Plan 1 or Plan 2, Defender for Business, or a suite that includes one)'
                            continue
                        }
                    }

                    # Endpoint Privilege Management policies need an EPM, Intune Suite, or Microsoft 365 E5 license
                    if ($policyContent.templateReference -and $policyContent.templateReference.templateFamily -eq 'endpointSecurityEndpointPrivilegeManagement') {
                        if ($null -eq $hasEpmLicense) {
                            Write-Verbose "Checking Endpoint Privilege Management license..."
                            $hasEpmLicense = Test-EndpointPrivilegeManagementLicense
                            if (-not $hasEpmLicense) {
                                Write-HydrationLog -Message "Endpoint Privilege Management policies require the Endpoint Privilege Management add-on, Microsoft Intune Suite, or Microsoft 365 E5" -Level Warning
                            }
                        }

                        if (-not $hasEpmLicense) {
                            Write-HydrationLog -Message "  Skipped: $policyName - Missing Endpoint Privilege Management license" -Level Warning
                            $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Missing Endpoint Privilege Management license (requires the Endpoint Privilege Management add-on, Microsoft Intune Suite, or Microsoft 365 E5)'
                            continue
                        }
                    }

                    # Get display name with import prefix
                    $displayName = if ($policyContent.displayName) {
                        "$($script:ImportPrefix)$($policyContent.displayName)"
                    } else {
                        "$($script:ImportPrefix)$policyName"
                    }

                    # Check if policy exists using pre-fetched cache. Check both prefixed and
                    # legacy unprefixed names to avoid duplicates from older kit versions
                    # (prefixed only in strict prefix mode).
                    $legacyDisplayName = if ($policyContent.displayName) { $policyContent.displayName } else { $policyName }
                    $existingPolicy = $endpointPolicyCache[$typeEndpoint].ContainsKey($displayName) -or
                    ($script:StrictImportPrefix -ne $true -and $legacyDisplayName -and $endpointPolicyCache[$typeEndpoint].ContainsKey($legacyDisplayName))

                    if ($existingPolicy -and $ImportMode -eq 'SkipIfExists') {
                        Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                        $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Already exists'
                        continue
                    }

                    if ($failedCacheEndpoints.Contains($typeEndpoint)) {
                        $results += New-HydrationLookupFailedResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName"
                        continue
                    }

                    # Still there when TenantId is a domain. These settings need the GUID.
                    if ($jsonContent -match '%OrganizationId%') {
                        Write-HydrationLog -Message "  Skipped: $displayName - needs the tenant ID as a GUID" -Level Warning
                        $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Requires the tenant ID as a GUID to fill in %OrganizationId%'
                        continue
                    }

                    # Templates that need admin input (such as a target OS version and deadline) are not sent
                    $unfilledPlaceholders = @(Get-HydrationTemplatePlaceholder -PolicyContent $policyContent)
                    if ($unfilledPlaceholders.Count -gt 0) {
                        $placeholderList = $unfilledPlaceholders -join ', '
                        Write-HydrationLog -Message "  Skipped: $displayName - requires customization (unfilled placeholder: $placeholderList)" -Level Warning
                        $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status "Requires customization: unfilled placeholder(s): $placeholderList"
                        continue
                    }

                    # Prepare import body using canonical baseline payload builder
                    $importBody = ConvertTo-HydrationBaselinePayload -PolicyContent $policyContent -DisplayName $displayName -Endpoint $typeEndpoint

                    # Add to collection for batch creation
                    # Store body as JSON string to avoid PowerShell serialization issues with circular references
                    $policiesToCreate += @{
                        Name     = $displayName
                        Path     = $jsonFile.FullName
                        Type     = "$resultTypePrefix$osName/$folderName"
                        Url      = "/$typeEndpoint"
                        BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                    }
                } catch {
                    $errorMsg = Get-GraphErrorMessage -ErrorRecord $_
                    Write-HydrationLog -Message "  Failed to prepare: $policyName - $errorMsg" -Level Warning
                    $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Failed' -Status "Prepare error: $errorMsg"
                }
            }
            continue
        }

        # Determine API endpoint based on policy type folder name
        $endpoint = $endpointMap[$folderName]
        if (-not $endpoint) {
            Write-Warning "No endpoint mapping for folder: $osName/$folderName - skipping"
            foreach ($jsonFile in $jsonFiles) {
                $policyName = [System.IO.Path]::GetFileNameWithoutExtension($jsonFile.Name)
                $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status "No endpoint mapping for $folderName"
            }
            continue
        }

        # Pre-fetch existing policies for this endpoint to avoid repeated API calls (page through all results)
        $existingPolicies = New-HydrationNameTable
        $existingListFailed = $false
        try {
            Get-GraphPagedResults -Uri "beta/$endpoint" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    $policyDisplayName = if ($policy.displayName) { $policy.displayName } elseif ($policy.name) { $policy.name } else { $null }
                    if ($policyDisplayName -and -not $existingPolicies.ContainsKey($policyDisplayName)) {
                        $existingPolicies[$policyDisplayName] = $policy.id
                    }
                }
            }
        } catch {
            Write-Warning "Could not list existing policies from $endpoint`: $_"
            $existingListFailed = $true
        }

        foreach ($jsonFile in $jsonFiles) {
            $policyName = [System.IO.Path]::GetFileNameWithoutExtension($jsonFile.Name)

            try {
                # Read JSON content and replace %OrganizationId% placeholder with actual tenant ID
                $jsonContent = Get-Content -LiteralPath $jsonFile.FullName -Raw
                if ($jsonContent -match '%OrganizationId%' -and $TenantId -match '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
                    Write-Verbose "Replacing %OrganizationId% with tenant ID in $policyName"
                    $jsonContent = $jsonContent -replace '%OrganizationId%', $TenantId
                }
                $policyContent = $jsonContent | ConvertFrom-Json

                # Get display name from policy with import prefix
                $displayName = if ($policyContent.displayName) {
                    "$($script:ImportPrefix)$($policyContent.displayName)"
                } elseif ($policyContent.name) {
                    "$($script:ImportPrefix)$($policyContent.name)"
                } else {
                    "$($script:ImportPrefix)$policyName"
                }

                # Check if policy exists using cached list. Check both prefixed and
                # legacy unprefixed names to avoid duplicates from older kit versions
                # (prefixed only in strict prefix mode).
                $legacyDisplayName = if ($policyContent.displayName) {
                    $policyContent.displayName
                } elseif ($policyContent.name) {
                    $policyContent.name
                } else {
                    $policyName
                }
                $existingPolicy = $existingPolicies.ContainsKey($displayName) -or
                ($script:StrictImportPrefix -ne $true -and $legacyDisplayName -and $existingPolicies.ContainsKey($legacyDisplayName))

                if ($existingPolicy -and $ImportMode -eq 'SkipIfExists') {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Already exists'
                    continue
                }

                if ($existingListFailed) {
                    $results += New-HydrationLookupFailedResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName"
                    continue
                }

                # Still there when TenantId is a domain. These settings need the GUID.
                if ($jsonContent -match '%OrganizationId%') {
                    Write-HydrationLog -Message "  Skipped: $displayName - needs the tenant ID as a GUID" -Level Warning
                    $results += New-HydrationResult -Name $displayName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Skipped' -Status 'Requires the tenant ID as a GUID to fill in %OrganizationId%'
                    continue
                }

                # Clean up import properties that shouldn't be sent
                $importBody = ConvertTo-HydrationBaselinePayload `
                    -PolicyContent $policyContent `
                    -DisplayName $displayName `
                    -Endpoint $endpoint `
                    -PreserveRawStructure `
                    -AdditionalReadOnlyProperties @(
                        'supportsScopeTags', 'deviceManagementApplicabilityRuleOsEdition',
                        'deviceManagementApplicabilityRuleOsVersion',
                        'deviceManagementApplicabilityRuleDeviceMode',
                        'creationSource', 'settingCount', 'priorityMetaData'
                    )

                # Add to collection for batch creation
                # Store body as JSON string to avoid PowerShell serialization issues with circular references
                $policiesToCreate += @{
                    Name     = $displayName
                    Path     = $jsonFile.FullName
                    Type     = "$resultTypePrefix$osName/$folderName"
                    Url      = "/$endpoint"
                    BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                }
            } catch {
                $errorMsg = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed to prepare: $policyName - $errorMsg" -Level Warning
                $results += New-HydrationResult -Name $policyName -Path $jsonFile.FullName -Type "$resultTypePrefix$osName/$folderName" -Action 'Failed' -Status "Prepare error: $errorMsg"
            }
        }
    }

    # Batch create all collected policies using centralized helper
    if ($policiesToCreate.Count -gt 0) {
        if ($shouldImport) {
            $logParams = @{
                Message = "Prepared $($policiesToCreate.Count) $TemplateSetName payloads. Starting batch import..."
                Level   = 'Info'
            }
            Write-HydrationLog @logParams
            $results += Invoke-GraphBatchOperation -Items $policiesToCreate -Operation 'POST' -ResultType $policyResultType
        } else {
            $logParams = @{
                Message = "Prepared $($policiesToCreate.Count) $TemplateSetName payloads. Reporting WhatIf results..."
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
