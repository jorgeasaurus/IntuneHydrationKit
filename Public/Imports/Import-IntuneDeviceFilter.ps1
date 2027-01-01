function Import-IntuneDeviceFilter {
    <#
    .SYNOPSIS
        Creates device filters for Intune from templates
    .DESCRIPTION
        Reads JSON templates from Templates/Filters and creates device filters via Graph API.
        Filters can be used to target or exclude devices from policy assignments.
    .PARAMETER TemplatePath
        Path to the filter template directory (defaults to Templates/Filters)
    .PARAMETER RemoveExisting
        If specified, removes existing filters created by this kit instead of creating new ones
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, macOS, iOS, Android, All.
        Defaults to 'All' which imports all filter templates regardless of platform.
        Note: Linux device filters are not currently supported by Intune.
    .EXAMPLE
        Import-IntuneDeviceFilter
    .EXAMPLE
        Import-IntuneDeviceFilter -TemplatePath ./MyFilters
    .EXAMPLE
        Import-IntuneDeviceFilter -Platform Windows,macOS
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    function Get-PrefixedFilterName {
        param([Parameter(Mandatory)][string]$DisplayName)
        if ($DisplayName.StartsWith($script:ImportPrefix)) { return $DisplayName }
        return "$($script:ImportPrefix)$DisplayName"
    }

    function Test-FilterTemplateValid {
        param(
            [Parameter(Mandatory)][object]$Filter,
            [Parameter(Mandatory)][string]$TemplateFilePath
        )

        if (-not $Filter.displayName) { Write-Warning "Filter missing displayName in: $TemplateFilePath"; return $false }
        if (-not $Filter.platform) { Write-Warning "Filter '$($Filter.displayName)' missing platform in: $TemplateFilePath"; return $false }
        if (-not $Filter.rule) { Write-Warning "Filter '$($Filter.displayName)' missing rule in: $TemplateFilePath"; return $false }
        return $true
    }

    function Add-FilterEntryFromTemplate {
        param(
            [Parameter(Mandatory)][object]$Filter,
            [Parameter(Mandatory)][string]$TemplateFilePath,
            [Parameter(Mandatory)][pscustomobject]$ExistingState,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$PlanResults,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[hashtable]]$ToCreate
        )

        if (-not (Test-FilterTemplateValid -Filter $Filter -TemplateFilePath $TemplateFilePath)) { return }

        $prefixedName = Get-PrefixedFilterName -DisplayName ([string]$Filter.displayName)
        $match = Select-HydrationPrefetchedMatch -ExistingMap $ExistingState.Lookup -PrefixedName $prefixedName -LegacyNames @([string]$Filter.displayName) -RequireTagged

        # exhaustive: LookupResult
        switch ($match.Kind) {
            'Found' {
                Write-HydrationLog -Message "  Skipped: $($match.DisplayName)" -Level Info
                $PlanResults.Add((New-HydrationResult -Name $match.DisplayName -TemplatePath $TemplateFilePath -Id $match.Id -Platform $Filter.platform -Type 'DeviceFilter' -Action 'Skipped' -Status 'Already exists'))
                return
            }
            'NotFound' { }
            'Failed' { }
            default { throw "Unsupported LookupResult kind: '$($match.Kind)'." }
        }

        if ($ExistingState.FailedEndpoints.Count -gt 0) {
            $PlanResults.Add((New-HydrationLookupFailedResult -Name $prefixedName -Path $TemplateFilePath -Type 'DeviceFilter'))
            return
        }

        $ToCreate.Add(@{ Filter = $Filter; Name = $prefixedName; TemplatePath = $TemplateFilePath })
    }

    function Resolve-FilterCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][pscustomobject]$ExistingState
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $toCreate = [System.Collections.Generic.List[hashtable]]::new()

        foreach ($templateFile in $TemplateFiles) {
            try {
                $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                if (-not $template.filters) {
                    Write-Warning "Template missing 'filters' array: $($templateFile.FullName)"
                    $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'DeviceFilter' -Action 'Failed' -Status "Missing 'filters' array"))
                    continue
                }

                foreach ($filter in $template.filters) {
                    Add-FilterEntryFromTemplate -Filter $filter -TemplateFilePath $templateFile.FullName -ExistingState $ExistingState -PlanResults $planResults -ToCreate $toCreate
                }
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed to parse: $($templateFile.Name) - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'DeviceFilter' -Action 'Failed' -Status "Parse error: $errMessage"))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); ItemsToCreate = @($toCreate) }
    }

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'Filters'
    }
    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Filter template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -Recurse -ResourceType 'filter template'
    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No filter templates found in: $TemplatePath"
        return @()
    }

    $endpoint = 'beta/deviceManagement/assignmentFilters'
    $existing = Get-HydrationExistingResourceMap -ResourceLabel 'filters' -Endpoints @(
        @{ Uri = "$endpoint`?`$select=id,displayName,description"; Endpoint = $endpoint; MarkerField = 'description' }
    )

    $results = @()

    if ($RemoveExisting) {
        if ($existing.FailedEndpoints.Count -gt 0) {
            $results += New-HydrationLookupFailedResult -Name 'Device filters' -Type 'DeviceFilter' -Delete -ErrorRecord $existing.FailedErrors[$endpoint]
        }

        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles -ArrayProperty 'filters'
        $deletePlan = Resolve-HydrationDeleteList -Items $existing.Items -KnownTemplateNames $knownTemplateNames -ResultType 'DeviceFilter' -DefaultEndpoint $endpoint
        $results += $deletePlan.FailedResults

        if ($deletePlan.Candidates.Count -eq 0) {
            Write-Verbose 'No device filters found to delete'
            return $results
        }

        $results += Invoke-HydrationDeleteCandidates -Candidates $deletePlan.Candidates -ResultType 'DeviceFilter' -Label 'device filter(s)' -WhatIf:$WhatIfPreference
        return $results
    }

    $plan = Resolve-FilterCreatePlan -TemplateFiles $templateFiles -ExistingState $existing
    $results += $plan.Results
    $filtersToCreate = $plan.ItemsToCreate

    if (-not $PSCmdlet.ShouldProcess("$($filtersToCreate.Count) device filter(s)", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($entry in $filtersToCreate) {
                Write-HydrationLog -Message "  WouldCreate: $($entry.Name)" -Level Info
                $results += New-HydrationResult -Name $entry.Name -TemplatePath $entry.TemplatePath -Platform $entry.Filter.platform -Type 'DeviceFilter' -Action 'WouldCreate' -Status 'DryRun'
            }
        }
        return $results
    }

    if ($filtersToCreate.Count -gt 0) {
        $batchItems = @(foreach ($entry in $filtersToCreate) {
                $filterBody = @{
                    displayName   = $entry.Name
                    description   = New-HydrationDescription -ExistingText $entry.Filter.description
                    platform      = $entry.Filter.platform
                    rule          = $entry.Filter.rule
                    roleScopeTags = @('0')
                }
                @{
                    Name         = $entry.Name
                    Platform     = $entry.Filter.platform
                    TemplatePath = $entry.TemplatePath
                    BodyJson     = ($filterBody | ConvertTo-Json -Depth 10 -Compress)
                }
            })
        $results += Invoke-GraphBatchOperation -Items $batchItems -Operation 'POST' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter'
    }

    return $results
}
