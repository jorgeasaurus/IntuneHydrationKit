function Import-IntuneNotificationTemplate {
    <#
    .SYNOPSIS
        Imports notification message templates from JSON templates
    .DESCRIPTION
        Reads templates from Templates/Notifications (including First Alert, Second Alert, and Final Alert compliance warning templates) and creates notificationMessageTemplates with localized messages.
    .PARAMETER TemplatePath
        Path to the notifications template directory (defaults to Templates/Notifications)
    .EXAMPLE
        Import-IntuneNotificationTemplate
    .NOTES
        Imported notification templates are not automatically attached to existing compliance policies.
        Attach them in the Microsoft Intune admin center under Devices > Compliance > [policy] > Properties > Actions for noncompliance > Edit by adding "Send email to end user" actions for each warning stage.
    .LINK
        https://learn.microsoft.com/en-us/intune/intune-service/protect/actions-for-noncompliance
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [switch]$RemoveExisting
    )

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath "Notifications"
    }

    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Notification template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-HydrationTemplates -Path $TemplatePath -Recurse -ResourceType "notification template"

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No notification templates found in: $TemplatePath"
        return @()
    }

    $results = @()

    # Prefetch existing templates for duplicate detection
    $existingTemplates = New-HydrationNameTable
    $existingTemplateList = [System.Collections.Generic.List[object]]::new()
    $seenTemplateIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $existingListFailed = $false
    $existingListError = $null
    try {
        $null = Get-GraphPagedResults -Uri "beta/deviceManagement/notificationMessageTemplates?`$select=id,displayName" -ProcessItems {
            param($items)
            foreach ($tmpl in $items) {
                if (-not $tmpl.displayName) {
                    continue
                }

                $templateId = [string]$tmpl.id
                if ([string]::IsNullOrWhiteSpace($templateId) -or $seenTemplateIds.Add($templateId)) {
                    $existingTemplateList.Add(@{
                            Name = $tmpl.displayName
                            Id   = $tmpl.id
                        })
                }

                if (-not $existingTemplates.ContainsKey($tmpl.displayName)) {
                    $existingTemplates[$tmpl.displayName] = @{
                        Id = $tmpl.id
                    }
                }
            }
        }
    } catch {
        Write-Warning "Could not retrieve existing notification templates: $_"
        $existingListFailed = $true
        $existingListError = $_
    }

    # Remove existing notification templates if requested
    # SAFETY: Only delete templates named with the import prefix plus a name from our template files.
    # The import writes no hydration marker, so a bare template name may be an admin's own object.
    if ($RemoveExisting) {
        if ($existingListFailed) {
            $results += New-HydrationLookupFailedResult -Name 'Notification templates' -Type 'NotificationTemplate' -Delete -ErrorRecord $existingListError
        }

        # Build list of template names from our JSON files for name-based matching
        $templateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles

        foreach ($templateInfo in $existingTemplateList) {
            $templateName = $templateInfo.Name

            $deleteDecision = Resolve-HydrationDeleteDecision -Name $templateName -KnownTemplateNames $templateNames -NameOnly
            if (-not $deleteDecision.IsMatch) {
                if ($deleteDecision.Reason -eq 'ImportPrefixMissing') {
                    Write-HydrationLog -Message "  Skipped: $templateName - not deleted because the $($deleteDecision.Message)" -Level Warning
                    $results += New-HydrationResult -Name $templateName -Id $templateInfo.Id -Type 'NotificationTemplate' -Action 'Skipped' -Status "Not deleted: $($deleteDecision.Message). Delete it by hand if the kit created it"
                }
                Write-Verbose "Skipping '$templateName' - $($deleteDecision.Message)"
                continue
            }

            if ($PSCmdlet.ShouldProcess($templateName, "Delete notification template")) {
                try {
                    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                        $null = Update-HydrationGraphTokenIfNeeded
                    }
                    $null = Invoke-MgGraphRequest -Method DELETE -Uri "beta/deviceManagement/notificationMessageTemplates/$($templateInfo.Id)" -ErrorAction Stop
                    Write-HydrationLog -Message "  Deleted: $templateName" -Level Info
                    $results += New-HydrationResult -Name $templateName -Type 'NotificationTemplate' -Action 'Deleted' -Status 'Success'
                } catch {
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                    if (Test-GraphResourceNotFound -ErrorRecord $_) {
                        Write-HydrationLog -Message "  Skipped: $templateName (already deleted)" -Level Info
                        $results += New-HydrationResult -Name $templateName -Type 'NotificationTemplate' -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                        continue
                    }
                    $errMessage = $errorDetail.Message
                    Write-HydrationLog -Message "  Failed: $templateName - $errMessage" -Level Warning
                    $results += New-HydrationResult -Name $templateName -Type 'NotificationTemplate' -Action 'Failed' -Status "Delete failed: $errMessage" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                }
            } else {
                Write-HydrationLog -Message "  WouldDelete: $templateName" -Level Info
                $results += New-HydrationResult -Name $templateName -Type 'NotificationTemplate' -Action 'WouldDelete' -Status 'DryRun'
            }
        }

        return $results
    }

    foreach ($templateFile in $templateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
            $displayName = "$($script:ImportPrefix)$($template.displayName)"

            if (-not $template.displayName) {
                Write-Warning "Template missing displayName: $($templateFile.FullName)"
                $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'Failed' -Status 'Missing displayName'
                continue
            }

            if ($existingTemplates.ContainsKey($displayName)) {
                # Notification templates lack a description field for hydration markers,
                # so verify the template still exists via targeted GET (handles eventual
                # consistency after recent deletes returning stale list data)
                $existId = $existingTemplates[$displayName].Id
                if (Test-GraphResourceExists -Uri "beta/deviceManagement/notificationMessageTemplates/$existId") {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'Skipped' -Status 'Already exists'
                    continue
                }
                Write-Verbose "Template '$displayName' (ID: $existId) no longer exists - proceeding to create"
            }

            # Check for legacy unprefixed template to prevent duplicates on upgrade (not in strict prefix mode)
            if ($script:StrictImportPrefix -ne $true -and $existingTemplates.ContainsKey($template.displayName)) {
                $existId = $existingTemplates[$template.displayName].Id
                if (Test-GraphResourceExists -Uri "beta/deviceManagement/notificationMessageTemplates/$existId") {
                    Write-HydrationLog -Message "  Skipped: $displayName (legacy match: '$($template.displayName)')" -Level Info
                    $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'Skipped' -Status 'Already exists (legacy name)'
                    continue
                }
                Write-Verbose "Legacy template '$($template.displayName)' (ID: $existId) no longer exists - proceeding to create"
            }

            if ($existingListFailed) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'NotificationTemplate'
                continue
            }

            # Split template into main body and localized messages
            $localizedMessages = @()
            if ($template.localizedMessages) {
                $localizedMessages = $template.localizedMessages
                $template.PSObject.Properties.Remove('localizedMessages') | Out-Null
            }

            $importBody = Copy-DeepObject -InputObject $template

            # Apply import prefix to body
            if ($importBody.displayName) { $importBody.displayName = $displayName }

            if ($PSCmdlet.ShouldProcess($displayName, "Create notification template")) {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $newTemplate = Invoke-HydrationGraphCreate -Uri "beta/deviceManagement/notificationMessageTemplates" -Body ($importBody | ConvertTo-Json -Depth 50) -ContentType "application/json" -ErrorAction Stop
                Write-HydrationLog -Message "  Created: $displayName" -Level Info

                # Create localized messages if present
                $localizedMessageFailures = [System.Collections.Generic.List[hashtable]]::new()
                foreach ($loc in $localizedMessages) {
                    try {
                        $locBody = $loc | ConvertTo-Json -Depth 20
                        $null = Invoke-HydrationGraphCreate -Uri "beta/deviceManagement/notificationMessageTemplates/$($newTemplate.id)/localizedNotificationMessages" -Body $locBody -ContentType "application/json" -ErrorAction Stop
                    } catch {
                        $locale = if ($loc.locale) { $loc.locale } else { 'unknown-locale' }
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                        $errorMessage = $errorDetail.Message
                        $localizedMessageFailures.Add(@{
                                Locale     = $locale
                                Error      = $errorMessage
                                HttpStatus = $errorDetail.HttpStatus
                                ErrorCode  = $errorDetail.ErrorCode
                            })
                        Write-HydrationLog -Message "  Failed to add localized message ($locale): $errorMessage" -Level Warning
                    }
                }

                $status = if ($localizedMessageFailures.Count -eq 0) {
                    'Success'
                } else {
                    $failedLocales = @($localizedMessageFailures | ForEach-Object { $_.Locale })
                    "PartialSuccess - $($localizedMessageFailures.Count) localized message failure(s): $($failedLocales -join ', ')"
                }
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'Created' -Status $status
                foreach ($failure in $localizedMessageFailures) {
                    $results += New-HydrationResult -Name "$displayName [$($failure.Locale)]" -Path $templateFile.FullName -Type 'NotificationTemplateLocalizedMessage' -Action 'Failed' -Status "Localized message create failed: $($failure.Error)" -HttpStatus $failure.HttpStatus -ErrorCode $failure.ErrorCode
                }
            } else {
                Write-HydrationLog -Message "  WouldCreate: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'WouldCreate' -Status 'DryRun'
            }
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            $errMessage = $errorDetail.Message
            Write-HydrationLog -Message "  Failed: $($templateFile.Name) - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'NotificationTemplate' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        }
    }

    return $results
}
