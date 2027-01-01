function Import-HydrationDepEnrollmentProfile {
    <#
    .SYNOPSIS
        Creates an Apple ADE (DEP) enrollment profile from a template.
    .DESCRIPTION
        Supports both macOS (#microsoft.graph.depMacOSEnrollmentProfile) and iOS/iPadOS
        (#microsoft.graph.depIOSEnrollmentProfile) Automated Device Enrollment templates.
        Resolves the Apple Business Manager enrollment token at runtime, skips creation when
        no token is configured, and skips when a matching prefixed or legacy profile already
        exists under any token.
    .PARAMETER Template
        Parsed enrollment template object.
    .PARAMETER ProfileName
        Prefixed profile display name.
    .PARAMETER TemplateBaseName
        Legacy unprefixed template name.
    .PARAMETER TemplateFile
        Full path of the template file, recorded on each result as TemplatePath.
    .PARAMETER DepTokens
        Apple Business Manager enrollment tokens already resolved for this run.
        When omitted, the helper looks up depOnboardingSettings itself.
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
        [AllowEmptyCollection()]
        [object[]]$DepTokens
    )

    $odataType = [string]$Template.'@odata.type'
    $isIOSProfile = $odataType -eq '#microsoft.graph.depIOSEnrollmentProfile'
    $resultType = if ($isIOSProfile) { 'IOSDEPEnrollmentProfile' } else { 'MacOSDEPEnrollmentProfile' }
    $platformLabel = if ($isIOSProfile) { 'iOS/iPadOS' } else { 'macOS' }

    try {
        if (-not $PSBoundParameters.ContainsKey('DepTokens')) {
            $depTokenResult = Get-GraphPagedResults -Uri "beta/deviceManagement/depOnboardingSettings"
            $DepTokens = @($depTokenResult | Where-Object { $null -ne $_ })
        } else {
            $DepTokens = @($DepTokens | Where-Object { $null -ne $_ })
        }

        if (-not $DepTokens -or $DepTokens.Count -eq 0) {
            Write-HydrationLog -Message "  Skipped: $ProfileName - No Apple Business Manager (DEP) token configured" -Level Warning
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type $resultType -Action 'Skipped' -Status 'No DEP token configured'
        }

        # Flatten profiles across all DEP tokens, then apply the canonical match policy
        $allDepProfiles = @(foreach ($depToken in $DepTokens) {
                Get-GraphPagedResults -Uri "beta/deviceManagement/depOnboardingSettings/$($depToken.id)/enrollmentProfiles" | ForEach-Object { $_ }
            })
        $candidateProfiles = if (-not [string]::IsNullOrWhiteSpace($odataType)) {
            @($allDepProfiles | Where-Object { -not $_.'@odata.type' -or [string]$_.'@odata.type' -eq $odataType })
        } else {
            $allDepProfiles
        }
        $existingMatch = Select-HydrationExistingMatch -Candidates $candidateProfiles -Name $ProfileName -LegacyName $TemplateBaseName -PreferTagged

        if ($existingMatch) {
            Write-HydrationLog -Message "  Skipped: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type $resultType -Id $existingMatch.id -Action 'Skipped' -Status 'Already exists'
        }

        if (-not $PSCmdlet.ShouldProcess($ProfileName, "Create $platformLabel DEP enrollment profile")) {
            Write-HydrationLog -Message "  WouldCreate: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type $resultType -Action 'WouldCreate' -Status 'DryRun'
        }

        # Clone template and apply prefix and hydration tag without mutating caller input
        $payload = Copy-DeepObject -InputObject $Template
        $descriptionText = New-HydrationDescription -ExistingText $payload.description
        if ($payload -is [System.Collections.IDictionary]) {
            $payload['displayName'] = $ProfileName
            $payload['description'] = $descriptionText
        } else {
            $payload | Add-Member -NotePropertyName 'displayName' -NotePropertyValue $ProfileName -Force
            $payload | Add-Member -NotePropertyName 'description' -NotePropertyValue $descriptionText -Force
        }

        $jsonBody = $payload | ConvertTo-Json -Depth 10

        # Create profile under the first DEP token
        $depTokenId = $DepTokens[0].id
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $newProfile = Invoke-HydrationGraphCreate -Uri "beta/deviceManagement/depOnboardingSettings/$depTokenId/enrollmentProfiles" -Body $jsonBody -ContentType "application/json" -OutputType PSObject -ErrorAction Stop

        Write-HydrationLog -Message "  Created: $ProfileName" -Level Info
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type $resultType -Id $newProfile.id -Action 'Created' -Status 'Success'
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errMessage = $errorDetail.Message
        Write-HydrationLog -Message "  Failed: $ProfileName - $errMessage" -Level Warning
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type $resultType -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
    }
}
