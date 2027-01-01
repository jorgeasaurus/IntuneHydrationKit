function Import-IntuneEnrollmentProfile {
    <#
    .SYNOPSIS
        Imports enrollment profiles
    .DESCRIPTION
        Creates Windows Autopilot deployment profiles, Enrollment Status Page configurations,
        Autopilot device preparation policies, and Apple Automated Device Enrollment (ADE/DEP)
        profiles for iOS/iPadOS and macOS when an Apple Business Manager enrollment token is
        configured.
    .PARAMETER TemplatePath
        Path to the enrollment template directory
    .PARAMETER DeviceNameTemplate
        Custom device naming template (default: %SERIAL%)
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, macOS, iOS, All.
        Defaults to 'All' which imports all enrollment profile templates regardless of platform.
        Note: Enrollment profiles are available for Windows (Autopilot, ESP, Device Preparation),
        macOS (ADE/DEP), and iOS/iPadOS (ADE/DEP).
    .EXAMPLE
        Import-IntuneEnrollmentProfile
    .EXAMPLE
        Import-IntuneEnrollmentProfile -Platform Windows
    .EXAMPLE
        Import-IntuneEnrollmentProfile -Platform macOS, iOS
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Declares SupportsShouldProcess to accept -WhatIf/-Confirm and delegates ShouldProcess checks to sub-importers and Invoke-HydrationDeleteCandidates.')]
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [string]$DeviceNameTemplate,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    # Use default template path if not specified
    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath "Enrollment"
    }

    if (-not (Test-Path -Path $TemplatePath)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Enrollment template directory not found: $TemplatePath"),
            'EnrollmentTemplateNotFound',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound,
            $TemplatePath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $results = @()
    $templateFiles = Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -ResourceType "enrollment"

    if ((-not $templateFiles -or $templateFiles.Count -eq 0) -and -not $RemoveExisting) {
        Write-Warning "No $Platform enrollment templates found."
        return @()
    }

    # Remove existing enrollment profiles if requested
    # SAFETY: Only delete profiles that have "Imported by Intune Hydration Kit" in description
    if ($RemoveExisting) {
        # Load template names to scope deletes to only profiles this kit would create
        $knownTemplateNames = if ($templateFiles -and $templateFiles.Count -gt 0) {
            Get-TemplateDisplayNames -TemplateFiles $templateFiles
        } else {
            [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        }
        $includeWindowsEnrollment = -not $Platform -or $Platform -contains 'All' -or $Platform -contains 'Windows'
        $includeMacOSEnrollment = -not $Platform -or $Platform -contains 'All' -or $Platform -contains 'macOS'
        $includeIOSEnrollment = -not $Platform -or $Platform -contains 'All' -or $Platform -contains 'iOS'
        $depDeleteScopes = [System.Collections.Generic.List[hashtable]]::new()

        if ($includeWindowsEnrollment -and $knownTemplateNames.Count -eq 0) {
            $statusMessage = 'No Windows enrollment templates found; enrollment profile delete skipped to avoid unscoped cleanup'
            Write-HydrationLog -Message "  Skipped: Windows enrollment profiles - $statusMessage" -Level Warning
            $results += New-HydrationResult -Name 'Windows enrollment profiles' -Type 'EnrollmentProfile' -Action 'Skipped' -Status $statusMessage
            $includeWindowsEnrollment = $false
        }

        if ($includeMacOSEnrollment) {
            $macOSTemplateFiles = @(Get-FilteredTemplates -Path $TemplatePath -Platform @('macOS') -FilterMode 'Prefix' -ResourceType "enrollment")
            $macOSKnownTemplateNames = if ($macOSTemplateFiles.Count -gt 0) {
                Get-TemplateDisplayNames -TemplateFiles $macOSTemplateFiles
            } else {
                [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            }

            if ($macOSKnownTemplateNames.Count -eq 0) {
                $statusMessage = 'No macOS enrollment templates found; DEP enrollment profile delete skipped to avoid unscoped cleanup'
                Write-HydrationLog -Message "  Skipped: macOS DEP enrollment profiles - $statusMessage" -Level Warning
                $results += New-HydrationResult -Name 'macOS DEP enrollment profiles' -Type 'MacOSDEPEnrollmentProfile' -Action 'Skipped' -Status $statusMessage
            } else {
                $depDeleteScopes.Add(@{
                        Platform           = 'macOS'
                        Type               = 'MacOSDEPEnrollmentProfile'
                        Label              = 'macOS DEP enrollment profiles'
                        ODataType          = '#microsoft.graph.depMacOSEnrollmentProfile'
                        KnownTemplateNames = $macOSKnownTemplateNames
                    })
            }
        }

        if ($includeIOSEnrollment) {
            $iOSTemplateFiles = @(Get-FilteredTemplates -Path $TemplatePath -Platform @('iOS') -FilterMode 'Prefix' -ResourceType "enrollment")
            $iOSKnownTemplateNames = if ($iOSTemplateFiles.Count -gt 0) {
                Get-TemplateDisplayNames -TemplateFiles $iOSTemplateFiles
            } else {
                [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            }

            if ($iOSKnownTemplateNames.Count -eq 0) {
                $statusMessage = 'No iOS enrollment templates found; DEP enrollment profile delete skipped to avoid unscoped cleanup'
                Write-HydrationLog -Message "  Skipped: iOS DEP enrollment profiles - $statusMessage" -Level Warning
                $results += New-HydrationResult -Name 'iOS DEP enrollment profiles' -Type 'IOSDEPEnrollmentProfile' -Action 'Skipped' -Status $statusMessage
            } else {
                $depDeleteScopes.Add(@{
                        Platform           = 'iOS'
                        Type               = 'IOSDEPEnrollmentProfile'
                        Label              = 'iOS DEP enrollment profiles'
                        ODataType          = '#microsoft.graph.depIOSEnrollmentProfile'
                        KnownTemplateNames = $iOSKnownTemplateNames
                    })
            }
        }

        if ($includeWindowsEnrollment) {
            # Canonical delete pipeline: enumerate -> marker/template-scoped decision -> batched DELETE
            $windowsDeleteTargets = @(
                @{ Endpoint = 'beta/deviceManagement/windowsAutopilotDeploymentProfiles'; Type = 'AutopilotDeploymentProfile'; Label = 'Autopilot profiles' },
                @{
                    Endpoint        = 'beta/deviceManagement/deviceEnrollmentConfigurations'
                    Type            = 'EnrollmentStatusPage'
                    Label           = 'ESP profiles'
                    CandidateFilter = {
                        param($candidate)
                        [string]$candidate.'@odata.type' -eq '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration'
                    }
                },
                @{ Endpoint = "beta/deviceManagement/configurationPolicies?`$filter=technologies eq 'enrollment'"; Type = 'AutopilotDevicePreparation'; Label = 'Autopilot Device Preparation policies' }
            )

            foreach ($target in $windowsDeleteTargets) {
                $listFailures = [System.Collections.Generic.List[object]]::new()
                $candidateParams = @{
                    Endpoint           = $target.Endpoint
                    KnownTemplateNames = $knownTemplateNames
                    ListFailures       = $listFailures
                }
                if ($target.CandidateFilter) {
                    $candidateParams.CandidateFilter = $target.CandidateFilter
                }

                $deleteCandidates = @(Get-HydrationDeleteCandidates @candidateParams)
                foreach ($failure in $listFailures) {
                    if ($failure.PSObject.Properties['IsVerificationFailure'] -and $failure.IsVerificationFailure) {
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $failure.ErrorRecord
                        $results += New-HydrationResult -Name $failure.Endpoint -Id $failure.Id -Type $target.Type -Action 'Failed' -Status $failure.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    } else {
                        $results += New-HydrationLookupFailedResult -Name $target.Label -Type $target.Type -Delete -ErrorRecord $failure.ErrorRecord
                    }
                }

                if ($deleteCandidates.Count -eq 0) {
                    Write-Verbose "No $($target.Label) found to delete"
                    continue
                }

                $results += Invoke-HydrationDeleteCandidates -Candidates $deleteCandidates -ResultType $target.Type -Label $target.Label
            }
        }

        if ($depDeleteScopes.Count -gt 0) {
            # Apple ADE/DEP profiles are nested under depOnboardingSettings/{token}/enrollmentProfiles.
            # Enumerate the token-scoped profiles once, then apply per-platform candidate/delete scopes.
            $depScopePrefix = if ($depDeleteScopes.Count -eq 1) { $depDeleteScopes[0].Platform } else { 'Apple' }
            $depLookupType = if ($depDeleteScopes.Count -eq 1) { $depDeleteScopes[0].Type } else { 'EnrollmentProfile' }
            try {
                $depTokens = Get-GraphPagedResults -Uri "beta/deviceManagement/depOnboardingSettings?`$select=id,displayName"
                $depProfileObjects = @()
                foreach ($depToken in $depTokens) {
                    try {
                        $depProfiles = Get-GraphPagedResults -Uri "beta/deviceManagement/depOnboardingSettings/$($depToken.id)/enrollmentProfiles"
                    } catch {
                        Write-HydrationLog -Message "Failed to list $depScopePrefix DEP enrollment profiles for DEP token '$($depToken.displayName)': $_" -Level Warning
                        $results += New-HydrationLookupFailedResult -Name "$depScopePrefix DEP enrollment profiles ($($depToken.displayName))" -Type $depLookupType -Delete -ErrorRecord $_
                        continue
                    }

                    foreach ($depProfile in $depProfiles) {
                        $depProfile | Add-Member -NotePropertyName FullObjectUri -NotePropertyValue "beta/deviceManagement/depOnboardingSettings/$($depToken.id)/enrollmentProfiles/$($depProfile.id)" -Force
                        $depProfile | Add-Member -NotePropertyName DeleteUrl -NotePropertyValue "/deviceManagement/depOnboardingSettings/$($depToken.id)/enrollmentProfiles/$($depProfile.id)" -Force
                        $depProfileObjects += $depProfile
                    }
                }

                foreach ($scope in $depDeleteScopes) {
                    $expectedODataType = $scope.ODataType
                    $depListFailures = [System.Collections.Generic.List[object]]::new()
                    $depDeleteCandidates = @(Get-HydrationDeleteCandidates `
                            -InputObject $depProfileObjects `
                            -KnownTemplateNames $scope.KnownTemplateNames `
                            -CandidateFilter ({
                                param($candidate)
                                [string]$candidate.'@odata.type' -eq $expectedODataType
                            }).GetNewClosure() `
                            -ListFailures $depListFailures)
                    foreach ($failure in $depListFailures) {
                        if ($failure.PSObject.Properties['IsVerificationFailure'] -and $failure.IsVerificationFailure) {
                            $errorDetail = Get-GraphErrorDetail -ErrorRecord $failure.ErrorRecord
                            $results += New-HydrationResult -Name $failure.Endpoint -Id $failure.Id -Type $scope.Type -Action 'Failed' -Status $failure.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                        } else {
                            $results += New-HydrationLookupFailedResult -Name $failure.Endpoint -Type $scope.Type -Delete -ErrorRecord $failure.ErrorRecord
                        }
                    }
                    $results += Invoke-HydrationDeleteCandidates -Candidates $depDeleteCandidates -ResultType $scope.Type -Label $scope.Label
                }
            } catch {
                Write-HydrationLog -Message "Failed to list DEP onboarding settings: $_" -Level Warning
                $results += New-HydrationLookupFailedResult -Name "$depScopePrefix DEP onboarding settings" -Type $depLookupType -Delete -ErrorRecord $_
            }
        }

        return $results
    }

    #region Discover and process all enrollment templates
    # Resolve the Apple Business Manager token once per run and reuse it for every ADE profile.
    $depTokenLookupComplete = $false
    $depTokens = @()
    $depTokenLookupError = $null

    foreach ($templateFile in $templateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -ErrorAction Stop |
                ConvertFrom-Json -ErrorAction Stop
        } catch {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("Failed to load or parse enrollment template file '$($templateFile.FullName)': $($_.Exception.Message)", $_.Exception),
                'TemplateParseError',
                [System.Management.Automation.ErrorCategory]::ParserError,
                $templateFile.FullName
            )
            $PSCmdlet.WriteError($errorRecord)
            Write-HydrationLog -Message "  Failed: $($templateFile.Name) - $($_.Exception.Message)" -Level Error
            $results += New-HydrationResult -Name $templateFile.Name -TemplatePath $templateFile.FullName -Type 'EnrollmentTemplate' -Action 'Failed' -Status $_.Exception.Message
            continue
        }
        # Some templates use displayName, others use name (configurationPolicies)
        $templateBaseName = if ($template.displayName) { $template.displayName } else { $template.name }
        $importPrefix = Get-HydrationImportPrefix
        $templateBaseName = [string]$templateBaseName
        $prefixComparison = if ($script:StrictImportPrefix -eq $true) {
            [System.StringComparison]::Ordinal
        } else {
            [System.StringComparison]::OrdinalIgnoreCase
        }
        $isPrefixedTemplateName = -not [string]::IsNullOrEmpty($importPrefix) -and
            $templateBaseName.StartsWith($importPrefix, $prefixComparison)
        $profileName = if ($isPrefixedTemplateName) {
            $templateBaseName
        } else {
            "$importPrefix$templateBaseName"
        }
        if ($isPrefixedTemplateName) {
            $templateBaseName = $templateBaseName.Substring($importPrefix.Length)
        }
        $odataType = $template.'@odata.type'
        if ($template.technologies -eq 'enrollment') { $odataType = '#microsoft.graph.deviceManagementConfigurationPolicy' }

        # Skip templates with empty or missing @odata.type
        if ([string]::IsNullOrWhiteSpace($odataType)) {
            Write-HydrationLog -Message "  Skipped: $($templateFile.Name) - Missing @odata.type" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -TemplatePath $templateFile.FullName -Type 'EnrollmentTemplate' -Action 'Skipped' -Status 'Missing @odata.type'
            continue
        }

        switch ($odataType) {
            '#microsoft.graph.azureADWindowsAutopilotDeploymentProfile' {
                $results += Import-HydrationAutopilotProfile -Template $template -ProfileName $profileName -TemplateBaseName $templateBaseName -TemplateFile $templateFile.FullName -DeviceNameTemplate $DeviceNameTemplate
            }

            '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration' {
                $results += Import-HydrationEnrollmentStatusPage -Template $template -ProfileName $profileName -TemplateBaseName $templateBaseName -TemplateFile $templateFile.FullName
            }

            { $_ -in @('#microsoft.graph.depMacOSEnrollmentProfile', '#microsoft.graph.depIOSEnrollmentProfile') } {
                if (-not $depTokenLookupComplete) {
                    try {
                        # Get-GraphPagedResults returns a comma-wrapped array; assign it directly so an
                        # empty token list stays empty instead of becoming a one-item nested array.
                        $depTokenResult = Get-GraphPagedResults -Uri "beta/deviceManagement/depOnboardingSettings"
                        $depTokens = @($depTokenResult | Where-Object { $null -ne $_ })
                    } catch {
                        $depTokenLookupError = $_
                    }
                    $depTokenLookupComplete = $true

                    if (-not $depTokenLookupError -and $depTokens.Count -eq 0) {
                        Write-HydrationLog -Message "  Skipped: Apple ADE enrollment profiles - No Apple Business Manager (DEP) token configured" -Level Warning
                    }
                }

                $isIOSProfile = $odataType -eq '#microsoft.graph.depIOSEnrollmentProfile'
                $depResultType = if ($isIOSProfile) { 'IOSDEPEnrollmentProfile' } else { 'MacOSDEPEnrollmentProfile' }

                if ($depTokenLookupError) {
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $depTokenLookupError
                    $errMessage = $errorDetail.Message
                    Write-HydrationLog -Message "  Failed: $profileName - $errMessage" -Level Warning
                    $results += New-HydrationResult -Name $profileName -TemplatePath $templateFile.FullName -Type $depResultType -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                } elseif ($depTokens.Count -eq 0) {
                    $results += New-HydrationResult -Name $profileName -TemplatePath $templateFile.FullName -Type $depResultType -Action 'Skipped' -Status 'No DEP token configured'
                } else {
                    $results += Import-HydrationDepEnrollmentProfile -Template $template -ProfileName $profileName -TemplateBaseName $templateBaseName -TemplateFile $templateFile.FullName -DepTokens $depTokens
                }
            }

            '#microsoft.graph.deviceManagementConfigurationPolicy' {
                $results += Import-HydrationDevicePreparationPolicy -Template $template -ProfileName $profileName -TemplateBaseName $templateBaseName -TemplateFile $templateFile.FullName
            }

            default {
                Write-HydrationLog -Message "  Skipped: $profileName - Unknown profile type: $odataType" -Level Warning
                $results += New-HydrationResult -Name $profileName -TemplatePath $templateFile.FullName -Type 'Unknown' -Action 'Skipped' -Status "Unknown @odata.type: $odataType"
            }
        }
    }
    #endregion

    return $results
}
