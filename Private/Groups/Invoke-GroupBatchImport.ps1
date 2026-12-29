function Invoke-GroupBatchImport {
    <#
    .SYNOPSIS
        Batch imports or deletes groups using Graph API batch requests for improved performance
    .DESCRIPTION
        Creates or deletes dynamic or static groups using batched Graph API requests to reduce API calls.
        For creation: Batches existence checks (up to 20 per batch) and creation requests (up to 20 per batch).
        For deletion: Lists groups with hydration kit marker and batches DELETE requests.
        Returns results in standardized New-HydrationResult format.
    .PARAMETER GroupDefinitions
        Array of group definition objects from templates. Each must have displayName and description.
        Dynamic groups require membershipRule. Static groups may have requiresServicePrincipalOwner.
        Not required when using -Delete switch.
    .PARAMETER GroupType
        Type of groups to process: 'Dynamic' or 'Static'
    .PARAMETER Delete
        Switch to delete existing groups created by the hydration kit instead of creating new ones.
        Only groups with "Imported by Intune Hydration Kit" in their description will be deleted.
    .PARAMETER KnownNames
        Optional HashSet of known template display names (unprefixed). When provided during delete,
        only groups whose unprefixed name is in this set will be deleted (template-scoped delete).
    .EXAMPLE
        Invoke-GroupBatchImport -GroupDefinitions $dynamicGroups -GroupType 'Dynamic'
    .EXAMPLE
        Invoke-GroupBatchImport -GroupDefinitions $staticGroups -GroupType 'Static' -WhatIf
    .EXAMPLE
        Invoke-GroupBatchImport -GroupType 'Dynamic' -Delete
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [array]$GroupDefinitions = @(),

        [ValidateSet('Dynamic', 'Static')]
        [string]$GroupType,

        [Parameter()]
        [switch]$Delete,

        [Parameter()]
        [System.Collections.Generic.HashSet[string]]$KnownNames
    )

    $results = @()
    $maxBatchSize = if ($script:MaxBatchSize) { $script:MaxBatchSize } else { 10 }
    $maxRetries = 3
    $retryDelaySeconds = 2

    # Early return if no groups to process in create mode
    if (-not $Delete -and $GroupDefinitions.Count -eq 0) {
        return $results
    }

    # Verify Graph connection exists
    $mgContext = Get-MgContext
    if (-not $mgContext) {
        Write-Error "No Microsoft Graph connection found. Please connect using Connect-MgGraph."
        return $results
    }

    $resultTypeName = "${GroupType}Group"

    #region Delete Mode

    if ($Delete) {
        Write-Verbose "Delete mode: Finding $GroupType groups to delete..."

        # Build the filter based on group type
        $typeFilter = if ($GroupType -eq 'Dynamic') {
            "groupTypes/any(c:c eq 'DynamicMembership')"
        } else {
            "securityEnabled eq true and NOT groupTypes/any(c:c eq 'DynamicMembership')"
        }

        # Get all groups of this type, then filter locally.
        # Avoids ProcessItems scriptblock scope issue ($var += inside & {} creates a local copy).
        $groupsToDelete = @()
        $headers = @{ 'ConsistencyLevel' = 'eventual' }

        try {
            $allGroups = Get-GraphPagedResults -Uri "beta/groups?`$filter=$typeFilter&`$select=id,displayName,description&`$count=true" -Headers $headers
            foreach ($group in $allGroups) {
                $deleteDecision = Resolve-HydrationMarkedDeleteCandidate `
                    -Name $group.displayName `
                    -Description $group.description `
                    -KnownTemplateNames $KnownNames `
                    -FullObjectUri "beta/groups/$($group.id)"
                if (-not $deleteDecision.IsMatch) {
                    if ($deleteDecision.PSObject.Properties['VerificationFailed'] -and $deleteDecision.VerificationFailed) {
                        $errorDetail = if ($deleteDecision.ErrorRecord -and (Get-Command -Name 'Get-GraphErrorDetail' -ErrorAction SilentlyContinue)) {
                            Get-GraphErrorDetail -ErrorRecord $deleteDecision.ErrorRecord
                        } else {
                            $null
                        }
                        $failParams = @{
                            Type   = $resultTypeName
                            Name   = $group.displayName
                            Id     = $group.id
                            Action = 'Failed'
                            Status = $deleteDecision.Message
                        }
                        if ($errorDetail) {
                            if ($null -ne $errorDetail.HttpStatus) { $failParams['HttpStatus'] = $errorDetail.HttpStatus }
                            if (-not [string]::IsNullOrWhiteSpace($errorDetail.ErrorCode)) { $failParams['ErrorCode'] = $errorDetail.ErrorCode }
                        }
                        $results += New-HydrationResult @failParams
                    } else {
                        Write-Verbose "  Skipping '$($group.displayName)' - $($deleteDecision.Message)"
                    }
                    continue
                }

                $groupsToDelete += $group
            }
        } catch {
            Write-Warning "Failed to list $GroupType groups: $_"
            $results += New-HydrationResult -Type $resultTypeName -Name 'List operation' -Action 'Failed' -Status "Failed to list groups: $_"
            return $results
        }

        if ($groupsToDelete.Count -eq 0) {
            Write-Verbose "No $GroupType groups found to delete"
            return $results
        }

        Write-Verbose "Found $($groupsToDelete.Count) $GroupType groups to delete"

        # Handle WhatIf mode for deletion
        if ($WhatIfPreference) {
            foreach ($group in $groupsToDelete) {
                $results += New-HydrationResult -Type $resultTypeName -Name $group.displayName -Id $group.id -Action 'WouldDelete' -Status 'DryRun'
                Write-Verbose "  WouldDelete: $($group.displayName)"
            }
            return $results
        }

        if (-not $PSCmdlet.ShouldProcess("$($groupsToDelete.Count) $GroupType groups", 'Delete')) {
            return $results
        }

        $deleteItems = @()
        foreach ($group in $groupsToDelete) {
            $deleteItems += @{
                Name = $group.displayName
                Id   = $group.id
            }
        }

        $results += Invoke-GraphBatchOperation -Items $deleteItems -Operation 'DELETE' -BaseUrl '/groups' -ResultType $resultTypeName
        return $results
    }

    #endregion

    # Apply import prefix - create copies to avoid mutating caller's objects
    $importPrefix = if ([string]::IsNullOrEmpty($script:ImportPrefix)) { '[IHD] ' } else { $script:ImportPrefix }
    $prefixedDefinitions = @()
    foreach ($gd in $GroupDefinitions) {
        $copy = $gd | Select-Object *
        $originalName = $gd.displayName
        if ($copy.displayName -and -not [string]::IsNullOrEmpty($importPrefix) -and -not $copy.displayName.StartsWith($importPrefix)) {
            $copy.displayName = "$importPrefix$($copy.displayName)"
        }
        $copy | Add-Member -NotePropertyName '_OriginalDisplayName' -NotePropertyValue $originalName -Force
        $prefixedDefinitions += $copy
    }

    #region Phase 1: Batch Existence Checks

    Write-Verbose "Checking existence of $($prefixedDefinitions.Count) groups in batches..."

    $existingGroups = New-HydrationNameTable  # displayName -> group object
    $groupsToCreate = @()

    # Build batch requests for existence checks
    for ($batchStart = 0; $batchStart -lt $prefixedDefinitions.Count; $batchStart += $maxBatchSize) {
        $batchEnd = [Math]::Min($batchStart + $maxBatchSize, $prefixedDefinitions.Count) - 1
        $currentBatch = $prefixedDefinitions[$batchStart..$batchEnd]

        $batchEntries = @()
        for ($i = 0; $i -lt $currentBatch.Count; $i++) {
            $groupDef = $currentBatch[$i]
            $request = @{
                id     = ($i + 1).ToString()
                method = "GET"
                url    = Get-HydrationGroupLookupUri -GroupDefinition $groupDef
            }
            $batchEntries += [pscustomobject]@{
                Id      = [string]$request.id
                Request = $request
                Item    = $groupDef
                Index   = $i
            }
        }

        # Submit batch request
        $batchBody = @{ requests = @($batchEntries | ForEach-Object { $_.Request }) }
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            # This batch holds only GET requests and this step has no retry loop, so the SDK may resend it
            $batchResponse = Invoke-HydrationGraphPost -Uri "beta/`$batch" -Body $batchBody -AllowResend -MaxThrottleRetries 0 -ErrorAction Stop
            $responseState = Resolve-HydrationBatchResponse -BatchEntries $batchEntries -Responses @(Get-HydrationGroupBatchResponses -BatchResponse $batchResponse)
            $results += New-HydrationBatchCorrelationFailure -ResponseState $responseState -ResultTypeName $resultTypeName -StatusPrefix 'Existence check'

            # Process responses
            foreach ($resolvedResponse in $responseState.Matched) {
                $resp = $resolvedResponse.Response
                $groupDef = $resolvedResponse.Item

                if ($resp.status -eq 200 -and $resp.body.value.Count -gt 0) {
                    # Group exists - prefer the prefixed name match when multiple results
                    $existingGroups[$groupDef.displayName] = Select-HydrationGroupLookupMatch -LookupResult $resp.body -GroupDefinition $groupDef
                } elseif ($resp.status -eq 200) {
                    # Group does not exist - add to creation list
                    $groupsToCreate += $groupDef
                } else {
                    # Error checking existence - log and skip
                    Write-Warning "Failed to check existence of '$($groupDef.displayName)': HTTP $($resp.status)"
                    $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $resp.status -ErrorCode $resp.body.error.code -Action 'Failed' -Status "Existence check failed: HTTP $($resp.status)"
                }
            }

            foreach ($missingRequest in $responseState.Missing) {
                $missingResolution = Resolve-HydrationMissingGroupExistence -MissingRequest $missingRequest -ResultTypeName $resultTypeName
                if ($missingResolution.ExistingGroup) {
                    $existingGroups[$missingRequest.Item.displayName] = $missingResolution.ExistingGroup
                } elseif ($missingResolution.GroupToCreate) {
                    $groupsToCreate += $missingResolution.GroupToCreate
                }
                if ($missingResolution.Result) {
                    $results += $missingResolution.Result
                }
            }
        } catch {
            # Batch request failed - fall back to individual results
            Write-Warning "Batch existence check failed: $_"
            foreach ($groupDef in $currentBatch) {
                $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Action 'Failed' -Status "Batch check failed: $_"
            }
        }
    }

    # Add skipped results for existing groups
    foreach ($displayName in $existingGroups.Keys) {
        $existingGroup = $existingGroups[$displayName]
        $templatePath = ($prefixedDefinitions | Where-Object { $_.displayName -eq $displayName } | Select-Object -First 1).TemplatePath
        $results += New-HydrationResult -Type $resultTypeName -Name $displayName -TemplatePath $templatePath -Id $existingGroup.id -Action 'Skipped' -Status 'Group already exists'
        Write-Verbose "  Skipped: $displayName (already exists)"
    }

    #endregion

    #region Phase 2: Batch Creation

    if ($groupsToCreate.Count -eq 0) {
        Write-Verbose "No groups to create - all exist"
        return $results
    }

    Write-Verbose "Creating $($groupsToCreate.Count) groups in batches..."

    # Handle WhatIf mode
    if ($WhatIfPreference) {
        foreach ($groupDef in $groupsToCreate) {
            $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Action 'WouldCreate' -Status 'DryRun'
            Write-Verbose "  WouldCreate: $($groupDef.displayName)"
        }
        return $results
    }

    if (-not $PSCmdlet.ShouldProcess("$($groupsToCreate.Count) $GroupType groups", 'Create')) {
        return $results
    }

    # Separate groups that require service principal owner (static only)
    $spOwnerGroups = @()
    $regularGroups = @()

    foreach ($groupDef in $groupsToCreate) {
        if ($GroupType -eq 'Static' -and $groupDef.requiresServicePrincipalOwner) {
            $spOwnerGroups += $groupDef
        } else {
            $regularGroups += $groupDef
        }
    }

    function Wait-BeforeRetry {
        param(
            [Parameter(Mandatory)]
            [array]$PendingGroups,

            [Parameter(Mandatory)]
            [int]$RetryNumber
        )

        $maxRetryAfter = 0
        foreach ($groupDef in $PendingGroups) {
            if ($groupDef.RetryAfter) {
                $parsedRetryAfter = 0
                if ([int]::TryParse([string]$groupDef.RetryAfter, [ref]$parsedRetryAfter) -and $parsedRetryAfter -gt $maxRetryAfter) {
                    $maxRetryAfter = $parsedRetryAfter
                }
                $groupDef.PSObject.Properties.Remove('RetryAfter')
            }
        }
        $delay = if ($maxRetryAfter -gt 0) { $maxRetryAfter } else { $retryDelaySeconds * [Math]::Pow(2, $RetryNumber - 1) }
        Start-Sleep -Seconds $delay
    }

    function Resolve-UnknownGroupCreate {
        # Finds out which creates with an unknown outcome made a group. Results holds the finished ones,
        # Resend the groups to send again at once, and Waited tells that the retry delay is done.
        param(
            [Parameter(Mandatory)]
            [array]$UnknownCreates,

            [Parameter()]
            [AllowEmptyCollection()]
            [array]$ThrottledGroups = @(),

            [Parameter(Mandatory)]
            [int]$RetriesUsed
        )

        $outcome = [pscustomobject]@{ Results = @(); Resend = @(); Waited = $false }
        $groupsToWaitFor = @($ThrottledGroups) + @($UnknownCreates | Where-Object {
                Test-HydrationCreateResendable -StatusCode $_.StatusCode -Body $_.Body -RetriesUsed $RetriesUsed -MaxRetries $maxRetries
            } | ForEach-Object { $_.Item })
        if ($groupsToWaitFor.Count -gt 0) {
            # The wait comes before the read: a read before it can miss a group that appears during the wait.
            Wait-BeforeRetry -PendingGroups $groupsToWaitFor -RetryNumber ($RetriesUsed + 1)
            $outcome.Waited = $true
        }

        $decisions = @(Resolve-HydrationUnknownCreate -Uri 'beta/groups' -Creates $UnknownCreates -RetriesUsed $RetriesUsed -MaxRetries $maxRetries)
        for ($i = 0; $i -lt $UnknownCreates.Count; $i++) {
            $create = $UnknownCreates[$i]
            $decision = $decisions[$i]
            $groupDef = $create.Item
            if ($decision.Action -eq 'Resend') {
                Write-Verbose "  Retrying: $($groupDef.displayName) (HTTP $($create.StatusCode), not found in the tenant)"
                $outcome.Resend += $groupDef
            } elseif ($decision.Action -eq 'Recovered') {
                $cause = if ($null -ne $create.StatusCode) { "HTTP $($create.StatusCode)" } else { 'a lost response' }
                Write-Verbose "  Created: $($groupDef.displayName) (confirmed after $cause)"
                $outcome.Results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Id $decision.Object.id -Action 'Created' -Status "Created (confirmed after $cause)"
            } else {
                $statusMessage = "Creation indeterminate: $($create.Message) ($($decision.Note))"
                Write-Warning "  Failed: $($groupDef.displayName) - $statusMessage"
                $outcome.Results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $create.StatusCode -ErrorCode $create.ErrorCode -Action 'Failed' -Status $statusMessage
            }
        }

        return $outcome
    }

    # Create regular groups in batches
    for ($batchStart = 0; $batchStart -lt $regularGroups.Count; $batchStart += $maxBatchSize) {
        $batchEnd = [Math]::Min($batchStart + $maxBatchSize, $regularGroups.Count) - 1
        $currentBatch = $regularGroups[$batchStart..$batchEnd]

        $pendingGroups = @($currentBatch)
        $retryCount = 0
        $waitedForRetry = $false

        while ($pendingGroups.Count -gt 0 -and $retryCount -le $maxRetries) {
            if ($retryCount -gt 0 -and -not $waitedForRetry) {
                Wait-BeforeRetry -PendingGroups $pendingGroups -RetryNumber $retryCount
            }
            $waitedForRetry = $false

            $batchEntries = @()
            for ($i = 0; $i -lt $pendingGroups.Count; $i++) {
                $groupDef = $pendingGroups[$i]
                $request = @{
                    id      = ($i + 1).ToString()
                    method  = "POST"
                    url     = "/groups"
                    headers = @{ "Content-Type" = "application/json" }
                    body    = ConvertTo-HydrationGroupBody -GroupDefinition $groupDef -GroupType $GroupType
                }
                $batchEntries += [pscustomobject]@{
                    Id      = [string]$request.id
                    Request = $request
                    Item    = $groupDef
                    Index   = $i
                }
            }

            $itemsToRetry = @()
            $batchBody = @{ requests = @($batchEntries | ForEach-Object { $_.Request }) }
            try {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $batchResponse = Invoke-HydrationGraphPost -Uri "beta/`$batch" -Body $batchBody -MaxThrottleRetries 0 -ErrorAction Stop
            } catch {
                $statusCode = Get-GraphStatusCode -ErrorRecord $_
                if ($statusCode -eq 429) {
                    if ($retryCount -lt $maxRetries) {
                        $itemsToRetry = $pendingGroups
                    } else {
                        foreach ($groupDef in $pendingGroups) {
                            $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Action 'Failed' -Status "Creation failed: batch request throttled after retries: $_"
                        }
                    }
                    $pendingGroups = $itemsToRetry
                    $retryCount++
                    continue
                }

                $requestError = $_
                if ($null -ne $statusCode -and $statusCode -lt 500) {
                    # Graph refused the whole request, so it created nothing.
                    foreach ($groupDef in $pendingGroups) {
                        $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $statusCode -Action 'Failed' -Status "Creation failed: batch request refused: $requestError"
                    }
                    break
                }

                Write-Warning "Batch creation request failed before responses, checking the tenant: $requestError"
                $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -ErrorRecord $requestError
                $unknownCreates = @(foreach ($entry in $batchEntries) {
                        if ($retryAfterSeconds) {
                            $entry.Item | Add-Member -NotePropertyName RetryAfter -NotePropertyValue $retryAfterSeconds -Force
                        }
                        [pscustomobject]@{ Item = $entry.Item; Body = $entry.Request.body; StatusCode = $statusCode; ErrorCode = $null; Message = "Batch creation request failed before responses: $requestError" }
                    })
                $unknownOutcome = Resolve-UnknownGroupCreate -UnknownCreates $unknownCreates -RetriesUsed $retryCount
                $results += $unknownOutcome.Results
                $waitedForRetry = $unknownOutcome.Waited
                $pendingGroups = $unknownOutcome.Resend
                $retryCount++
                continue
            }

            $responseState = Resolve-HydrationBatchResponse -BatchEntries $batchEntries -Responses @(Get-HydrationGroupBatchResponses -BatchResponse $batchResponse)
            $results += New-HydrationBatchCorrelationFailure -ResponseState $responseState -ResultTypeName $resultTypeName -StatusPrefix 'Creation'

            # Process responses
            $unknownCreates = @()
            foreach ($resolvedResponse in $responseState.Matched) {
                $resp = $resolvedResponse.Response
                $groupDef = $resolvedResponse.Item

                if ($resp.status -eq 201) {
                    # Created successfully
                    $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Id $resp.body.id -Action 'Created' -Status 'New group created'
                    Write-Verbose "  Created: $($groupDef.displayName)"
                } elseif ($resp.status -eq 409) {
                    # Conflict - group was created between existence check and creation (race condition)
                    $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $resp.status -ErrorCode $resp.body.error.code -Action 'Skipped' -Status 'Group already exists (race condition)'
                    Write-Verbose "  Skipped: $($groupDef.displayName) (race condition)"
                } elseif ((Test-HydrationBatchStatusRetryable -Status $resp.status -Operation 'POST') -and $retryCount -lt $maxRetries) {
                    $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -Headers $resp.headers -Body $resp.body
                    if ($retryAfterSeconds) {
                        $groupDef | Add-Member -NotePropertyName RetryAfter -NotePropertyValue $retryAfterSeconds -Force
                    }
                    $itemsToRetry += $groupDef
                } elseif ($resp.status -ge 500 -and $resp.status -lt 600) {
                    $errorMessage = if ($resp.body.error.message) { $resp.body.error.message } else { "HTTP $($resp.status)" }
                    $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -Headers $resp.headers -Body $resp.body
                    if ($retryAfterSeconds) {
                        $groupDef | Add-Member -NotePropertyName RetryAfter -NotePropertyValue $retryAfterSeconds -Force
                    }
                    $unknownCreates += [pscustomobject]@{ Item = $groupDef; Body = $resolvedResponse.Request.body; StatusCode = [int]$resp.status; ErrorCode = $resp.body.error.code; Message = "Batch creation returned $errorMessage" }
                } else {
                    # Creation failed
                    $errorMessage = if ($resp.body.error.message) { $resp.body.error.message } else { "HTTP $($resp.status)" }
                    $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $resp.status -ErrorCode $resp.body.error.code -Action 'Failed' -Status "Creation failed: $errorMessage"
                    Write-Warning "  Failed: $($groupDef.displayName) - $errorMessage"
                }
            }

            foreach ($missingRequest in $responseState.Missing) {
                $unknownCreates += [pscustomobject]@{ Item = $missingRequest.Item; Body = $missingRequest.Request.body; StatusCode = $null; ErrorCode = $null; Message = 'No response received from Graph API' }
            }

            if ($unknownCreates.Count -gt 0) {
                $unknownOutcome = Resolve-UnknownGroupCreate -UnknownCreates $unknownCreates -ThrottledGroups $itemsToRetry -RetriesUsed $retryCount
                $results += $unknownOutcome.Results
                $itemsToRetry += $unknownOutcome.Resend
                $waitedForRetry = $unknownOutcome.Waited
            }

            $pendingGroups = $itemsToRetry
            $retryCount++
        }
    }

    #endregion

    #region Phase 3: Service Principal Owner Groups (Sequential)

    if ($spOwnerGroups.Count -gt 0) {
        Write-Verbose "Creating $($spOwnerGroups.Count) groups that require service principal owner..."

        # Get or create the Intune Provisioning Client service principal
        $intuneProvisioningClientAppId = "f1346770-5b25-470b-88bd-d5744ab7952c"
        $servicePrincipalId = $null

        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $spResponse = Invoke-MgGraphRequest -Method GET -Uri "v1.0/servicePrincipals?`$filter=appId eq '$intuneProvisioningClientAppId'" -ErrorAction Stop
            $existingSP = $spResponse.value | Select-Object -First 1

            if ($existingSP) {
                $servicePrincipalId = $existingSP.id
                Write-Verbose "Found existing Intune Provisioning Client service principal: $servicePrincipalId"
            } elseif ($PSCmdlet.ShouldProcess('Intune Provisioning Client service principal', 'Create')) {
                Write-Verbose "Creating Intune Provisioning Client service principal..."
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $newSP = Invoke-HydrationGraphPost -Uri "v1.0/servicePrincipals" -Body @{ appId = $intuneProvisioningClientAppId } -ErrorAction Stop
                $servicePrincipalId = $newSP.id
                Write-Verbose "Created service principal: $servicePrincipalId"
            }
        } catch {
            Write-Warning "Could not get/create Intune Provisioning Client service principal: $_"
            # Continue without SP - groups can still be created but won't have the owner
        }

        # Get Graph base URI for owner reference
        $graphBaseUri = (Get-HydrationGraphEnvironmentInfo -Environment $mgContext.Environment).Endpoint

        # Create each SP owner group sequentially. The owner is set in the create request itself
        # (owners@odata.bind), so there is no window in which the group exists without it. Graph can
        # answer the separate owners/$ref call with 404 for a group it created seconds ago (run
        # 48067005821: four 404s over 7 seconds). The separate call stays as the fallback.
        foreach ($groupDef in $spOwnerGroups) {
            $groupId = $null
            $ownerSetAtCreate = $false
            $recovered = $false
            $ownerRef = $null
            if ($servicePrincipalId) {
                $ownerRef = @{ "@odata.id" = "$graphBaseUri/v1.0/servicePrincipals/$servicePrincipalId" }
            }

            try {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $groupBody = ConvertTo-HydrationGroupBody -GroupDefinition $groupDef -GroupType 'Static'
                if ($ownerRef) {
                    $groupBodyWithOwner = $groupBody.Clone()
                    $groupBodyWithOwner['owners@odata.bind'] = @($ownerRef['@odata.id'])
                    try {
                        $groupId = (Invoke-HydrationGraphCreate -Uri "v1.0/groups" -Body $groupBodyWithOwner -Recovered ([ref]$recovered) -ErrorAction Stop).id
                        # A group found after a lost response proves nothing about its owner; it is checked below.
                        $ownerSetAtCreate = -not $recovered
                    } catch {
                        # A 400/403/404 means no group was created, so creating it again without the owner is safe.
                        $createStatus = Get-GraphStatusCode -ErrorRecord $_
                        if ($createStatus -ne 400 -and $createStatus -ne 403 -and $createStatus -ne 404) {
                            throw
                        }
                        Write-Verbose "  Create with owner for '$($groupDef.displayName)' failed ($createStatus). Creating it without the owner and adding the owner afterwards."
                        $groupId = (Invoke-HydrationGraphCreate -Uri "v1.0/groups" -Body $groupBody -Recovered ([ref]$recovered) -ErrorAction Stop).id
                    }
                } else {
                    $groupId = (Invoke-HydrationGraphCreate -Uri "v1.0/groups" -Body $groupBody -Recovered ([ref]$recovered) -ErrorAction Stop).id
                }
            } catch {
                $statusCode = Get-GraphStatusCode -ErrorRecord $_
                $errorMessage = Get-GraphErrorMessage -ErrorRecord $_
                if ($null -eq $statusCode -or $statusCode -ge 500) {
                    $errorMessage = "Creation indeterminate: $errorMessage"
                }
                $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $statusCode -Action 'Failed' -Status $errorMessage
                Write-Warning "  Failed: $($groupDef.displayName) - $errorMessage"
                continue
            }

            if (-not $servicePrincipalId) {
                $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Id $groupId -Action 'Created' -Status 'Created (SP owner not available)'
                Write-Verbose "  Created: $($groupDef.displayName) (SP owner unavailable)"
                continue
            }

            if ($ownerSetAtCreate) {
                $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Id $groupId -Action 'Created' -Status 'Created with service principal owner'
                Write-Verbose "  Created: $($groupDef.displayName) (with SP owner set at creation)"
                continue
            }

            # The group exists from here on, so a failed owner add never makes the result Failed.
            $ownerError = Add-HydrationGroupServicePrincipalOwner -GroupId $groupId -ServicePrincipalId $servicePrincipalId -GraphBaseUri $graphBaseUri -CheckExisting:$recovered
            if ($ownerError) {
                $status = "Created, but the service principal owner was not added: $ownerError"
                Write-HydrationLog -Message "  Created: $($groupDef.displayName), but the service principal owner was not added - $ownerError" -Level Warning
            } elseif ($recovered) {
                $status = 'Created with service principal owner (found after indeterminate creation response)'
            } else {
                $status = 'Created with service principal owner'
            }
            $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Id $groupId -Action 'Created' -Status $status
            Write-Verbose "  Created: $($groupDef.displayName) - $status"
        }
    }

    #endregion

    return $results
}
