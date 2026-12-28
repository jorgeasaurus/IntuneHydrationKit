function Import-IntuneWinGetApp {
    <#
    .SYNOPSIS
        Imports WinGet-backed Win32 apps from bundled catalog or preset templates.
    .DESCRIPTION
        Creates Intune Win32 apps that wrap WinGet install and uninstall commands,
        publishes the generated .intunewin content, and tags created apps with both
        the hydration marker and WinGet ownership metadata so future deletes are safe.
    .PARAMETER TemplateId
        One or more specific bundled WinGet template IDs to import.
    .PARAMETER PresetId
        Optional preset ID to resolve from Templates/MobileApps/Windows/WinGet/Presets.
    .PARAMETER RemoveExisting
        Deletes matching WinGet hydration-owned Win32 apps instead of creating them.
    .PARAMETER WorkingDirectory
        Directory used to stage wrapper scripts, packages, and upload artifacts.
    .PARAMETER RemediationEnabled
        When enabled, creates or updates proactive remediation scripts for the selected
        WinGet app set. A system-scoped script is generated for machine apps and a
        user-scoped script is generated for user apps. No assignments are created.
    .EXAMPLE
        Import-IntuneWinGetApp -PresetId 'starter-pack'
    .EXAMPLE
        Import-IntuneWinGetApp -TemplateId 'google-chrome'
    .EXAMPLE
        Import-IntuneWinGetApp -RemoveExisting -PresetId 'starter-pack'
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter()]
        [string[]]$TemplateId,

        [Parameter()]
        [string]$PresetId,

        [Parameter()]
        [switch]$RemoveExisting,

        [Parameter()]
        [string]$WorkingDirectory,

        [Parameter()]
        [switch]$RemediationEnabled
    )

    if (-not $WorkingDirectory) {
        $WorkingDirectory = Join-Path -Path (Get-Location).Path -ChildPath '.intunehydrationkit/winget-apps'
    }

    if (-not (Test-Path -Path $WorkingDirectory)) {
        $null = New-Item -Path $WorkingDirectory -ItemType Directory -Force -ErrorAction Stop
    }

    Write-Debug "Starting WinGet Win32 import. RemoveExisting=$($RemoveExisting.IsPresent), WorkingDirectory='$WorkingDirectory', PresetId='$PresetId', TemplateIdCount=$(@($TemplateId).Count)."

    $templates = @(Get-HydrationWinGetAppTemplates -TemplateId $TemplateId -PresetId $PresetId)
    if ($templates.Count -eq 0) {
        Write-Verbose 'No WinGet app templates found to process'
        return @()
    }

    $templateIds = (@($templates.templateId)) -join "', '"
    Write-Debug "Loaded $($templates.Count) WinGet template(s): '$templateIds'."

    $knownTemplateNames = Get-MobileAppTemplateNameSet -Templates $templates

    $existingApps = Get-ExistingWinGetApps -KnownTemplateNames $knownTemplateNames
    Write-Debug "Resolved $($existingApps.Items.Count) existing app(s) from Graph for WinGet ownership evaluation. LookupEntries=$($existingApps.Lookup.Count)."
    $results = @()

    $validTemplates = [System.Collections.Generic.List[psobject]]::new()
    foreach ($template in $templates) {
        if ([string]::IsNullOrWhiteSpace($template.packageIdentifier)) {
            $templateDisplayName = [string]$template.displayName
            $displayName = if ([string]::IsNullOrWhiteSpace($templateDisplayName)) {
                $template.templateId ?? 'UnknownTemplate'
            } else {
                Get-HydrationMobileAppDisplayName -DisplayName $templateDisplayName
            }
            Write-HydrationLog -Message "  Failed: $displayName - Missing or blank packageIdentifier for template '$($template.templateId)'" -Level Warning
            $results += New-HydrationResult -Name $displayName -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status "Missing or blank packageIdentifier for template '$($template.templateId)'"
            continue
        }
        $validTemplates.Add($template)
    }
    $templates = $validTemplates

    if ($RemoveExisting) {
        $results += Remove-IntuneWinGetApps -ExistingApps $existingApps -KnownTemplateNames $knownTemplateNames -CommandRuntime $PSCmdlet -WhatIfEnabled:$WhatIfPreference

        if ($RemediationEnabled.IsPresent -and $templates.Count -gt 0) {
            $results += Sync-IntuneWinGetProactiveRemediation -Templates $templates -RemoveExisting -CommandRuntime $PSCmdlet -WhatIfEnabled:$WhatIfPreference
        }
        return $results
    }

    foreach ($template in $templates) {
        $templateDisplayName = [string]$template.displayName
        if ([string]::IsNullOrWhiteSpace($templateDisplayName)) {
            $results += New-HydrationResult -Name ($template.templateId ?? 'UnknownTemplate') -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status 'Missing displayName'
            continue
        }

        $displayName = Get-HydrationMobileAppDisplayName -DisplayName $templateDisplayName
        $variantComparer = if ($script:StrictImportPrefix -eq $true) {
            [System.StringComparer]::Ordinal
        } else {
            [System.StringComparer]::OrdinalIgnoreCase
        }
        $variantSet = [System.Collections.Generic.HashSet[string]]::new($variantComparer)
        foreach ($variant in @(Get-HydrationMobileAppNameVariant -DisplayName $templateDisplayName)) {
            [void]$variantSet.Add($variant)
        }

        $matchingApps = @($existingApps.Items | Where-Object { $variantSet.Contains([string]$_.DisplayName) })
        $matchingOwnedApps = @($matchingApps | Where-Object { $_.IsOwned })
        $completeOwnedApp = $matchingOwnedApps | Where-Object { -not $_.IsIncomplete -and -not $_.VerificationFailed } | Select-Object -First 1
        if ($completeOwnedApp) {
            Write-Debug "Create decision: skipping '$displayName' because matching WinGet-owned app '$($completeOwnedApp.DisplayName)' already exists with AppId='$($completeOwnedApp.Id)'."
            Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
            $results += New-HydrationResult -Name $displayName -Id $completeOwnedApp.Id -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Skipped' -Status 'Already exists'
            continue
        }

        # Without the full object, neither the owner nor the content state of the app is known. Creating could
        # duplicate it, and 'Already exists' could hide a broken upload.
        $unverifiedApp = $matchingApps | Where-Object { $_.VerificationFailed } | Select-Object -First 1
        if ($unverifiedApp) {
            $message = "Could not verify the content state of existing app '$($unverifiedApp.Id)'. Rerun to check it again."
            Write-HydrationLog -Message "  Failed: $displayName - $message" -Level Warning
            $results += New-HydrationResult -Name $displayName -Id $unverifiedApp.Id -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status $message
            continue
        }

        $incompleteOwnedApps = @($matchingOwnedApps | Where-Object { $_.IsIncomplete })
        $incompleteAppStaleThreshold = [TimeSpan]::FromMinutes(15)
        $recentIncompleteApp = $incompleteOwnedApps | Where-Object {
            $null -eq $_.LastModifiedDateTime -or ([System.DateTimeOffset]::UtcNow - $_.LastModifiedDateTime) -lt $incompleteAppStaleThreshold
        } | Select-Object -First 1

        if ($recentIncompleteApp) {
            $modifiedLabel = if ($null -ne $recentIncompleteApp.LastModifiedDateTime) {
                "was recently modified ($($recentIncompleteApp.LastModifiedDateTime.ToString('o')))"
            } else {
                'has an unknown last-modified timestamp'
            }
            $message = "Incomplete WinGet app '$($recentIncompleteApp.Id)' has no committed content and $modifiedLabel; it may still be uploading. Wait and rerun, or delete it with -RemoveExisting."
            Write-HydrationLog -Message "  Failed: $displayName - $message" -Level Warning
            $results += New-HydrationResult -Name $displayName -Id $recentIncompleteApp.Id -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status $message
            continue
        }

        $shouldProcessAction = if ($incompleteOwnedApps.Count -gt 0) {
            'Replace incomplete WinGet Win32 app'
        } else {
            'Create WinGet Win32 app'
        }

        if (-not $PSCmdlet.ShouldProcess($displayName, $shouldProcessAction)) {
            if ($WhatIfPreference) {
                Write-Debug "Create decision: WhatIf prevented creation for '$displayName'."
                foreach ($incompleteApp in $incompleteOwnedApps) {
                    $results += Add-HydrationDryRunResult -Action 'WouldDelete' -Name $incompleteApp.DisplayName -Id $incompleteApp.Id -Type 'WinGetWin32App'
                }
                $results += Add-HydrationDryRunResult -Action 'WouldCreate' -Name $displayName -Path $template.TemplatePath -Type 'WinGetWin32App'
            }

            continue
        }

        if ($incompleteOwnedApps.Count -gt 0) {
            $cleanupFailed = $false
            foreach ($incompleteApp in $incompleteOwnedApps) {
                Write-Debug "Removing incomplete WinGet-owned app '$($incompleteApp.DisplayName)' (AppId='$($incompleteApp.Id)') before recreating."
                $removalConfirmed = $false
                try {
                    try {
                        Invoke-HydrationGraphRequest -Method DELETE -Uri "beta/deviceAppManagement/mobileApps/$($incompleteApp.Id)" | Out-Null
                    } catch {
                        if (-not (Test-GraphResourceNotFound -ErrorRecord $_)) {
                            throw
                        }
                    }

                    $removalConfirmed = Wait-IntuneWin32AppRemoval -AppId $incompleteApp.Id
                } catch {
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                    Write-HydrationLog -Message "  Failed: $displayName - Failed to remove incomplete app '$($incompleteApp.Id)': $($errorDetail.Message)" -Level Warning
                    $results += New-HydrationResult -Name $displayName -Id $incompleteApp.Id -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status "Failed to remove incomplete app: $($errorDetail.Message)" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    $cleanupFailed = $true
                    break
                }

                if (-not $removalConfirmed) {
                    $message = "Incomplete WinGet app '$($incompleteApp.Id)' was still present after delete; skipping recreate to avoid duplicates."
                    Write-HydrationLog -Message "  Failed: $displayName - $message" -Level Warning
                    $results += New-HydrationResult -Name $displayName -Id $incompleteApp.Id -Path $template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status $message
                    $cleanupFailed = $true
                    break
                }

                Write-HydrationLog -Message "  CleanupDeleted: $($incompleteApp.DisplayName) (incomplete app $($incompleteApp.Id))" -Level Warning
            }

            if ($cleanupFailed) {
                continue
            }
        }

        $importParams = @{
            Template         = $template
            DisplayName      = $displayName
            WorkingDirectory = $WorkingDirectory
        }
        $results += Invoke-IntuneWinGetAppTemplate @importParams
    }

    # Without a valid template there is no package list to sync
    if ($RemediationEnabled.IsPresent -and $templates.Count -gt 0) {
        $results += Sync-IntuneWinGetProactiveRemediation -Templates $templates -CommandRuntime $PSCmdlet -WhatIfEnabled:$WhatIfPreference
    }

    return $results
}
