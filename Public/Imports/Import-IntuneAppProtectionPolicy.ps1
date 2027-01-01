function Import-IntuneAppProtectionPolicy {
    <#
    .SYNOPSIS
        Imports app protection (MAM) policies from templates
    .DESCRIPTION
        Reads app protection templates and upserts Android/iOS managed app protection policies via Graph.
    .PARAMETER TemplatePath
        Path to the app protection template directory (defaults to Templates/AppProtection)
    .PARAMETER Platform
        Filter templates by platform. Valid values: iOS, Android, All.
        Defaults to 'All' which imports all app protection templates regardless of platform.
        Note: App protection policies only apply to iOS and Android platforms.
    .EXAMPLE
        Import-IntuneAppProtectionPolicy
    .EXAMPLE
        Import-IntuneAppProtectionPolicy -Platform iOS
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('iOS', 'Android', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    function Invoke-AppProtectionBatchByEndpoint {
        param(
            [Parameter(Mandatory)][object[]]$Items,
            [Parameter(Mandatory)][ValidateSet('POST', 'DELETE')][string]$Operation
        )

        $byEndpoint = [ordered]@{}
        foreach ($item in $Items) {
            $relativePath = $item.Endpoint -replace '^beta/', ''
            if (-not $byEndpoint.Contains($relativePath)) { $byEndpoint[$relativePath] = @() }
            $byEndpoint[$relativePath] += $item
        }

        $batchResults = @()
        foreach ($relativePath in $byEndpoint.Keys) {
            $batchResults += Invoke-GraphBatchOperation -Items $byEndpoint[$relativePath] -Operation $Operation -BaseUrl "/$relativePath" -ResultType 'AppProtection'
        }
        return $batchResults
    }

    function ConvertTo-AppProtectionBodyJson {
        param(
            [Parameter(Mandatory)][object]$Template,
            [Parameter(Mandatory)][string]$DisplayName
        )

        $importBody = Copy-DeepObject -InputObject $Template
        Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties @('assignments', 'targetedAppManagementLevels')
        $importBody.description = New-HydrationDescription -ExistingText $importBody.description
        if ($importBody.displayName) { $importBody.displayName = $DisplayName }
        if ($importBody.allowedAndroidDeviceManufacturers -eq '') { $null = $importBody.PSObject.Properties.Remove('allowedAndroidDeviceManufacturers') }
        if ($importBody.allowedIosDeviceModels -eq '') { $null = $importBody.PSObject.Properties.Remove('allowedIosDeviceModels') }
        return ($importBody | ConvertTo-Json -Depth 100 -Compress)
    }

    function Resolve-AppProtectionCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][hashtable]$TypeToEndpoint,
            [Parameter(Mandatory)][pscustomobject]$ExistingState
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $toCreate = [System.Collections.Generic.List[hashtable]]::new()

        foreach ($templateFile in $TemplateFiles) {
            try {
                $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                $displayName = "$($script:ImportPrefix)$($template.displayName)"
                $odataType = $template.'@odata.type'

                if (-not $template.displayName -or -not $odataType) {
                    Write-Warning "Template missing displayName or @odata.type: $($templateFile.FullName)"
                    $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'AppProtection' -Action 'Failed' -Status 'Missing displayName or @odata.type'))
                    continue
                }

                $endpoint = $TypeToEndpoint[$odataType]
                if (-not $endpoint) {
                    Write-Warning "Unsupported @odata.type '$odataType' in $($templateFile.FullName) - skipping"
                    $planResults.Add((New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'AppProtection' -Action 'Skipped' -Status "Unsupported @odata.type: $odataType"))
                    continue
                }

                $match = Select-HydrationPrefetchedMatch -ExistingMap $ExistingState.Lookup -PrefixedName $displayName -LegacyNames @([string]$template.displayName) -RequireTagged
                if ($match.Kind -eq 'Found') {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $planResults.Add((New-HydrationResult -Name $displayName -Id $match.Id -Path $templateFile.FullName -Type 'AppProtection' -Action 'Skipped' -Status 'Already exists'))
                    continue
                }

                if ($endpoint -in $ExistingState.FailedEndpoints) {
                    $planResults.Add((New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'AppProtection'))
                    continue
                }

                $toCreate.Add(@{
                        Name     = $displayName
                        Path     = $templateFile.FullName
                        Endpoint = $endpoint
                        BodyJson = (ConvertTo-AppProtectionBodyJson -Template $template -DisplayName $displayName)
                    })
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed: $($templateFile.Name) - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'AppProtection' -Action 'Failed' -Status $errMessage))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); ItemsToCreate = @($toCreate) }
    }

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'AppProtection'
    }
    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "App protection template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Suffix' -Recurse -ResourceType 'app protection template'
    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No app protection templates found in: $TemplatePath"
        return @()
    }

    $endpointInfo = @(Get-AppProtectionEndpointInfo -Platform $Platform)
    $typeToEndpoint = @{}
    foreach ($info in $endpointInfo) { $typeToEndpoint[$info.ODataType] = $info.Endpoint }

    # App protection policies don't support $select for description, so fetch full list items
    $prefetchEndpoints = @($endpointInfo | ForEach-Object { $_.Endpoint } | Select-Object -Unique | ForEach-Object {
            @{ Uri = $_; Endpoint = $_; MarkerField = 'description' }
        })
    $existing = Get-HydrationExistingResourceMap -Endpoints $prefetchEndpoints -ResourceLabel 'app protection policies'
    $results = @()

    if ($RemoveExisting) {
        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles
        foreach ($failedEndpoint in $existing.FailedEndpoints) {
            $results += New-HydrationLookupFailedResult -Name $failedEndpoint -Type 'AppProtection' -Delete -ErrorRecord $existing.FailedErrors[$failedEndpoint]
        }

        $deletePlan = Resolve-HydrationDeleteList -Items $existing.Items -KnownTemplateNames $knownTemplateNames -ResultType 'AppProtection'
        $results += $deletePlan.FailedResults

        if ($deletePlan.Candidates.Count -eq 0) {
            Write-Verbose 'No app protection policies found to delete'
            return $results
        }

        if (-not $PSCmdlet.ShouldProcess("$($deletePlan.Candidates.Count) app protection policy/policies", 'Delete')) {
            if ($WhatIfPreference) {
                foreach ($policy in $deletePlan.Candidates) {
                    $results += Add-HydrationDryRunResult -Action WouldDelete -Name $policy.Name -Type 'AppProtection'
                }
            }
            return $results
        }

        $results += Invoke-AppProtectionBatchByEndpoint -Items $deletePlan.Candidates -Operation 'DELETE'
        return $results
    }

    $plan = Resolve-AppProtectionCreatePlan -TemplateFiles $templateFiles -TypeToEndpoint $typeToEndpoint -ExistingState $existing
    $results += $plan.Results
    $policiesToCreate = $plan.ItemsToCreate

    if (-not $PSCmdlet.ShouldProcess("$($policiesToCreate.Count) app protection policy/policies", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($policy in $policiesToCreate) {
                $results += Add-HydrationDryRunResult -Action WouldCreate -Name $policy.Name -Path $policy.Path -Type 'AppProtection'
            }
        }
        return $results
    }

    if ($policiesToCreate.Count -gt 0) {
        $results += Invoke-AppProtectionBatchByEndpoint -Items $policiesToCreate -Operation 'POST'
    }

    return $results
}
