function Import-HydrationDevicePreparationPolicy {
    <#
    .SYNOPSIS
        Creates a Windows Autopilot Device Preparation policy from a template.
    .DESCRIPTION
        Creates the policy when absent and assigns the device preparation group
        to the User Driven policy. Reports Failed if group assignment fails, and
        repairs missing or invalid group assignments on subsequent runs for
        hydration-owned policies.
    .PARAMETER Template
        Parsed enrollment template object.
    .PARAMETER ProfileName
        Prefixed policy name.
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

    function Test-HasDictionaryOrObjectProperty {
        param(
            [object]$Target,
            [string]$PropertyName
        )

        if ($null -eq $Target) {
            return $false
        }
        if ($Target -is [System.Collections.IDictionary]) {
            return $Target.Contains($PropertyName)
        }
        return $null -ne $Target.PSObject.Properties[$PropertyName]
    }

    function Resolve-DevicePreparationTargetPayload {
        param([object]$Response)

        if ($null -eq $Response) {
            return $null
        }

        if ((Test-HasDictionaryOrObjectProperty -Target $Response -PropertyName 'value') -and $null -ne $Response.value) {
            return $Response.value
        }

        return $Response
    }

    function Test-HasValidDevicePreparationTarget {
        param(
            [Parameter(Mandatory)]
            [string]$PolicyId
        )

        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $targetResult = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/configurationPolicies('$PolicyId')/retrieveEnrollmentTimeDeviceMembershipTarget" -Body @{} -ErrorAction Stop
        $payload = Resolve-DevicePreparationTargetPayload -Response $targetResult
        if ($null -eq $payload) {
            return $false
        }

        if ($payload -is [System.Collections.IEnumerable] -and $payload -isnot [string] -and $payload -isnot [System.Collections.IDictionary]) {
            $items = @($payload)
            if (@($items | Where-Object { $_.validationSucceeded -eq $false }).Count -gt 0) {
                return $false
            }
            $validItems = @($items | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.targetId) -and $_.validationSucceeded -ne $false })
            return $validItems.Count -gt 0
        }

        if ((Test-HasDictionaryOrObjectProperty -Target $payload -PropertyName 'validationSucceeded') -and $payload.validationSucceeded -eq $false) {
            return $false
        }

        $statuses = @($payload.enrollmentTimeDeviceMembershipTargetValidationStatuses | Where-Object { $null -ne $_ })
        if ($statuses.Count -gt 0) {
            $validStatuses = @($statuses | Where-Object {
                    -not [string]::IsNullOrWhiteSpace([string]$_.targetId) -and $_.validationSucceeded -ne $false
                })
            return $validStatuses.Count -gt 0
        }

        $targets = @($payload.enrollmentTimeDeviceMembershipTargets | Where-Object { $null -ne $_ })
        if ($targets.Count -gt 0) {
            $validTargets = @($targets | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_.targetId) })
            return $validTargets.Count -gt 0
        }

        return $false
    }

    function Find-DevicePreparationGroup {
        param(
            [Parameter(Mandatory)]
            [string]$GroupName
        )

        $safeGroupName = $GroupName -replace "'", "''"
        $encodedFilter = [System.Uri]::EscapeDataString("displayName eq '$safeGroupName'")
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $groupResponse = Invoke-MgGraphRequest -Method GET -Uri "v1.0/groups?`$filter=$encodedFilter" -ErrorAction Stop
        $prepGroups = @($groupResponse.value)
        if ($script:StrictImportPrefix -eq $true) {
            # Graph matches names without case; a strict run assigns only its own, exactly named group.
            $prepGroups = @($prepGroups | Where-Object { $_.displayName -ceq $GroupName })
        }
        return ($prepGroups | Select-Object -First 1)
    }

    function Set-DevicePreparationGroupTarget {
        param(
            [Parameter(Mandatory)]
            [string]$PolicyId,

            [Parameter(Mandatory)]
            [string]$GroupId,

            [Parameter(Mandatory)]
            [string]$GroupName
        )

        $targetBody = @{
            enrollmentTimeDeviceMembershipTargets = @(
                @{
                    targetType = 'staticSecurityGroup'
                    targetId   = $GroupId
                }
            )
        }

        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $setResponse = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/configurationPolicies('$PolicyId')/setEnrollmentTimeDeviceMembershipTarget" -Body $targetBody -ErrorAction Stop
        $payload = Resolve-DevicePreparationTargetPayload -Response $setResponse
        if ($null -ne $payload) {
            $hasValidationProp = Test-HasDictionaryOrObjectProperty -Target $payload -PropertyName 'validationSucceeded'
            $statuses = @($payload.enrollmentTimeDeviceMembershipTargetValidationStatuses | Where-Object { $null -ne $_ })
            $failedStatuses = @($statuses | Where-Object { $_.validationSucceeded -eq $false })
            if (($hasValidationProp -and $payload.validationSucceeded -eq $false) -or $failedStatuses.Count -gt 0) {
                $errorCodes = @($failedStatuses | ForEach-Object { [string]$_.targetValidationErrorCode } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                $detail = if ($errorCodes.Count -gt 0) { $errorCodes -join ', ' } else { 'target validation failed' }
                return @{
                    Success = $false
                    Reason  = "Group assignment validation failed for '$GroupName': $detail"
                }
            }
        }

        return @{ Success = $true }
    }

    try {
        # Check if policy exists - filter by technologies (name filter not supported)
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $existingPolicies = Invoke-MgGraphRequest -Method GET -Uri "beta/deviceManagement/configurationPolicies?`$filter=technologies eq 'enrollment'" -ErrorAction Stop

        $existingMatch = Select-HydrationExistingMatch -Candidates $existingPolicies.value -Name $ProfileName -LegacyName $TemplateBaseName -NameProperty 'name' -PreferTagged
        $existingPolicyId = $existingMatch.id

        if ($existingPolicyId) {
            # Verify the policy still exists (handles eventual consistency after deletes)
            if (-not (Test-GraphResourceExists -Uri "beta/deviceManagement/configurationPolicies/$existingPolicyId")) {
                Write-Verbose "Device preparation policy '$ProfileName' (ID: $existingPolicyId) no longer exists - proceeding to create"
                $existingPolicyId = $null
            }
        }

        $requiresGroupAssignment = $ProfileName -eq "$($script:ImportPrefix)Windows Autopilot device preparation - User Driven"
        $groupName = "$($script:ImportPrefix)Windows Autopilot device preparation"

        if ($existingPolicyId) {
            $isOwnedExisting = Test-HydrationKitObject -Description ([string]$existingMatch.description)
            if (-not $requiresGroupAssignment -or -not $isOwnedExisting) {
                Write-HydrationLog -Message "  Skipped: $ProfileName" -Level Info
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Skipped' -Status 'Already exists'
            }

            try {
                if (Test-HasValidDevicePreparationTarget -PolicyId $existingPolicyId) {
                    Write-HydrationLog -Message "  Skipped: $ProfileName" -Level Info
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Skipped' -Status 'Already exists'
                }
            } catch {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                $statusMessage = "Policy exists, but failed to verify device preparation group assignment: $($errorDetail.Message)"
                Write-HydrationLog -Message "  Failed: $ProfileName - $statusMessage" -Level Warning
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Failed' -Status $statusMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            }

            try {
                $prepGroup = Find-DevicePreparationGroup -GroupName $groupName
            } catch {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                $statusMessage = "Policy exists, but failed to look up device preparation group '$groupName': $($errorDetail.Message)"
                Write-HydrationLog -Message "  Failed: $ProfileName - $statusMessage" -Level Warning
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Failed' -Status $statusMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            }

            if (-not $prepGroup) {
                if ($WhatIfPreference) {
                    Write-HydrationLog -Message "  WouldUpdate: $ProfileName (assign group: $groupName)" -Level Info
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'WouldUpdate' -Status "Would assign group '$groupName'"
                }
                $statusMessage = "Policy exists, but device preparation group '$groupName' was not found for assignment"
                Write-HydrationLog -Message "  Failed: $ProfileName - $statusMessage" -Level Warning
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Failed' -Status $statusMessage
            }

            if (-not $PSCmdlet.ShouldProcess($ProfileName, "Assign device preparation group '$groupName'")) {
                if ($WhatIfPreference) {
                    Write-HydrationLog -Message "  WouldUpdate: $ProfileName (assign group: $groupName)" -Level Info
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'WouldUpdate' -Status "Would assign group '$groupName'"
                }
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Skipped' -Status 'Group assignment declined'
            }

            try {
                $assignResult = Set-DevicePreparationGroupTarget -PolicyId $existingPolicyId -GroupId $prepGroup.id -GroupName $groupName
                if (-not $assignResult.Success) {
                    $statusMessage = "Policy exists, but $($assignResult.Reason)"
                    Write-HydrationLog -Message "  Failed: $ProfileName - $statusMessage" -Level Warning
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Failed' -Status $statusMessage
                }
                Write-HydrationLog -Message "  Updated: $ProfileName (assigned group: $groupName)" -Level Info
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Updated' -Status "Assigned group: $groupName"
            } catch {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                $statusMessage = "Policy exists, but failed to assign group '$groupName': $($errorDetail.Message)"
                Write-HydrationLog -Message "  Failed: $ProfileName - $statusMessage" -Level Warning
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $existingPolicyId -Action 'Failed' -Status $statusMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            }
        }

        if (-not $PSCmdlet.ShouldProcess($ProfileName, "Create Autopilot device preparation policy")) {
            Write-HydrationLog -Message "  WouldCreate: $ProfileName" -Level Info
            return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Action 'WouldCreate' -Status 'DryRun'
        }

        $policyDescription = New-HydrationDescription -ExistingText $Template.description

        $policyBody = @{
            name              = $ProfileName
            description       = $policyDescription
            platforms         = $Template.platforms
            technologies      = $Template.technologies
            templateReference = $Template.templateReference
            settings          = if ($Template.settings) { $Template.settings } else { @() }
        } | ConvertTo-Json -Depth 20

        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $newPolicy = Invoke-MgGraphRequest -Method POST -Uri "beta/deviceManagement/configurationPolicies" -Body $policyBody -ErrorAction Stop

        Write-HydrationLog -Message "  Created: $ProfileName" -Level Info

        # For "Windows Autopilot device preparation - User Driven", assign the device preparation group
        if ($requiresGroupAssignment) {
            try {
                $prepGroup = Find-DevicePreparationGroup -GroupName $groupName
                if (-not $prepGroup) {
                    $statusMessage = "Policy created, but device preparation group '$groupName' was not found for assignment"
                    Write-HydrationLog -Message "    Failed to assign group: $statusMessage" -Level Warning
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $newPolicy.id -Action 'Failed' -Status $statusMessage
                }

                $assignResult = Set-DevicePreparationGroupTarget -PolicyId $newPolicy.id -GroupId $prepGroup.id -GroupName $groupName
                if (-not $assignResult.Success) {
                    $statusMessage = "Policy created, but $($assignResult.Reason)"
                    Write-HydrationLog -Message "    Failed to assign group: $statusMessage" -Level Warning
                    return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $newPolicy.id -Action 'Failed' -Status $statusMessage
                }

                Write-HydrationLog -Message "    Assigned group: $groupName" -Level Info
            } catch {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                $statusMessage = "Policy created, but failed to assign group '$groupName': $($errorDetail.Message)"
                Write-HydrationLog -Message "    Failed to assign group: $($errorDetail.Message)" -Level Warning
                return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $newPolicy.id -Action 'Failed' -Status $statusMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
            }
        }

        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Id $newPolicy.id -Action 'Created' -Status 'Success'
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errMessage = $errorDetail.Message
        Write-HydrationLog -Message "  Failed: $ProfileName - $errMessage" -Level Warning
        return New-HydrationResult -Name $ProfileName -TemplatePath $TemplateFile -Type 'AutopilotDevicePreparation' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
    }
}
