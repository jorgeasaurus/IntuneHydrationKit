function Invoke-GraphBatchOperation {
    <#
    .SYNOPSIS
        Executes Graph API batch requests with retry logic and standardized result handling
    .DESCRIPTION
        Internal helper that handles batched Graph API requests with exponential backoff retry
        for transient server errors. Returns results in standardized New-HydrationResult format.
        A create that gets a 5xx or no response may exist anyway, so the tenant is read before anything else:
        an object that exists is Created, and only a create that got HTTP 503 and is absent is sent again
        (Resolve-HydrationUnknownCreate).
    .PARAMETER Items
        Array of items to process. Each item must be a hashtable with at least 'Name' key.
        For DELETE operations: must include 'Id' key (or 'Url' for the full batch URL path).
        For POST operations: must include 'BodyJson' key with JSON string payload.
        Optional keys: 'Url' (overrides BaseUrl for per-item endpoints), 'Type' (overrides ResultType),
        'Path' (source file path), 'TemplatePath' (template file, see New-HydrationResult), 'State' (e.g., CA policy state).
        A result from a sub-response that is not 2xx carries its HttpStatus and the top-level body.error.code as ErrorCode.
    .PARAMETER Operation
        The HTTP operation: 'POST' for creation or 'DELETE' for removal.
    .PARAMETER BaseUrl
        The Graph API URL path (without /beta prefix), e.g., '/deviceAppManagement/mobileApps'.
        Optional if each item provides its own 'Url' key.
    .PARAMETER ResultType
        The Type value to use in New-HydrationResult (e.g., 'MobileApp', 'AppProtection')
    .PARAMETER MaxBatchSize
        Maximum items per batch request. Defaults to 10.
    .PARAMETER MaxRetries
        Maximum retries after the initial attempt for failed batches. Defaults to 3.
    .PARAMETER RetryDelaySeconds
        Base delay between retries (doubles with each retry). Defaults to 2.
    .EXAMPLE
        $items = @(@{ Name = 'App1'; Id = 'guid-1' }, @{ Name = 'App2'; Id = 'guid-2' })
        Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/deviceAppManagement/mobileApps' -ResultType 'MobileApp'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [array]$Items,

        [Parameter(Mandatory)]
        [ValidateSet('POST', 'DELETE')]
        [string]$Operation,

        [Parameter()]
        [string]$BaseUrl,

        [Parameter(Mandatory)]
        [string]$ResultType,

        [Parameter()]
        [int]$MaxBatchSize = $(if ($script:MaxBatchSize) { $script:MaxBatchSize } else { 10 }),

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2
    )

    function Test-IsThrottleSensitiveWrite {
        param(
            [Parameter()]
            [string]$Url
        )

        return $Operation -eq 'POST' -and $Url -eq '/deviceManagement/intents'
    }

    function Get-ItemUrl {
        param(
            [Parameter(Mandatory)]
            [hashtable]$Item,

            [Parameter(Mandatory)]
            [string]$OperationName,

            [Parameter()]
            [string]$DefaultUrl
        )

        if ($Item.Url) {
            return $Item.Url
        }

        if ($OperationName -eq 'DELETE') {
            return "$DefaultUrl/$($Item.Id)"
        }

        return $DefaultUrl
    }

    function Test-IsIndeterminateCreateStatus {
        param(
            [Parameter(Mandatory)]
            [int]$Status
        )

        return $Status -ge 500 -and $Status -lt 600
    }

    function Add-IndeterminateDeleteItem {
        param(
            [Parameter(Mandatory)]
            [AllowEmptyCollection()]
            [System.Collections.Generic.List[object]]$TrackedItems,

            [Parameter(Mandatory)]
            [object]$Item
        )

        foreach ($trackedItem in $TrackedItems) {
            if ([object]::ReferenceEquals($trackedItem, $Item)) {
                return
            }
        }

        $TrackedItems.Add($Item)
    }

    function Test-HasIndeterminateDeleteAttempt {
        param(
            [Parameter(Mandatory)]
            [AllowEmptyCollection()]
            [System.Collections.Generic.List[object]]$TrackedItems,

            [Parameter(Mandatory)]
            [object]$Item
        )

        foreach ($trackedItem in $TrackedItems) {
            if ([object]::ReferenceEquals($trackedItem, $Item)) {
                return $true
            }
        }

        return $false
    }

    function Get-BatchErrorMessage {
        # Graph can answer with a generic error.message and put the reason, such as
        # '1267: Cannot create or update Conditional Access policies that target agents...', in
        # error.innerError.message. The reason is the Status when it is there.
        param(
            [Parameter(Mandatory)]
            [object]$Response
        )

        $graphError = $Response.body.error
        $innerError = if ($graphError.innerError) { $graphError.innerError } else { $graphError.innererror }
        foreach ($message in @($innerError.message, $graphError.message)) {
            if ($message -is [string] -and -not [string]::IsNullOrWhiteSpace($message)) {
                return $message
            }
        }

        return "HTTP $($Response.status)"
    }

    function New-ItemResultParams {
        param(
            [Parameter(Mandatory)]
            [hashtable]$Item
        )

        $resultParams = @{
            Name = $Item.Name
            Type = if ($Item.Type) { $Item.Type } else { $ResultType }
        }

        if ($Item.Path) { $resultParams.Path = $Item.Path }
        if ($Item.TemplatePath) { $resultParams.TemplatePath = $Item.TemplatePath }
        if ($Item.State) { $resultParams.State = $Item.State }
        if ($Item.Platform) { $resultParams.Platform = $Item.Platform }

        return $resultParams
    }

    function Get-TenantRefusalSkipReason {
        param(
            [Parameter(Mandatory)]
            [hashtable]$Item,

            [Parameter(Mandatory)]
            [string]$Type,

            [Parameter()]
            [object]$Response
        )

        if ($Response.status -ne 400) {
            return $null
        }

        $graphError = $Response.body.error
        $errorText = "$($graphError.message) $($graphError.innerError.message) $($graphError.innererror.message)"

        # The same rules, texts and order as the web app (lib/hydration/conditionalAccessBatch.ts).
        if ($Operation -eq 'POST') {
            # 1101 on any create. Like the web app, read the inner message when there is one, else the outer one.
            $innerError = if ($graphError.innerError) { $graphError.innerError } else { $graphError.innererror }
            $previewText = if ($innerError.message) { $innerError.message } else { $graphError.message }
            if ("$previewText" -match '1101:.*tenant must be explicitly authorized.*private preview feature:\s*([A-Za-z0-9_-]+)') {
                return "Requires tenant authorization for Microsoft Graph private preview feature: $($Matches[1])"
            }
        }

        if ($Operation -eq 'POST' -and $Type -eq 'ConditionalAccessPolicy' -and
            $errorText -match '\b1267:|requires a Microsoft Agent 365 or Microsoft 365 E7 license') {
            return 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        }

        if ($Operation -eq 'POST' -and $Type -eq 'ConditionalAccessPolicy' -and
            $errorText -match "\b1342:|'AllAgentIdUsers' in the users condition is no longer supported") {
            return "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"
        }

        $itemUrl = Get-ItemUrl -Item $Item -OperationName $Operation -DefaultUrl $BaseUrl
        if ($Operation -eq 'DELETE' -and $itemUrl -match '^/?deviceManagement/assignmentFilters/' -and
            $errorText -match '\b5001\b|associated with existing assignments') {
            return 'Device filter is used by one or more assignments. Remove the filter from those assignments, then delete it again.'
        }

        return $null
    }

    function Get-BatchResponseList {
        param(
            [Parameter()]
            [object]$BatchResponse
        )

        if ($BatchResponse -and $BatchResponse.responses) {
            return @($BatchResponse.responses)
        }

        return @()
    }

    function Wait-BeforeRetry {
        # Honor Retry-After from the failed responses; fall back to exponential backoff
        param(
            [Parameter(Mandatory)]
            [array]$PendingItems,

            [Parameter(Mandatory)]
            [int]$RetryNumber
        )

        $maxRetryAfter = 0
        foreach ($item in $PendingItems) {
            if ($item.RetryAfter) {
                $parsedRetryAfter = 0
                if ([int]::TryParse([string]$item.RetryAfter, [ref]$parsedRetryAfter) -and $parsedRetryAfter -gt $maxRetryAfter) {
                    $maxRetryAfter = $parsedRetryAfter
                }
                $item.Remove('RetryAfter')
            }
        }
        $delay = if ($maxRetryAfter -gt 0) { $maxRetryAfter } else { $baseRetryDelaySeconds * [Math]::Pow(2, $RetryNumber - 1) }
        $delaySource = if ($maxRetryAfter -gt 0) { 'Retry-After header' } else { 'exponential backoff' }
        Write-Verbose "Retrying $($PendingItems.Count) failed $($Operation.ToLower())(s) after ${delay}s delay ($delaySource, attempt $RetryNumber of $effectiveMaxRetries)..."
        Start-Sleep -Seconds $delay
    }

    function Resolve-UnknownCreateItem {
        # Finds out which creates with an unknown outcome made an object. Results holds the finished ones,
        # Resend the items to send again at once, and Waited tells that the retry delay is done.
        param(
            [Parameter(Mandatory)]
            [array]$UnknownCreates,

            [Parameter()]
            [AllowEmptyCollection()]
            [array]$ThrottledItems = @(),

            [Parameter(Mandatory)]
            [int]$RetriesUsed
        )

        $outcome = [pscustomobject]@{ Results = @(); Resend = @(); Waited = $false }
        $itemsToWaitFor = @($ThrottledItems) + @($UnknownCreates | Where-Object {
                Test-HydrationCreateResendable -StatusCode $_.StatusCode -Body $_.Body -RetriesUsed $RetriesUsed -MaxRetries $effectiveMaxRetries
            } | ForEach-Object { $_.Item })
        if ($itemsToWaitFor.Count -gt 0) {
            # The wait comes before the read: a read before it can miss an object that appears during the wait.
            Wait-BeforeRetry -PendingItems $itemsToWaitFor -RetryNumber ($RetriesUsed + 1)
            $outcome.Waited = $true
        }

        foreach ($group in ($UnknownCreates | Group-Object -Property { Get-ItemUrl -Item $_.Item -OperationName 'POST' -DefaultUrl $BaseUrl })) {
            $creates = @($group.Group)
            $decisions = @(Resolve-HydrationUnknownCreate -Uri "beta/$($group.Name.TrimStart('/'))" -Creates $creates -RetriesUsed $RetriesUsed -MaxRetries $effectiveMaxRetries)
            for ($i = 0; $i -lt $creates.Count; $i++) {
                $create = $creates[$i]
                $decision = $decisions[$i]
                $resultParams = New-ItemResultParams -Item $create.Item
                if ($decision.Action -eq 'Resend') {
                    Write-HydrationLog -Message "  Retrying: $($create.Item.Name) (HTTP $($create.StatusCode), not found in the tenant)" -Level Info
                    $outcome.Resend += $create.Item
                } elseif ($decision.Action -eq 'Recovered') {
                    $cause = if ($null -ne $create.StatusCode) { "HTTP $($create.StatusCode)" } else { 'a lost response' }
                    Write-HydrationLog -Message "  Created: $($create.Item.Name) (confirmed after $cause)" -Level Info
                    $outcome.Results += New-HydrationResult @resultParams -Id $decision.Object.id -Action 'Created' -Status "Created (confirmed after $cause)"
                } else {
                    if ($null -ne $create.StatusCode) { $resultParams.HttpStatus = $create.StatusCode }
                    if ($create.ErrorCode) { $resultParams.ErrorCode = $create.ErrorCode }
                    $statusMessage = "Create indeterminate: $($create.Message) ($($decision.Note))"
                    Write-HydrationLog -Message "  [!] Failed: $($create.Item.Name) - $statusMessage" -Level Warning
                    $outcome.Results += New-HydrationResult @resultParams -Action 'Failed' -Status $statusMessage
                }
            }
        }

        return $outcome
    }

    $results = @()

    if ($Items.Count -eq 0) {
        return $results
    }

    $containsThrottleSensitiveWrites = $false
    foreach ($item in $Items) {
        $resolvedUrl = Get-ItemUrl -Item $item -OperationName $Operation -DefaultUrl $BaseUrl
        if (Test-IsThrottleSensitiveWrite -Url $resolvedUrl) {
            $containsThrottleSensitiveWrites = $true
            break
        }
    }

    $effectiveMaxRetries = if ($containsThrottleSensitiveWrites) { [Math]::Max($MaxRetries, 5) } else { $MaxRetries }
    $baseRetryDelaySeconds = if ($containsThrottleSensitiveWrites) { [Math]::Max($RetryDelaySeconds, 15) } else { $RetryDelaySeconds }

    $actionVerb = if ($Operation -eq 'DELETE') { 'Deleting' } else { 'Creating' }
    Write-Verbose "$actionVerb $($Items.Count) $ResultType items in batches..."
    if ($containsThrottleSensitiveWrites) {
        Write-Verbose "Using conservative retry policy for throttling-prone deviceManagement/intents writes"
    }

    for ($batchStart = 0; $batchStart -lt $Items.Count; $batchStart += $MaxBatchSize) {
        $batchEnd = [Math]::Min($batchStart + $MaxBatchSize, $Items.Count) - 1
        $currentBatch = $Items[$batchStart..$batchEnd]

        $pendingItems = @($currentBatch)
        $indeterminateDeleteItems = [System.Collections.Generic.List[object]]::new()
        $retryCount = 0
        $waitedForRetry = $false

        while ($pendingItems.Count -gt 0 -and $retryCount -le $effectiveMaxRetries) {
            if ($retryCount -gt 0 -and -not $waitedForRetry) {
                Wait-BeforeRetry -PendingItems $pendingItems -RetryNumber $retryCount
            }
            $waitedForRetry = $false

            $batchResponse = $null
            $itemsToRetry = @()
            $batchEntries = @()

            if ($Operation -eq 'DELETE') {
                for ($i = 0; $i -lt $pendingItems.Count; $i++) {
                    $item = $pendingItems[$i]
                    $request = @{
                        id     = ($i + 1).ToString()
                        method = "DELETE"
                        url    = Get-ItemUrl -Item $item -OperationName $Operation -DefaultUrl $BaseUrl
                    }
                    $batchEntries += [pscustomobject]@{
                        Id      = [string]$request.id
                        Request = $request
                        Item    = $item
                        Index   = $i
                    }
                }

                $batchBody = @{ requests = @($batchEntries | ForEach-Object { $_.Request }) }

                try {
                    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                        $null = Update-HydrationGraphTokenIfNeeded
                    }
                    $batchResponse = Invoke-HydrationGraphPost -Uri "beta/`$batch" -Body $batchBody -MaxThrottleRetries 0 -ErrorAction Stop
                    Write-Verbose "Batch DELETE response received with $($batchResponse.responses.Count) responses"
                } catch {
                    if ($retryCount -lt $effectiveMaxRetries) {
                        $statusCode = Get-GraphStatusCode -ErrorRecord $_
                        if ($statusCode -ne 429) {
                            foreach ($item in $pendingItems) {
                                Add-IndeterminateDeleteItem -TrackedItems $indeterminateDeleteItems -Item $item
                            }
                        }
                        Write-Verbose "Batch delete failed, will retry: $_"
                        $itemsToRetry = $pendingItems
                    } else {
                        Write-Warning "Batch delete failed: $_"
                        foreach ($item in $pendingItems) {
                            $results += New-HydrationResult -Name $item.Name -Type $ResultType -Action 'Failed' -Status "Batch delete failed: $_"
                        }
                    }
                    $pendingItems = $itemsToRetry
                    $retryCount++
                    continue
                }
            } else {
                # POST operation
                # Filter out items with missing URLs before building the batch
                $validItems = @()
                $invalidItems = @()
                foreach ($item in $pendingItems) {
                    $url = Get-ItemUrl -Item $item -OperationName $Operation -DefaultUrl $BaseUrl
                    if ([string]::IsNullOrWhiteSpace($url)) {
                        $invalidItems += $item
                    } else {
                        $validItems += $item
                    }
                }

                if ($invalidItems.Count -gt 0) {
                    foreach ($item in $invalidItems) {
                        Write-HydrationLog -Message "  [!] Failed: $($item.Name) - No API endpoint URL resolved" -Level Warning
                        $resultParams = @{ Name = $item.Name; Type = if ($item.Type) { $item.Type } else { $ResultType } }
                        if ($item.Path) { $resultParams.Path = $item.Path }
                        $results += New-HydrationResult @resultParams -Action 'Failed' -Status 'No API endpoint URL resolved'
                    }
                }

                if ($validItems.Count -eq 0) {
                    $pendingItems = @()
                    continue
                }

                $pendingItems = $validItems
                for ($i = 0; $i -lt $pendingItems.Count; $i++) {
                    $item = $pendingItems[$i]
                    $url = Get-ItemUrl -Item $item -OperationName $Operation -DefaultUrl $BaseUrl
                    $request = @{
                        id      = ($i + 1).ToString()
                        method  = "POST"
                        url     = $url
                        headers = @{ "Content-Type" = "application/json" }
                        body    = $item.BodyJson | ConvertFrom-Json
                    }
                    $batchEntries += [pscustomobject]@{
                        Id      = [string]$request.id
                        Request = $request
                        Item    = $item
                        Index   = $i
                    }
                }

                $batchBodyJson = @{ requests = @($batchEntries | ForEach-Object { $_.Request }) } | ConvertTo-Json -Depth 100 -Compress

                try {
                    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                        $null = Update-HydrationGraphTokenIfNeeded
                    }
                    $batchResponse = Invoke-HydrationGraphPost -Uri "beta/`$batch" -Body $batchBodyJson -ContentType 'application/json' -MaxThrottleRetries 0 -ErrorAction Stop
                } catch {
                    $statusCode = Get-GraphStatusCode -ErrorRecord $_
                    if ($statusCode -eq 429) {
                        if ($retryCount -lt $effectiveMaxRetries) {
                            Write-Verbose "Batch create was throttled, will retry: $_"
                            $itemsToRetry = $pendingItems
                        } else {
                            $statusMessage = "Create failed: batch request throttled after retries: $_"
                            Write-Warning $statusMessage
                            foreach ($item in $pendingItems) {
                                $resultParams = New-ItemResultParams -Item $item
                                Write-HydrationLog -Message "  [!] Failed: $($item.Name) - $statusMessage" -Level Warning
                                $results += New-HydrationResult @resultParams -Action 'Failed' -Status $statusMessage
                            }
                        }
                        $pendingItems = $itemsToRetry
                        $retryCount++
                        continue
                    }

                    $requestError = $_
                    if ($null -ne $statusCode -and $statusCode -lt 500) {
                        # Graph refused the whole request, so it created nothing.
                        $statusMessage = "Create failed: batch request refused: $requestError"
                        Write-Warning $statusMessage
                        foreach ($item in $pendingItems) {
                            $resultParams = New-ItemResultParams -Item $item
                            Write-HydrationLog -Message "  [!] Failed: $($item.Name) - $statusMessage" -Level Warning
                            $results += New-HydrationResult @resultParams -Action 'Failed' -Status $statusMessage -HttpStatus $statusCode
                        }
                        $pendingItems = @()
                        continue
                    }

                    Write-Warning "Batch create request failed before responses, checking the tenant: $requestError"
                    $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -ErrorRecord $requestError
                    $unknownCreates = @(foreach ($item in $pendingItems) {
                            if ($retryAfterSeconds) { $item.RetryAfter = $retryAfterSeconds }
                            [pscustomobject]@{ Item = $item; Body = $item.BodyJson; StatusCode = $statusCode; ErrorCode = $null; Message = "batch request failed before responses: $requestError" }
                        })
                    $unknownOutcome = Resolve-UnknownCreateItem -UnknownCreates $unknownCreates -RetriesUsed $retryCount
                    $results += $unknownOutcome.Results
                    $itemsToRetry = $unknownOutcome.Resend
                    $waitedForRetry = $unknownOutcome.Waited
                    $pendingItems = $itemsToRetry
                    $retryCount++
                    continue
                }
            }

            # Process batch response
            $unknownCreates = @()
            $batchResponses = @(Get-BatchResponseList -BatchResponse $batchResponse)
            if ($batchResponses.Count -eq 0) {
                Write-Warning "Batch response has no responses array for $($pendingItems.Count) items"
            }

            $responseState = Resolve-HydrationBatchResponse -BatchEntries $batchEntries -Responses $batchResponses

            foreach ($unmatchedResponse in $responseState.Unmatched) {
                $resp = $unmatchedResponse.Response
                $fallbackName = "Unknown item (batch id $($resp.id))"
                Write-HydrationLog -Message "  [!] Failed: $fallbackName - Unmatched batch response" -Level Warning
                $results += New-HydrationResult -Name $fallbackName -Type $ResultType -Action 'Failed' -Status "$Operation failed: Unmatched batch response id='$($resp.id)'"
            }

            foreach ($resolvedResponse in $responseState.Matched) {
                $resp = $resolvedResponse.Response
                $item = $resolvedResponse.Item

                Write-Verbose "Batch response for '$($item.Name)': status=$($resp.status)"

                $resultParams = New-ItemResultParams -Item $item
                if ($resp.status -ge 300) {
                    $resultParams.HttpStatus = $resp.status
                    $resultParams.ErrorCode = $resp.body.error.code
                    Write-Verbose "Batch error body for '$($item.Name)': $($resp.body | ConvertTo-Json -Depth 5 -Compress)"
                }
                $skipReason = Get-TenantRefusalSkipReason -Item $item -Type $resultParams.Type -Response $resp

                if ($skipReason) {
                    Write-HydrationLog -Message "  Skipped: $($item.Name) - $skipReason" -Level Warning
                    $results += New-HydrationResult @resultParams -Action 'Skipped' -Status $skipReason
                } elseif ($Operation -eq 'DELETE') {
                    if ($resp.status -in @(200, 202, 204)) {
                        Write-HydrationLog -Message "  Deleted: $($item.Name)" -Level Info
                        $results += New-HydrationResult @resultParams -Action 'Deleted' -Status 'Success'
                    } elseif (Test-GraphResourceNotFound -Response $resp) {
                        if (Test-HasIndeterminateDeleteAttempt -TrackedItems $indeterminateDeleteItems -Item $item) {
                            Write-HydrationLog -Message "  Deleted: $($item.Name) (confirmed on retry)" -Level Info
                            $results += New-HydrationResult @resultParams -Action 'Deleted' -Status 'Deleted (confirmed on retry)'
                        } else {
                            Write-HydrationLog -Message "  Skipped: $($item.Name) (already deleted)" -Level Info
                            $results += New-HydrationResult @resultParams -Action 'Skipped' -Status 'Already deleted'
                        }
                    } elseif ((Test-HydrationBatchStatusRetryable -Status $resp.status -Operation $Operation) -and $retryCount -lt $effectiveMaxRetries) {
                        if ($resp.status -ge 500 -and $resp.status -lt 600) {
                            Add-IndeterminateDeleteItem -TrackedItems $indeterminateDeleteItems -Item $item
                        }
                        Write-Verbose "Retryable error ($($resp.status)) for '$($item.Name)' - will retry"
                        $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -Headers $resp.headers -Body $resp.body
                        if ($retryAfterSeconds) { $item.RetryAfter = $retryAfterSeconds }
                        $itemsToRetry += $item
                    } else {
                        $errorMessage = Get-BatchErrorMessage -Response $resp
                        Write-HydrationLog -Message "  [!] Failed: $($item.Name) - $errorMessage" -Level Warning
                        $results += New-HydrationResult @resultParams -Action 'Failed' -Status "Delete failed: $errorMessage"
                    }
                } else {
                    # POST response handling
                    if ($resp.status -in @(200, 201)) {
                        Write-HydrationLog -Message "  Created: $($item.Name)" -Level Info
                        $resultParams.Id = $resp.body.id
                        $results += New-HydrationResult @resultParams -Action 'Created' -Status 'Success'
                    } elseif ($resp.status -eq 409) {
                        Write-HydrationLog -Message "  Skipped: $($item.Name) (race condition)" -Level Info
                        $results += New-HydrationResult @resultParams -Action 'Skipped' -Status 'Already exists (race condition)'
                    } elseif ((Test-HydrationBatchStatusRetryable -Status $resp.status -Operation $Operation) -and $retryCount -lt $effectiveMaxRetries) {
                        Write-Verbose "Retryable error ($($resp.status)) for '$($item.Name)' - will retry"
                        $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -Headers $resp.headers -Body $resp.body
                        if ($retryAfterSeconds) { $item.RetryAfter = $retryAfterSeconds }
                        $itemsToRetry += $item
                    } elseif (Test-IsIndeterminateCreateStatus -Status $resp.status) {
                        $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -Headers $resp.headers -Body $resp.body
                        if ($retryAfterSeconds) { $item.RetryAfter = $retryAfterSeconds }
                        $unknownCreates += [pscustomobject]@{ Item = $item; Body = $item.BodyJson; StatusCode = [int]$resp.status; ErrorCode = $resp.body.error.code; Message = Get-BatchErrorMessage -Response $resp }
                    } else {
                        $errorMessage = Get-BatchErrorMessage -Response $resp
                        Write-HydrationLog -Message "  [!] Failed: $($item.Name) - $errorMessage" -Level Warning
                        $results += New-HydrationResult @resultParams -Action 'Failed' -Status $errorMessage
                    }
                }
            }

            # Retry or fail any pending items missing from the batch response
            foreach ($missingRequest in $responseState.Missing) {
                $missingItem = $missingRequest.Item
                if ($Operation -eq 'DELETE' -and $retryCount -lt $effectiveMaxRetries) {
                    Add-IndeterminateDeleteItem -TrackedItems $indeterminateDeleteItems -Item $missingItem
                    Write-Verbose "Missing response for '$($missingItem.Name)' - will retry"
                    $itemsToRetry += $missingItem
                } elseif ($Operation -eq 'POST') {
                    $unknownCreates += [pscustomobject]@{ Item = $missingItem; Body = $missingItem.BodyJson; StatusCode = $null; ErrorCode = $null; Message = 'No response received from Graph API' }
                } else {
                    $resultParams = New-ItemResultParams -Item $missingItem
                    $statusMessage = 'Delete failed: No response received from Graph API'
                    Write-HydrationLog -Message "  [!] Failed: $($missingItem.Name) - $statusMessage" -Level Warning
                    $results += New-HydrationResult @resultParams -Action 'Failed' -Status $statusMessage
                }
            }

            if ($unknownCreates.Count -gt 0) {
                $unknownOutcome = Resolve-UnknownCreateItem -UnknownCreates $unknownCreates -ThrottledItems $itemsToRetry -RetriesUsed $retryCount
                $results += $unknownOutcome.Results
                $itemsToRetry += $unknownOutcome.Resend
                $waitedForRetry = $unknownOutcome.Waited
            }

            $pendingItems = $itemsToRetry
            $retryCount++
        }
    }

    return $results
}
