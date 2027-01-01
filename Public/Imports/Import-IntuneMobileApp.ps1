function Import-IntuneMobileApp {
    <#
    .SYNOPSIS
        Imports mobile apps from JSON templates
    .DESCRIPTION
        Reads JSON templates from Templates/MobileApps and creates mobile apps via Graph API.
    .PARAMETER TemplatePath
        Path to the mobile apps template directory (defaults to Templates/MobileApps)
    .PARAMETER RemoveExisting
        If specified, removes existing mobile apps that were created by Intune Hydration Kit
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, macOS, All.
        Defaults to 'All' which imports all mobile app templates regardless of platform.
        Note: Mobile app templates are organized by Windows and macOS directories.
    .PARAMETER TemplateId
        Optional mobile app template file names to include, without the .json extension.
    .EXAMPLE
        Import-IntuneMobileApp
    .EXAMPLE
        Import-IntuneMobileApp -RemoveExisting
    .EXAMPLE
        Import-IntuneMobileApp -Platform Windows
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [string[]]$TemplateId,

        [Parameter()]
        [switch]$RemoveExisting
    )

    function Select-MobileAppTemplatesById {
        param(
            [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Files,
            [Parameter()][string[]]$RequestedIds
        )

        if (-not $RequestedIds) { return [pscustomobject]@{ Files = @($Files); Display = $null } }

        $idSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $displayValues = [System.Collections.Generic.List[string]]::new()
        foreach ($rawId in @($RequestedIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
            $trimmed = ([string]$rawId).Trim()
            $displayValues.Add($trimmed)
            [void]$idSet.Add($trimmed)
            [void]$idSet.Add(($trimmed -replace '[^a-zA-Z0-9]', ''))
        }

        $filtered = if ($idSet.Count -gt 0) {
            @($Files | Where-Object { $idSet.Contains($_.BaseName) -or $idSet.Contains(($_.BaseName -replace '[^a-zA-Z0-9]', '')) })
        } else {
            @($Files)
        }
        return [pscustomobject]@{ Files = $filtered; Display = ($displayValues -join ', ') }
    }

    function Resolve-MobileAppCreatePlan {
        param(
            [Parameter(Mandatory)][object[]]$TemplateFiles,
            [Parameter(Mandatory)][pscustomobject]$ExistingState
        )

        $planResults = [System.Collections.Generic.List[object]]::new()
        $toCreate = [System.Collections.Generic.List[hashtable]]::new()
        $listFailed = $ExistingState.FailedEndpoints.Count -gt 0

        foreach ($templateFile in $TemplateFiles) {
            try {
                $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
                if (-not $template.displayName) {
                    Write-Warning "Template missing displayName: $($templateFile.FullName)"
                    $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'MobileApp' -Action 'Failed' -Status 'Missing displayName'))
                    continue
                }

                $originalName = [string]$template.displayName
                $displayName = Get-HydrationMobileAppDisplayName -DisplayName $originalName
                $matchedName = Get-HydrationMobileAppExistingMatch -ExistingApps $ExistingState.Lookup -DisplayName $originalName
                if ($matchedName) {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $planResults.Add((New-HydrationResult -Name $displayName -Id $ExistingState.Lookup[$matchedName].Id -Path $templateFile.FullName -Type 'MobileApp' -Action 'Skipped' -Status 'Already exists'))
                    continue
                }

                if ($listFailed) {
                    $planResults.Add((New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'MobileApp'))
                    continue
                }

                $importBody = ConvertTo-HydrationOrderedHashtable -InputObject (Copy-DeepObject -InputObject $template)
                Remove-ReadOnlyGraphProperties -InputObject $importBody
                if ($importBody.Contains('displayName') -and $importBody['displayName']) { $importBody['displayName'] = $displayName }
                $existingNotes = [string](Get-HydrationPropertyValue -InputObject $importBody -PropertyName 'notes' -DefaultValue '')
                $importBody['notes'] = New-HydrationDescription -ExistingText $existingNotes

                $toCreate.Add(@{
                        Name     = $displayName
                        Path     = $templateFile.FullName
                        BodyJson = ($importBody | ConvertTo-Json -Depth 100 -Compress)
                    })
            } catch {
                $errMessage = Get-GraphErrorMessage -ErrorRecord $_
                Write-HydrationLog -Message "  Failed: $($templateFile.Name) - $errMessage" -Level Warning
                $planResults.Add((New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'MobileApp' -Action 'Failed' -Status $errMessage))
            }
        }

        return [pscustomobject]@{ Results = @($planResults); ItemsToCreate = @($toCreate) }
    }

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'MobileApps'
    }
    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "MobileApps template directory not found: $TemplatePath"
        return @()
    }

    $rawTemplates = @(
        Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Directory' -Recurse -ResourceType 'mobile app template' |
            Where-Object { -not (Test-IsWinGetTemplateFile -TemplateFile $_) }
    )
    $selectedTemplates = Select-MobileAppTemplatesById -Files $rawTemplates -RequestedIds $TemplateId
    $templateFiles = $selectedTemplates.Files

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        if (-not [string]::IsNullOrWhiteSpace($selectedTemplates.Display)) {
            Write-Warning "No mobile app templates matched TemplateId value(s): $($selectedTemplates.Display)"
        } else {
            Write-Warning "No mobile app templates found in: $TemplatePath"
        }
        return @()
    }

    $endpoint = 'beta/deviceAppManagement/mobileApps'
    $existing = Get-HydrationExistingResourceMap -ResourceLabel 'mobile apps' -Endpoints @(
        @{ Uri = "$endpoint`?`$select=id,displayName,notes"; Endpoint = $endpoint; MarkerField = 'notes' }
    )

    $results = @()

    if ($RemoveExisting) {
        if ($existing.FailedEndpoints.Count -gt 0) {
            $results += New-HydrationLookupFailedResult -Name 'Mobile apps' -Type 'MobileApp' -Delete -ErrorRecord $existing.FailedErrors[$endpoint]
        }

        $knownTemplateNames = Get-MobileAppTemplateNameSet -TemplateFiles $templateFiles
        $deletePlan = Resolve-HydrationDeleteList -Items $existing.Items -KnownTemplateNames $knownTemplateNames -ResultType 'MobileApp' -Strategy 'notesMarker' -DefaultEndpoint $endpoint -MobileAppName
        $results += $deletePlan.FailedResults

        if ($deletePlan.Candidates.Count -eq 0) {
            Write-Verbose 'No mobile apps found to delete'
            return $results
        }

        $results += Invoke-HydrationDeleteCandidates -Candidates $deletePlan.Candidates -ResultType 'MobileApp' -Label 'mobile app(s)' -WhatIf:$WhatIfPreference
        return $results
    }

    $plan = Resolve-MobileAppCreatePlan -TemplateFiles $templateFiles -ExistingState $existing
    $results += $plan.Results
    $appsToCreate = $plan.ItemsToCreate

    if (-not $PSCmdlet.ShouldProcess("$($appsToCreate.Count) mobile app(s)", 'Create')) {
        if ($WhatIfPreference) {
            foreach ($app in $appsToCreate) {
                $results += Add-HydrationDryRunResult -Action WouldCreate -Name $app.Name -Path $app.Path -Type 'MobileApp'
            }
        }
        return $results
    }

    if ($appsToCreate.Count -gt 0) {
        $results += Invoke-GraphBatchOperation -Items $appsToCreate -Operation 'POST' -BaseUrl '/deviceAppManagement/mobileApps' -ResultType 'MobileApp'
    }

    return $results
}
