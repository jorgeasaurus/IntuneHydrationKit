function Import-IntuneRemediation {
    <#
    .SYNOPSIS
        Imports Windows remediation script packages (device health scripts) from templates
    .DESCRIPTION
        Reads JSON templates and their bundled detection/remediation PowerShell scripts from
        Templates/Remediations and creates unassigned Intune Remediations via Microsoft Graph
        (beta/deviceManagement/deviceHealthScripts).

        Intune Remediations require Windows 10/11 Enterprise E3/E5, Education A3/A5, or VDA
        licensing. When the required license is not present in the tenant or the deviceHealthScripts
        endpoint is unavailable, templates are skipped with a clear message and no writes are made.
    .PARAMETER TemplatePath
        Path to the remediations template directory (defaults to Templates/Remediations)
    .PARAMETER Platform
        Filter templates by platform. Valid values: Windows, All.
        Defaults to 'All' which imports all remediation templates.
    .PARAMETER RemoveExisting
        If specified, removes existing remediations created by this kit instead of creating new ones.
        Only deletes scripts that carry both the hydration kit marker and a matching template name.
    .EXAMPLE
        Import-IntuneRemediation -WhatIf
    .EXAMPLE
        Import-IntuneRemediation -Platform Windows
    .EXAMPLE
        Import-IntuneRemediation -RemoveExisting -Confirm:$false
    .OUTPUTS
        PSCustomObject[]
    .NOTES
        Imported remediations are created unassigned by design so administrators can review
        detection/remediation scripts and assign schedules in the Microsoft Intune admin center
        under Devices > Scripts and remediations > Remediations.
    .LINK
        https://learn.microsoft.com/en-us/intune/device-management/tools/deploy-remediations
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'Remediations'
    }

    if (-not (Test-Path -LiteralPath $TemplatePath)) {
        Write-Warning "Remediation template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = @(Get-FilteredTemplates -Path $TemplatePath -Platform $Platform -FilterMode 'Prefix' -Recurse -ResourceType 'remediation template')

    if ($templateFiles.Count -eq 0) {
        Write-Warning "No remediation templates found in: $TemplatePath"
        return @()
    }

    function Get-TemplatePrefixedName {
        param(
            [Parameter(Mandatory)]
            [System.IO.FileInfo]$File
        )

        try {
            $parsed = Get-Content -LiteralPath $File.FullName -Raw -Encoding utf8 | ConvertFrom-Json -ErrorAction Stop
            if (-not [string]::IsNullOrWhiteSpace([string]$parsed.displayName)) {
                return "$($script:ImportPrefix)$($parsed.displayName)"
            }
        } catch {
            Write-Verbose "Could not parse displayName from $($File.FullName): $($_.Exception.Message)"
        }

        return "$($script:ImportPrefix)$([System.IO.Path]::GetFileNameWithoutExtension($File.Name))"
    }

    function Resolve-RemediationScriptBase64 {
        param(
            [Parameter(Mandatory)]
            [System.IO.FileInfo]$TemplateFile,

            [Parameter()]
            [string]$RelativeScriptPath,

            [Parameter()]
            [string]$InlineBase64,

            [Parameter(Mandatory)]
            [string]$ScriptLabel,

            [Parameter()]
            [switch]$Required
        )

        if (-not [string]::IsNullOrWhiteSpace($RelativeScriptPath)) {
            $resolvedScriptPath = Resolve-HydrationTemplateChildPath `
                -RootPath $TemplateFile.DirectoryName `
                -ChildPath $RelativeScriptPath `
                -PathLabel $ScriptLabel
            $scriptContent = [System.IO.File]::ReadAllText($resolvedScriptPath, [System.Text.Encoding]::UTF8)
            if ([string]::IsNullOrWhiteSpace($scriptContent)) {
                throw "$ScriptLabel '$RelativeScriptPath' is empty."
            }
            return [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($scriptContent))
        }

        if (-not [string]::IsNullOrWhiteSpace($InlineBase64)) {
            $decodedBytes = [System.Convert]::FromBase64String($InlineBase64)
            if ($decodedBytes.Length -eq 0) {
                throw "$ScriptLabel inline content is empty."
            }
            return $InlineBase64
        }

        if ($Required) {
            throw "Missing $ScriptLabel (provide detectionScriptFile or detectionScriptContent)."
        }

        return $null
    }

    $results = @()

    # Check Windows Remediations license before calling deviceHealthScripts in create mode
    if (-not $RemoveExisting) {
        $hasRemediationLicense = Test-WindowsRemediationLicense
        if (-not $hasRemediationLicense) {
            $skipReason = 'Missing Windows Remediations license (requires Windows Enterprise E3/E5, Education A3/A5, or VDA)'
            Write-HydrationLog -Message "Windows Remediations skipped: $skipReason" -Level Warning
            foreach ($templateFile in $templateFiles) {
                $displayName = Get-TemplatePrefixedName -File $templateFile
                Write-HydrationLog -Message "  Skipped: $displayName - $skipReason" -Level Warning
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'Remediation' -Action 'Skipped' -Status $skipReason
            }
            return $results
        }
    }

    # Check deviceHealthScripts endpoint availability (reuses the WinGet remediation availability probe)
    $existingListFailed = $false
    $existingListError = $null
    try {
        $availability = Get-IntuneProactiveRemediationAvailability
        if (-not $availability.IsAvailable) {
            Write-HydrationLog -Message "Windows Remediations skipped: $($availability.Message)" -Level Warning
            if ($RemoveExisting) {
                $results += New-HydrationResult -Name 'Windows Remediations' -Type 'Remediation' -Action 'Skipped' -Status $availability.Message
                return $results
            }

            foreach ($templateFile in $templateFiles) {
                $displayName = Get-TemplatePrefixedName -File $templateFile
                Write-HydrationLog -Message "  Skipped: $displayName - $($availability.Message)" -Level Warning
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'Remediation' -Action 'Skipped' -Status $availability.Message
            }
            return $results
        }
    } catch {
        Write-Warning "Could not check remediation availability: $_"
        $existingListFailed = $true
        $existingListError = $_
    }

    # Prefetch existing device health scripts for duplicate detection and safe deletion
    $existingScripts = New-HydrationNameTable
    $existingScriptList = [System.Collections.Generic.List[object]]::new()
    $seenScriptIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    if (-not $existingListFailed) {
        try {
            $null = Get-GraphPagedResults -Uri "beta/deviceManagement/deviceHealthScripts?`$select=id,displayName,description" -ProcessItems {
                param($items)
                foreach ($scriptItem in $items) {
                    if (-not $scriptItem.displayName) {
                        continue
                    }

                    $isTagged = Test-HydrationKitObject -Description $scriptItem.description
                    $scriptId = [string]$scriptItem.id
                    if ([string]::IsNullOrWhiteSpace($scriptId) -or $seenScriptIds.Add($scriptId)) {
                        $existingScriptList.Add(@{
                                Name        = $scriptItem.displayName
                                Id          = $scriptItem.id
                                Description = $scriptItem.description
                                IsTagged    = $isTagged
                            })
                    }

                    if (-not $existingScripts.ContainsKey($scriptItem.displayName)) {
                        $existingScripts[$scriptItem.displayName] = @{
                            Id          = $scriptItem.id
                            Description = $scriptItem.description
                            IsTagged    = $isTagged
                        }
                    } elseif ($isTagged -and -not $existingScripts[$scriptItem.displayName].IsTagged) {
                        $existingScripts[$scriptItem.displayName] = @{
                            Id          = $scriptItem.id
                            Description = $scriptItem.description
                            IsTagged    = $true
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Could not retrieve existing remediation scripts: $_"
            $existingListFailed = $true
            $existingListError = $_
        }
    }

    # Remove existing kit-created remediations if requested
    # SAFETY: Only delete scripts that have BOTH the hydration kit marker AND a matching template name
    if ($RemoveExisting) {
        if ($existingListFailed) {
            $results += New-HydrationLookupFailedResult -Name 'Remediation scripts' -Type 'Remediation' -Delete -ErrorRecord $existingListError
        }

        $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles $templateFiles

        foreach ($scriptInfo in $existingScriptList) {
            $scriptName = $scriptInfo.Name

            $deleteDecision = Resolve-HydrationMarkedDeleteCandidate `
                -Name $scriptName `
                -Description $scriptInfo.Description `
                -KnownTemplateNames $knownTemplateNames `
                -FullObjectUri "beta/deviceManagement/deviceHealthScripts/$($scriptInfo.Id)"
            if (-not $deleteDecision.IsMatch) {
                if ($deleteDecision.PSObject.Properties['VerificationFailed'] -and $deleteDecision.VerificationFailed) {
                    Write-HydrationLog -Message "  Failed: $scriptName - $($deleteDecision.Message)" -Level Warning
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $deleteDecision.ErrorRecord
                    $results += New-HydrationResult -Name $scriptName -Id $scriptInfo.Id -Type 'Remediation' -Action 'Failed' -Status $deleteDecision.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                } else {
                    Write-Verbose "Skipping '$scriptName' - $($deleteDecision.Message)"
                }
                continue
            }

            if ($PSCmdlet.ShouldProcess($scriptName, 'Delete remediation script')) {
                try {
                    $null = Invoke-HydrationGraphRequest -Method DELETE -Uri "beta/deviceManagement/deviceHealthScripts/$($scriptInfo.Id)"
                    Write-HydrationLog -Message "  Deleted: $scriptName" -Level Info
                    $results += New-HydrationResult -Name $scriptName -Id $scriptInfo.Id -Type 'Remediation' -Action 'Deleted' -Status 'Success'
                } catch {
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                    if (Test-GraphResourceNotFound -ErrorRecord $_) {
                        Write-HydrationLog -Message "  Skipped: $scriptName (already deleted)" -Level Info
                        $results += New-HydrationResult -Name $scriptName -Id $scriptInfo.Id -Type 'Remediation' -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                        continue
                    }
                    $errMessage = $errorDetail.Message
                    Write-HydrationLog -Message "  Failed: $scriptName - $errMessage" -Level Warning
                    $results += New-HydrationResult -Name $scriptName -Id $scriptInfo.Id -Type 'Remediation' -Action 'Failed' -Status "Delete failed: $errMessage" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                }
            } elseif ($WhatIfPreference) {
                Write-HydrationLog -Message "  WouldDelete: $scriptName" -Level Info
                $results += New-HydrationResult -Name $scriptName -Id $scriptInfo.Id -Type 'Remediation' -Action 'WouldDelete' -Status 'DryRun'
            }
        }

        return $results
    }

    foreach ($templateFile in $templateFiles) {
        $displayName = $templateFile.Name
        try {
            $template = Get-Content -LiteralPath $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json -Depth 50
            if (-not $template.displayName) {
                Write-Warning "Template missing displayName: $($templateFile.FullName)"
                $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type 'Remediation' -Action 'Failed' -Status 'Missing displayName'
                continue
            }

            $displayName = "$($script:ImportPrefix)$($template.displayName)"

            # Dual lookup: check prefixed and legacy unprefixed names (prefixed only in strict mode)
            $lookupNames = @($displayName)
            if ($script:StrictImportPrefix -ne $true -and $template.displayName -ne $displayName) {
                $lookupNames += $template.displayName
            }

            $matchedEntry = $null
            $matchedName = $null
            foreach ($lookupName in $lookupNames) {
                if ($existingScripts.ContainsKey($lookupName) -and $existingScripts[$lookupName].IsTagged) {
                    $matchedName = $lookupName
                    $matchedEntry = $existingScripts[$lookupName]
                    break
                }
            }

            if ($matchedEntry) {
                $verifyUri = "beta/deviceManagement/deviceHealthScripts/$($matchedEntry.Id)"
                if (Test-GraphResourceExists -Uri $verifyUri) {
                    Write-HydrationLog -Message "  Skipped: $displayName" -Level Info
                    $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Id $matchedEntry.Id -Type 'Remediation' -Action 'Skipped' -Status 'Already exists'
                    continue
                }
                Write-Verbose "Remediation '$matchedName' (ID: $($matchedEntry.Id)) no longer exists - proceeding to create"
            }

            if ($existingListFailed) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type 'Remediation'
                continue
            }

            $detectionBase64 = Resolve-RemediationScriptBase64 `
                -TemplateFile $templateFile `
                -RelativeScriptPath ([string]$template.detectionScriptFile) `
                -InlineBase64 ([string]$template.detectionScriptContent) `
                -ScriptLabel 'Detection script file' `
                -Required

            $remediationBase64 = Resolve-RemediationScriptBase64 `
                -TemplateFile $templateFile `
                -RelativeScriptPath ([string]$template.remediationScriptFile) `
                -InlineBase64 ([string]$template.remediationScriptContent) `
                -ScriptLabel 'Remediation script file'

            $importBody = Copy-DeepObject -InputObject $template
            Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties @(
                'assignments',
                'highestAvailableVersion',
                'deviceHealthScriptType',
                'detectionScriptFile',
                'remediationScriptFile'
            )

            $importBody | Add-Member -MemberType NoteProperty -Name '@odata.type' -Value '#microsoft.graph.deviceHealthScript' -Force
            $importBody | Add-Member -MemberType NoteProperty -Name 'displayName' -Value $displayName -Force
            $importBody | Add-Member -MemberType NoteProperty -Name 'description' -Value (New-HydrationDescription -ExistingText $importBody.description) -Force
            $importBody | Add-Member -MemberType NoteProperty -Name 'detectionScriptContent' -Value $detectionBase64 -Force
            if ($remediationBase64) {
                $importBody | Add-Member -MemberType NoteProperty -Name 'remediationScriptContent' -Value $remediationBase64 -Force
            } elseif ($importBody.PSObject.Properties['remediationScriptContent']) {
                $null = $importBody.PSObject.Properties.Remove('remediationScriptContent')
            }
            $importBody | Add-Member -MemberType NoteProperty -Name 'isGlobalScript' -Value $false -Force
            if (-not $importBody.PSObject.Properties['roleScopeTagIds'] -or $null -eq $importBody.roleScopeTagIds) {
                $importBody | Add-Member -MemberType NoteProperty -Name 'roleScopeTagIds' -Value @('0') -Force
            }

            if ($PSCmdlet.ShouldProcess($displayName, 'Create remediation script')) {
                $bodyJson = $importBody | ConvertTo-Json -Depth 50
                $createdScript = Invoke-HydrationGraphRequest -Method POST -Create -Uri 'beta/deviceManagement/deviceHealthScripts' -Body $bodyJson
                Write-HydrationLog -Message "  Created: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Id $createdScript.id -Type 'Remediation' -Action 'Created' -Status 'Success'
            } elseif ($WhatIfPreference) {
                Write-HydrationLog -Message "  WouldCreate: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'Remediation' -Action 'WouldCreate' -Status 'DryRun'
            }
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            $errMessage = $errorDetail.Message
            Write-HydrationLog -Message "  Failed: $displayName - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type 'Remediation' -Action 'Failed' -Status $errMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        }
    }

    return $results
}
