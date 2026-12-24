function Import-HydrationAutopilotProfile {
    <#
    .SYNOPSIS
        Creates a Windows Autopilot deployment profile from a template.
    .DESCRIPTION
        Skips creation when any profile with a matching prefixed or legacy name
        exists. Retries with safe defaults when the tenant lacks licensing for
        pre-provisioning or hardware hash extraction. Fails before the request,
        also in a dry run, when the profile name or description has a hyphen,
        because Graph rejects it with 400.
    .PARAMETER Template
        Parsed enrollment template object.
    .PARAMETER ProfileName
        Prefixed profile display name.
    .PARAMETER TemplateBaseName
        Legacy unprefixed template name.
    .PARAMETER TemplateFile
        Full path of the template file, recorded on each result as TemplatePath.
    .PARAMETER DeviceNameTemplate
        Optional device naming template override.
    .OUTPUTS
        Hydration result objects.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [psobject]$Template,

        [Parameter(Mandatory)]
        [string]$ProfileName,

        [Parameter()]
        [string]$TemplateBaseName,

        [Parameter()]
        [string]$TemplateFile,

        [Parameter()]
        [string]$DeviceNameTemplate
    )

    try {
        # Check if profile exists - check both prefixed and unprefixed names (backward compat with pre-prefix profiles);
        # strict prefix mode queries the prefixed name only
        $safeProfileName = $ProfileName -replace "'", "''"
        $filter = "displayName eq '$safeProfileName'"
        if ($script:StrictImportPrefix -ne $true -and -not [string]::IsNullOrWhiteSpace($TemplateBaseName) -and $TemplateBaseName -ne $ProfileName) {
            $safeOriginalName = $TemplateBaseName -replace "'", "''"
            $filter += " or displayName eq '$safeOriginalName'"
        }
        $encodedFilter = [System.Uri]::EscapeDataString($filter)
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $existingProfiles = Invoke-MgGraphRequest -Method GET -Uri "beta/deviceManagement/windowsAutopilotDeploymentProfiles?`$filter=$encodedFilter" -ErrorAction Stop

        $existingMatch = Select-HydrationExistingMatch -Candidates $existingProfiles.value -Name $ProfileName -LegacyName $TemplateBaseName -PreferTagged
        $existingProfileId = $existingMatch.id

        if ($existingProfileId) {
            # Verify the profile still exists (handles eventual consistency after deletes)
            if (-not (Test-GraphResourceExists -Uri "beta/deviceManagement/windowsAutopilotDeploymentProfiles/$existingProfileId")) {
                Write-Verbose "Autopilot profile '$ProfileName' (ID: $existingProfileId) no longer exists - proceeding to create"
                $existingProfileId = $null
            }
        }

        if ($existingProfileId) {
            Write-HydrationLog -Message "  Skipped: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDeploymentProfile' -Id $existingProfileId -Action 'Skipped' -Status 'Already exists'
        }

        # Graph answers 400 BadRequest to an Autopilot deployment profile with a hyphen (-) anywhere in
        # its displayName or description, so the hydration tag is joined with a space and a name or
        # description with a hyphen fails here, before the dry-run result and the POST.
        $profileDescription = New-HydrationDescription -ExistingText $Template.description -Separator ' '
        foreach ($field in @{ displayName = $ProfileName; description = $profileDescription }.GetEnumerator()) {
            if ($field.Value -like '*-*') {
                throw "Autopilot deployment profile $($field.Key) '$($field.Value)' contains a hyphen (-). Graph rejects it with 400 BadRequest. Remove the hyphen from the import prefix or the template."
            }
        }

        if (-not $PSCmdlet.ShouldProcess($ProfileName, "Create Autopilot deployment profile")) {
            Write-HydrationLog -Message "  WouldCreate: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDeploymentProfile' -Action 'WouldCreate' -Status 'DryRun'
        }

        # Apply custom device name template if provided
        $deviceName = if ($DeviceNameTemplate) { $DeviceNameTemplate } else { $Template.deviceNameTemplate }

        # Build profile body matching the exact format the Graph API accepts
        # (verified against Intune console's working POST payload)
        $profileBody = @{
            "@odata.type"                          = "#microsoft.graph.azureADWindowsAutopilotDeploymentProfile"
            displayName                            = $ProfileName
            description                            = $profileDescription
            deviceNameTemplate                     = $deviceName
            locale                                 = $Template.locale
            preprovisioningAllowed                 = [bool]$Template.preprovisioningAllowed
            deviceType                             = $Template.deviceType
            hardwareHashExtractionEnabled          = [bool]$Template.hardwareHashExtractionEnabled
            roleScopeTagIds                        = @()
            hybridAzureADJoinSkipConnectivityCheck = [bool]$Template.hybridAzureADJoinSkipConnectivityCheck
            outOfBoxExperienceSetting              = @{
                deviceUsageType              = $Template.outOfBoxExperienceSetting.deviceUsageType
                escapeLinkHidden             = [bool]$Template.outOfBoxExperienceSetting.escapeLinkHidden
                privacySettingsHidden        = [bool]$Template.outOfBoxExperienceSetting.privacySettingsHidden
                eulaHidden                   = [bool]$Template.outOfBoxExperienceSetting.eulaHidden
                userType                     = $Template.outOfBoxExperienceSetting.userType
                keyboardSelectionPageSkipped = [bool]$Template.outOfBoxExperienceSetting.keyboardSelectionPageSkipped
            }
        }

        # Serialize to JSON to avoid Invoke-MgGraphRequest internal serialization issues
        $profileJson = $profileBody | ConvertTo-Json -Depth 10 -Compress
        Write-Verbose "Autopilot profile body: $profileJson"

        $newProfile = $null
        $firstError = $null
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $newProfile = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/windowsAutopilotDeploymentProfiles" -Body $profileJson -ContentType 'application/json' -ErrorAction Stop
        } catch {
            $firstError = $_
            $retryStatusCode = Get-GraphStatusCode -ErrorRecord (Resolve-GraphErrorRecord -ErrorRecord $_)
            $strategyErrMsg = Get-GraphErrorMessage -ErrorRecord $_
            Write-Verbose "Autopilot profile '$ProfileName' failed: $strategyErrMsg"

            if ($retryStatusCode -eq 400) {
                # Retry with safe defaults for properties that require specific licensing
                $profileBody.preprovisioningAllowed = $false
                $profileBody.hardwareHashExtractionEnabled = $false
                $retryJson = $profileBody | ConvertTo-Json -Depth 10 -Compress
                Write-Verbose "Autopilot profile retry body (safe defaults): $retryJson"

                try {
                    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                        $null = Update-HydrationGraphTokenIfNeeded
                    }
                    $newProfile = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/windowsAutopilotDeploymentProfiles" -Body $retryJson -ContentType 'application/json' -ErrorAction Stop
                    $firstError = $null
                    Write-Verbose "Autopilot profile '$ProfileName' succeeded with safe defaults"
                } catch {
                    Write-Verbose "Autopilot profile '$ProfileName' also failed on retry: $(Get-GraphErrorMessage -ErrorRecord $_)"
                }
            }
        }

        if ($firstError) { throw $firstError }

        Write-HydrationLog -Message "  Created: $ProfileName" -Level Info
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDeploymentProfile' -Id $newProfile.id -Action 'Created' -Status 'Success'
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errMessage = $errorDetail.Message
        Write-HydrationLog -Message "  Failed: $ProfileName - $errMessage" -Level Warning
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDeploymentProfile' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
    }
}
