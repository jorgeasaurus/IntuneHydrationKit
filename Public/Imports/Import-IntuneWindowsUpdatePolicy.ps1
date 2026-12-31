function Import-IntuneWindowsUpdatePolicy {
    <#
    .SYNOPSIS
        Imports Windows update policies from templates
    .DESCRIPTION
        Reads JSON templates from Templates/WindowsUpdates and creates unassigned Windows update policies.
        Each template is routed to its Graph collection by @odata.type. Windows quality update policies
        (including hotpatch) go to deviceManagement/windowsQualityUpdatePolicies.

        These policies need a Windows license with the Windows Autopatch entitlement. When the tenant has
        none, the templates are skipped with a clear status instead of being sent to Graph.
    .PARAMETER TemplatePath
        Path to the Windows update template directory (defaults to Templates/WindowsUpdates)
    .PARAMETER RemoveExisting
        If specified, deletes policies created by this kit (hydration marker and a matching template name)
        instead of creating new ones
    .EXAMPLE
        Import-IntuneWindowsUpdatePolicy
    .EXAMPLE
        Import-IntuneWindowsUpdatePolicy -RemoveExisting -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [switch]$RemoveExisting
    )

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath "WindowsUpdates"
    }

    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Windows update template directory not found: $TemplatePath"
        return @()
    }

    $templateFiles = Get-HydrationTemplates -Path $TemplatePath -Recurse -ResourceType "Windows update template"

    if (-not $templateFiles -or $templateFiles.Count -eq 0) {
        Write-Warning "No Windows update templates found in: $TemplatePath"
        return @()
    }

    $odataTypeToEndpoint = @{
        '#microsoft.graph.windowsQualityUpdatePolicy' = 'beta/deviceManagement/windowsQualityUpdatePolicies'
    }
    $resultType = 'WindowsUpdatePolicy'
    $results = @()

    # Parse templates first so both create and delete only touch the endpoints the templates use
    $templates = [System.Collections.Generic.List[object]]::new()
    foreach ($templateFile in $templateFiles) {
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json
        } catch {
            $errMessage = Get-GraphErrorMessage -ErrorRecord $_
            Write-HydrationLog -Message "  Failed to parse: $($templateFile.Name) - $errMessage" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type $resultType -Action 'Failed' -Status "Parse error: $errMessage"
            continue
        }

        if (-not $template.displayName) {
            Write-Warning "Template missing displayName: $($templateFile.FullName)"
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type $resultType -Action 'Failed' -Status 'Missing displayName'
            continue
        }

        $odataType = [string]$template.'@odata.type'
        $endpoint = $odataTypeToEndpoint[$odataType]
        if (-not $endpoint) {
            Write-Warning "  Skipping $($template.displayName) - unsupported @odata.type: $odataType"
            $results += New-HydrationResult -Name $template.displayName -Path $templateFile.FullName -Type $resultType -Action 'Skipped' -Status "Unsupported @odata.type: $odataType"
            continue
        }

        $templates.Add([pscustomobject]@{
                File     = $templateFile
                Content  = $template
                Endpoint = $endpoint
            })
    }

    # Windows quality and feature update policies need the Windows Autopatch entitlement (the same
    # Windows Update for Business deployment service plan as driver updates). Check before listing:
    # an unlicensed tenant can refuse the list call, which would otherwise read as a lookup failure.
    if (-not $RemoveExisting -and $templates.Count -gt 0 -and -not (Test-WindowsDriverUpdateLicense)) {
        Write-HydrationLog -Message "Windows update policies require a Windows license with the Windows Autopatch entitlement (Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 F3, or Microsoft 365 Business Premium)" -Level Warning
        foreach ($entry in $templates) {
            $displayName = "$($script:ImportPrefix)$($entry.Content.displayName)"
            Write-HydrationLog -Message "  Skipped: $displayName - Missing Windows Autopatch license" -Level Warning
            $results += New-HydrationResult -Name $displayName -Path $entry.File.FullName -Type $resultType -Action 'Skipped' -Status 'Missing Windows Autopatch license (requires Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 F3, Microsoft 365 Business Premium, or equivalent)'
        }
        return $results
    }

    $endpoints = @($templates | ForEach-Object { $_.Endpoint } | Sort-Object -Unique)

    # Prefetch existing policies per endpoint for duplicate detection and template-scoped deletes
    $existingByEndpoint = @{}
    $existingListByEndpoint = @{}
    $listErrorByEndpoint = @{}
    foreach ($endpoint in $endpoints) {
        $existingPolicies = New-HydrationNameTable
        $existingPolicyList = [System.Collections.Generic.List[object]]::new()
        $seenPolicyIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        try {
            $null = Get-GraphPagedResults -Uri "$endpoint`?`$select=id,displayName,description" -ProcessItems {
                param($items)
                foreach ($policy in $items) {
                    if (-not $policy.displayName) {
                        continue
                    }

                    $isTagged = Test-HydrationKitObject -Description $policy.description
                    $policyId = [string]$policy.id
                    if ([string]::IsNullOrWhiteSpace($policyId) -or $seenPolicyIds.Add($policyId)) {
                        $existingPolicyList.Add(@{
                                Name        = $policy.displayName
                                Id          = $policy.id
                                Description = $policy.description
                            })
                    }

                    if (-not $existingPolicies.ContainsKey($policy.displayName) -or ($isTagged -and -not $existingPolicies[$policy.displayName].IsTagged)) {
                        $existingPolicies[$policy.displayName] = @{
                            Id       = $policy.id
                            IsTagged = $isTagged
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Could not retrieve existing Windows update policies from $endpoint`: $_"
            $listErrorByEndpoint[$endpoint] = $_
        }
        $existingByEndpoint[$endpoint] = $existingPolicies
        $existingListByEndpoint[$endpoint] = $existingPolicyList
    }

    # SAFETY: Only delete policies that carry the hydration marker AND match a template name
    if ($RemoveExisting) {
        foreach ($endpoint in $endpoints) {
            if ($listErrorByEndpoint.ContainsKey($endpoint)) {
                $results += New-HydrationLookupFailedResult -Name 'Windows update policies' -Type $resultType -Delete -ErrorRecord $listErrorByEndpoint[$endpoint]
                continue
            }

            $knownTemplateNames = Get-TemplateDisplayNames -TemplateFiles @($templates | Where-Object { $_.Endpoint -eq $endpoint } | ForEach-Object { $_.File })

            foreach ($policyInfo in $existingListByEndpoint[$endpoint]) {
                $policyName = $policyInfo.Name
                $deleteDecision = Resolve-HydrationMarkedDeleteCandidate `
                    -Name $policyName `
                    -Description $policyInfo.Description `
                    -KnownTemplateNames $knownTemplateNames `
                    -FullObjectUri "$endpoint/$($policyInfo.Id)"
                if (-not $deleteDecision.IsMatch) {
                    if ($deleteDecision.PSObject.Properties['VerificationFailed'] -and $deleteDecision.VerificationFailed) {
                        Write-HydrationLog -Message "  Failed: $policyName - $($deleteDecision.Message)" -Level Warning
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $deleteDecision.ErrorRecord
                        $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'Failed' -Status $deleteDecision.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    } else {
                        Write-Verbose "Skipping '$policyName' - $($deleteDecision.Message)"
                    }
                    continue
                }

                if ($PSCmdlet.ShouldProcess($policyName, "Delete Windows update policy")) {
                    try {
                        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                            $null = Update-HydrationGraphTokenIfNeeded
                        }
                        $null = Invoke-MgGraphRequest -Method DELETE -Uri "$endpoint/$($policyInfo.Id)" -ErrorAction Stop
                        Write-HydrationLog -Message "  Deleted: $policyName" -Level Info
                        $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'Deleted' -Status 'Success'
                    } catch {
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                        if (Test-GraphResourceNotFound -ErrorRecord $_) {
                            Write-HydrationLog -Message "  Skipped: $policyName (already deleted)" -Level Info
                            $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                            continue
                        }
                        Write-HydrationLog -Message "  Failed: $policyName - $($errorDetail.Message)" -Level Warning
                        $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'Failed' -Status "Delete failed: $($errorDetail.Message)" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    }
                } else {
                    Write-HydrationLog -Message "  WouldDelete: $policyName" -Level Info
                    $results += New-HydrationResult -Name $policyName -Id $policyInfo.Id -Type $resultType -Action 'WouldDelete' -Status 'DryRun'
                }
            }
        }

        return $results
    }

    foreach ($entry in $templates) {
        $template = $entry.Content
        $templateFile = $entry.File
        $endpoint = $entry.Endpoint
        $displayName = "$($script:ImportPrefix)$($template.displayName)"

        try {
            $existingPolicies = $existingByEndpoint[$endpoint]
            $existingName = $null
            if ($existingPolicies.ContainsKey($displayName) -and $existingPolicies[$displayName].IsTagged) {
                $existingName = $displayName
            } elseif ($script:StrictImportPrefix -ne $true -and $existingPolicies.ContainsKey($template.displayName) -and $existingPolicies[$template.displayName].IsTagged) {
                $existingName = $template.displayName
            }

            if ($existingName) {
                Write-HydrationLog -Message "  Skipped: $existingName" -Level Info
                $results += New-HydrationResult -Name $existingName -Id $existingPolicies[$existingName].Id -Path $templateFile.FullName -Type $resultType -Action 'Skipped' -Status 'Already exists'
                continue
            }

            if ($listErrorByEndpoint.ContainsKey($endpoint)) {
                $results += New-HydrationLookupFailedResult -Name $displayName -Path $templateFile.FullName -Type $resultType
                continue
            }

            $importBody = Copy-DeepObject -InputObject $template
            $importBody.displayName = $displayName
            $importBody | Add-Member -NotePropertyName 'description' -NotePropertyValue (New-HydrationDescription -ExistingText $template.description) -Force
            Remove-ReadOnlyGraphProperties -InputObject $importBody -AdditionalProperties @('assignments')

            if ($PSCmdlet.ShouldProcess($displayName, "Create Windows update policy")) {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $newPolicy = Invoke-HydrationGraphCreate -Uri $endpoint -Body ($importBody | ConvertTo-Json -Depth 20) -ContentType "application/json" -ErrorAction Stop
                Write-HydrationLog -Message "  Created: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Id $newPolicy.id -Path $templateFile.FullName -Type $resultType -Action 'Created' -Status 'Success'
            } else {
                Write-HydrationLog -Message "  WouldCreate: $displayName" -Level Info
                $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type $resultType -Action 'WouldCreate' -Status 'DryRun'
            }
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            Write-HydrationLog -Message "  Failed: $displayName - $($errorDetail.Message)" -Level Warning
            $results += New-HydrationResult -Name $displayName -Path $templateFile.FullName -Type $resultType -Action 'Failed' -Status $errorDetail.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        }
    }

    return $results
}
