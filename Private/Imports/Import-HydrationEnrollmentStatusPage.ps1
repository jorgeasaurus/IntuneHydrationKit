function Import-HydrationEnrollmentStatusPage {
    <#
    .SYNOPSIS
        Creates an Enrollment Status Page configuration from a template.
    .DESCRIPTION
        Skips creation when any ESP with a matching prefixed or legacy name exists.
    .PARAMETER Template
        Parsed enrollment template object.
    .PARAMETER ProfileName
        Prefixed profile display name.
    .PARAMETER TemplateBaseName
        Legacy unprefixed template name.
    .PARAMETER TemplateFile
        Full path of the template file, recorded on each result as TemplatePath.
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
        [string]$TemplateFile
    )

    try {
        # Check if ESP exists - check both prefixed and unprefixed names (backward compat);
        # strict prefix mode queries the prefixed name only
        $safeEspName = $ProfileName -replace "'", "''"
        $espFilter = "displayName eq '$safeEspName'"
        if ($script:StrictImportPrefix -ne $true -and -not [string]::IsNullOrWhiteSpace($TemplateBaseName) -and $TemplateBaseName -ne $ProfileName) {
            $safeOrigEspName = $TemplateBaseName -replace "'", "''"
            $espFilter += " or displayName eq '$safeOrigEspName'"
        }
        $encodedEspFilter = [System.Uri]::EscapeDataString($espFilter)
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $existingESP = Invoke-MgGraphRequest -Method GET -Uri "beta/deviceManagement/deviceEnrollmentConfigurations?`$filter=$encodedEspFilter" -ErrorAction Stop

        $espCandidates = @($existingESP.value | Where-Object { $_.'@odata.type' -eq '#microsoft.graph.windows10EnrollmentCompletionPageConfiguration' })
        $existingMatch = Select-HydrationExistingMatch -Candidates $espCandidates -Name $ProfileName -LegacyName $TemplateBaseName -PreferTagged
        $espId = $existingMatch.id

        if ($espId) {
            # Verify the ESP still exists (handles eventual consistency after deletes)
            if (-not (Test-GraphResourceExists -Uri "beta/deviceManagement/deviceEnrollmentConfigurations/$espId")) {
                Write-Verbose "ESP '$ProfileName' (ID: $espId) no longer exists - proceeding to create"
                $espId = $null
            }
        }

        if ($espId) {
            Write-HydrationLog -Message "  Skipped: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'EnrollmentStatusPage' -Id $espId -Action 'Skipped' -Status 'Already exists'
        }

        if (-not $PSCmdlet.ShouldProcess($ProfileName, "Create Enrollment Status Page profile")) {
            Write-HydrationLog -Message "  WouldCreate: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'EnrollmentStatusPage' -Action 'WouldCreate' -Status 'DryRun'
        }

        $espDescriptionText = New-HydrationDescription -ExistingText $Template.description
        $espBody = @{
            "@odata.type"                           = "#microsoft.graph.windows10EnrollmentCompletionPageConfiguration"
            displayName                             = $ProfileName
            description                             = $espDescriptionText
            showInstallationProgress                = $Template.showInstallationProgress
            blockDeviceSetupRetryByUser             = $Template.blockDeviceSetupRetryByUser
            allowDeviceResetOnInstallFailure        = $Template.allowDeviceResetOnInstallFailure
            allowLogCollectionOnInstallFailure      = $Template.allowLogCollectionOnInstallFailure
            customErrorMessage                      = $Template.customErrorMessage
            installProgressTimeoutInMinutes         = $Template.installProgressTimeoutInMinutes
            allowDeviceUseOnInstallFailure          = $Template.allowDeviceUseOnInstallFailure
            trackInstallProgressForAutopilotOnly    = $Template.trackInstallProgressForAutopilotOnly
            disableUserStatusTrackingAfterFirstUser = $Template.disableUserStatusTrackingAfterFirstUser
        }

        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $newESP = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/deviceEnrollmentConfigurations" -Body $espBody -ErrorAction Stop

        Write-HydrationLog -Message "  Created: $ProfileName" -Level Info
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'EnrollmentStatusPage' -Id $newESP.id -Action 'Created' -Status 'Success'
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errMessage = $errorDetail.Message
        Write-HydrationLog -Message "  Failed: $ProfileName - $errMessage" -Level Warning
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'EnrollmentStatusPage' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
    }
}
