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

    function Get-DeleteEndpointRoute {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][hashtable]$TypeRouting
        )

        $endpointMap = [ordered]@{}
        foreach ($templateFile in $TemplateFiles) {
            try {
                $template = Get-Content -LiteralPath $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                $odataType = [string]$template.'@odata.type'
                if ($odataType -and $TypeRouting.ContainsKey($odataType)) {
                    $route = $TypeRouting[$odataType]
                    if (-not $endpointMap.Contains($route.Endpoint)) { $endpointMap[$route.Endpoint] = $route }
                }
            } catch {
                Write-Verbose "Could not inspect Windows update template '$($templateFile.Name)' during delete planning: $_"
            }
        }

        if ($endpointMap.Count -eq 0) {
            foreach ($route in $TypeRouting.Values) {
                if (-not $endpointMap.Contains($route.Endpoint)) { $endpointMap[$route.Endpoint] = $route }
            }
        }
        return $endpointMap
    }

    function Resolve-CachedAutopatchLicense {
        param(
            [Parameter(Mandatory)][hashtable]$LicenseCache,
            [Parameter()][switch]$WarnWhenMissing
        )

        if ($null -eq $LicenseCache.HasAutopatch) {
            Write-Verbose 'Checking Windows Autopatch license...'
            $LicenseCache.HasAutopatch = Test-WindowsAutopatchLicense
            if ($WarnWhenMissing -and -not $LicenseCache.HasAutopatch) {
                Write-HydrationLog -Message 'Windows feature and quality update policies require a Windows Autopatch entitlement (Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 Business Premium, or Microsoft 365 F3)' -Level Warning
            }
        }
        return [bool]$LicenseCache.HasAutopatch
    }

    function Get-EndpointDeleteCandidate {
        param(
            [Parameter(Mandatory)][string]$Endpoint,
            [Parameter(Mandatory)][hashtable]$Route,
            [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][System.Collections.Generic.HashSet[string]]$KnownTemplateNames,
            [Parameter(Mandatory)][hashtable]$LicenseCache
        )

        if ($Route.RequiresAutopatch -and -not (Resolve-CachedAutopatchLicense -LicenseCache $LicenseCache)) {
            Write-HydrationLog -Message "  Skipped delete lookup: $Endpoint - Missing Windows Autopatch license" -Level Info
            return [pscustomobject]@{ Candidates = @(); Results = @() }
        }

        $existing = Get-HydrationExistingResourceMap -ResourceLabel 'Windows update policies' -Endpoints @(
            @{ Uri = $Endpoint; Endpoint = $Endpoint; MarkerField = 'description' }
        )
        $stepResults = @()
        if ($existing.FailedEndpoints.Count -gt 0) {
            $stepResults += New-HydrationLookupFailedResult -Name $Endpoint -Type $Route.ResultType -Delete -ErrorRecord $existing.FailedErrors[$Endpoint]
        }

        $deletePlan = Resolve-HydrationDeleteList -Items $existing.Items -KnownTemplateNames $KnownTemplateNames -ResultType $Route.ResultType -DefaultEndpoint $Endpoint
        $stepResults += $deletePlan.FailedResults
        return [pscustomobject]@{ Candidates = $deletePlan.Candidates; Results = $stepResults }
    }

    function Invoke-WindowsUpdateDelete {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][hashtable]$TypeRouting
        )

        $deleteResults = @()
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $TemplateFiles
        $endpointMap = Get-DeleteEndpointRoute -TemplateFiles $TemplateFiles -TypeRouting $TypeRouting
        $licenseCache = @{ HasAutopatch = $null }
        $policiesByEndpoint = [ordered]@{}

        foreach ($endpoint in $endpointMap.Keys) {
            $route = $endpointMap[$endpoint]
            $endpointPlan = Get-EndpointDeleteCandidate -Endpoint $endpoint -Route $route -KnownTemplateNames $knownTemplateNames -LicenseCache $licenseCache
            $deleteResults += $endpointPlan.Results
            if ($endpointPlan.Candidates.Count -gt 0) {
                $relativePath = $endpoint -replace '^beta/', ''
                $policiesByEndpoint[$relativePath] = @{ ResultType = $route.ResultType; Items = $endpointPlan.Candidates }
            }
        }

        $totalPolicies = ($policiesByEndpoint.Values | ForEach-Object { $_.Items.Count } | Measure-Object -Sum).Sum
        if (-not $totalPolicies -or $totalPolicies -eq 0) {
            Write-Verbose 'No Windows update policies found to delete'
            return $deleteResults
        }

        if (-not $PSCmdlet.ShouldProcess("$totalPolicies Windows update policy/policies", 'Delete')) {
            foreach ($entry in $policiesByEndpoint.Values) {
                if (-not $WhatIfPreference) { break }
                foreach ($policy in $entry.Items) {
                    $deleteResults += Add-HydrationDryRunResult -Action WouldDelete -Name $policy.Name -Type $entry.ResultType
                }
            }
            return $deleteResults
        }

        foreach ($relativePath in $policiesByEndpoint.Keys) {
            $entry = $policiesByEndpoint[$relativePath]
            $deleteResults += Invoke-GraphBatchOperation -Items $entry.Items -Operation 'DELETE' -BaseUrl "/$relativePath" -ResultType $entry.ResultType
        }
        return $deleteResults
    }

    function Read-ParsedUpdateTemplate {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][hashtable]$TypeRouting
        )

        $stepResults = [System.Collections.Generic.List[object]]::new()
        $parsed = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($templateFile in $TemplateFiles) {
            try {
                $template = Get-Content -LiteralPath $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                $odataType = [string]$template.'@odata.type'
                if (-not $template.displayName -or -not $odataType) {
                    Write-Warning "Template missing displayName or @odata.type: $($templateFile.FullName)"
                    $stepResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Failed' -Status 'Missing displayName or @odata.type'))
                    continue
                }
                $displayName = "$($script:ImportPrefix)$($template.displayName)"
                if (-not $TypeRouting.ContainsKey($odataType)) {
                    Write-Warning "Unsupported @odata.type '$odataType' in $($templateFile.FullName) - skipping"
                    $stepResults.Add((New-HydrationResult -Name $displayName -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Skipped' -Status "Unsupported @odata.type: $odataType"))
                    continue
                }
                $parsed.Add(@{ File = $templateFile; Template = $template; DisplayName = $displayName; Route = $TypeRouting[$odataType] })
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed to parse: $($templateFile.Name) - $errMessage" -Level Warning
                $stepResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Platform 'Windows' -Type 'WindowsUpdatePolicy' -Action 'Failed' -Status "Parse error: $errMessage"))
            }
        }
        return [pscustomobject]@{ Results = @($stepResults); Parsed = @($parsed) }
    }

    function Resolve-EligibleUpdateTemplate {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][hashtable]$TypeRouting
        )

        $parsedState = Read-ParsedUpdateTemplate -TemplateFiles $TemplateFiles -TypeRouting $TypeRouting
        $stepResults = [System.Collections.Generic.List[object]]::new()
        foreach ($r in $parsedState.Results) { $stepResults.Add($r) }

        $licenseCache = @{ HasAutopatch = $null }
        $eligible = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($entry in $parsedState.Parsed) {
            if ($entry.Route.RequiresAutopatch -and -not (Resolve-CachedAutopatchLicense -LicenseCache $licenseCache -WarnWhenMissing)) {
                Write-HydrationLog -Message "  Skipped: $($entry.DisplayName) - Missing Windows Autopatch license" -Level Warning
                $stepResults.Add((New-HydrationResult -Name $entry.DisplayName -Path $entry.File.FullName -Platform 'Windows' -Type $entry.Route.ResultType -Action 'Skipped' -Status 'Missing Windows Autopatch license (requires Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 Business Premium, or Microsoft 365 F3)'))
                continue
            }
            $eligible.Add($entry)
        }
        return [pscustomobject]@{ Results = @($stepResults); Eligible = @($eligible) }
    }

    function Resolve-WindowsUpdateCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$EligibleTemplates,
            [Parameter(Mandatory)][pscustomobject]$ExistingState
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $toCreate = [System.Collections.Generic.List[hashtable]]::new()

        foreach ($entry in $EligibleTemplates) {
            $endpoint = $entry.Route.Endpoint
            try {
                $endpointMap = $ExistingState.LookupByEndpoint[$endpoint]
                $match = Select-HydrationPrefetchedMatch -ExistingMap $endpointMap -PrefixedName $entry.DisplayName -LegacyNames @([string]$entry.Template.displayName) -RequireTagged
                if ($match.Kind -eq 'Found') {
                    Write-HydrationLog -Message "  Skipped: $($entry.DisplayName)" -Level Info
                    $planResults.Add((New-HydrationResult -Name $entry.DisplayName -Id $match.Id -Path $entry.File.FullName -Platform 'Windows' -Type $entry.Route.ResultType -Action 'Skipped' -Status 'Already exists'))
                    continue
                }

                if ($endpoint -in $ExistingState.FailedEndpoints) {
                    $planResults.Add((New-HydrationLookupFailedResult -Name $entry.DisplayName -Path $entry.File.FullName -Type $entry.Route.ResultType))
                    continue
                }

                $importBody = ConvertTo-HydrationOrderedHashtable -InputObject (Copy-DeepObject -InputObject $entry.Template)
                Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties $entry.Route.ReadOnlyProperties
                $importBody['displayName'] = $entry.DisplayName
                $importBody['description'] = New-HydrationDescription -ExistingText ([string](Get-HydrationPropertyValue -InputObject $importBody -PropertyName 'description' -DefaultValue ''))
                $importBody['roleScopeTagIds'] = @('0')

                $toCreate.Add(@{
                        Name       = $entry.DisplayName
                        Path       = $entry.File.FullName
                        Platform   = 'Windows'
                        Endpoint   = $endpoint
                        ResultType = $entry.Route.ResultType
                        BodyJson   = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                    })
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed to prepare: $($entry.File.Name) - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $entry.File.Name -Path $entry.File.FullName -Platform 'Windows' -Type $entry.Route.ResultType -Action 'Failed' -Status "Prepare error: $errMessage"))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); ItemsToCreate = @($toCreate) }
    }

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
            ReadOnlyProperties = @('assignments', 'deployableContentDisplayName', 'endOfSupportDate')
        }
        '#microsoft.graph.windowsQualityUpdatePolicy'  = @{
            Endpoint           = 'beta/deviceManagement/windowsQualityUpdatePolicies'
            ResultType         = 'WindowsQualityUpdatePolicy'
            RequiresAutopatch  = $true
            ReadOnlyProperties = @('assignments')
        }
    }

    if ($RemoveExisting) {
        return Invoke-WindowsUpdateDelete -TemplateFiles $templateFiles -TypeRouting $typeRouting
    }

    $eligibility = Resolve-EligibleUpdateTemplate -TemplateFiles $templateFiles -TypeRouting $typeRouting
    $results = @($eligibility.Results)
    if ($eligibility.Eligible.Count -eq 0) { return $results }

    $prefetchEndpoints = @($eligibility.Eligible | ForEach-Object { $_.Route.Endpoint } | Select-Object -Unique | ForEach-Object {
            @{ Uri = $_; Endpoint = $_; MarkerField = 'description' }
        })
    $existing = Get-HydrationExistingResourceMap -Endpoints $prefetchEndpoints -ResourceLabel 'Windows update policies'

    $plan = Resolve-WindowsUpdateCreatePlan -EligibleTemplates $eligibility.Eligible -ExistingState $existing
    $results += $plan.Results
    $policiesToCreate = $plan.ItemsToCreate
    if ($policiesToCreate.Count -eq 0) { return $results }

    if (-not $PSCmdlet.ShouldProcess("$($policiesToCreate.Count) Windows update policy/policies", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($policy in $policiesToCreate) {
                $results += Add-HydrationDryRunResult -Action WouldCreate -Name $policy.Name -Path $policy.Path -Platform $policy.Platform -Type $policy.ResultType
            }
        }
        return $results
    }

    $batchByEndpoint = [ordered]@{}
    foreach ($policy in $policiesToCreate) {
        $relativePath = $policy.Endpoint -replace '^beta/', ''
        if (-not $batchByEndpoint.Contains($relativePath)) {
            $batchByEndpoint[$relativePath] = @{ ResultType = $policy.ResultType; Items = @() }
        }
        $batchByEndpoint[$relativePath].Items += @{
            Name = $policy.Name; Path = $policy.Path; Platform = $policy.Platform; Type = $policy.ResultType; BodyJson = $policy.BodyJson
        }
    }

    foreach ($relativePath in $batchByEndpoint.Keys) {
        $entry = $batchByEndpoint[$relativePath]
        $results += Invoke-GraphBatchOperation -Items $entry.Items -Operation 'POST' -BaseUrl "/$relativePath" -ResultType $entry.ResultType
    }

    return $results
}
