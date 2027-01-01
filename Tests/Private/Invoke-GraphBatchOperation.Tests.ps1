#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-GraphBatchOperation.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationBatchResponse.ps1
    . $PSScriptRoot/../../Private/Graph/Test-GraphResourceNotFound.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationBatchStatusRetryable.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationResult.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationDescription.ps1
    . $PSScriptRoot/../../Public/Logging/Write-HydrationLog.ps1
}

Describe 'Invoke-GraphBatchOperation' {

    BeforeAll {
        # Default mocks — overridden per-context as needed
        Mock Write-HydrationLog {}
        Mock Start-Sleep {}
    }

    Context 'POST success' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'new-guid-1'; displayName = 'Item1' } }
                        @{ id = '2'; status = 200; body = @{ id = 'new-guid-2'; displayName = 'Item2' } }
                    )
                }
            }

            $items = @(
                @{ Name = 'Item1'; BodyJson = '{"displayName":"Item1"}' }
                @{ Name = 'Item2'; BodyJson = '{"displayName":"Item2"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Created results for each item' {
            $script:result.Count | Should -Be 2
            $script:result[0].Action | Should -Be 'Created'
            $script:result[1].Action | Should -Be 'Created'
        }

        It 'Should capture the returned id' {
            $script:result | Where-Object { $_.Name -eq 'Item1' } | ForEach-Object { $_.Id | Should -Be 'new-guid-1' }
            $script:result | Where-Object { $_.Name -eq 'Item2' } | ForEach-Object { $_.Id | Should -Be 'new-guid-2' }
        }

        It 'Should set Status to Success' {
            $script:result | ForEach-Object { $_.Status | Should -Be 'Success' }
        }
    }

    Context 'DELETE 204 success' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 204; body = $null }
                    )
                }
            }

            $items = @(
                @{ Name = 'DeleteMe'; Id = 'guid-to-delete' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Deleted action' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Deleted'
        }

        It 'Should set Status to Success' {
            $script:result[0].Status | Should -Be 'Success'
        }
    }

    Context 'DELETE 404 maps to Skipped' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 404; body = @{ error = @{ message = 'Not found' } } }
                    )
                }
            }

            $items = @(
                @{ Name = 'AlreadyGone'; Id = 'missing-guid' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Skipped action' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Skipped'
        }

        It 'Should set Status to Already deleted' {
            $script:result[0].Status | Should -Be 'Already deleted'
        }
    }

    Context 'POST 409 conflict maps to Skipped' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 409; body = @{ error = @{ message = 'Conflict' } } }
                    )
                }
            }

            $items = @(
                @{ Name = 'Existing'; BodyJson = '{"displayName":"Existing"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Skipped action' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Skipped'
        }

        It 'Should indicate race condition' {
            $script:result[0].Status | Should -BeLike '*race condition*'
        }
    }

    Context 'POST create with an unknown outcome' {
        BeforeEach {
            $script:HydrationMarker = 'Imported by Intune Hydration Kit'
            $script:events = [System.Collections.Generic.List[string]]::new()
            $script:sent = [System.Collections.Generic.List[object]]::new()
            $script:tenant = @()
            $script:failures = 1
            $script:failureStatus = 503
            $script:failureHeaders = $null
            $script:readError = $null
            $script:batchError = $null
            Mock Start-Sleep { $script:events.Add("wait $Seconds") }
            Mock Get-GraphPagedResults {
                $script:events.Add("read $Uri")
                if ($script:readError) { throw $script:readError }
                return $script:tenant
            }
            Mock Invoke-MgGraphRequest {
                $requests = ($Body | ConvertFrom-Json).requests
                $script:sent.Add(@($requests.body.displayName))
                $script:events.Add('create')
                $isFailure = $script:sent.Count -le $script:failures
                if ($isFailure -and $script:batchError) { throw $script:batchError }
                return @{ responses = @(foreach ($request in $requests) {
                            if ($isFailure -and $request.body.displayName -like '*A') {
                                if ($script:failureStatus) {
                                    @{ id = $request.id; status = $script:failureStatus; headers = $script:failureHeaders; body = @{ error = @{ code = 'busy'; message = 'Service Unavailable' } } }
                                }
                            } else {
                                @{ id = $request.id; status = 201; body = @{ id = "id $($request.body.displayName)" } }
                            }
                        }) }
            }
            $script:items = @('[IHD] A', '[IHD] B' | ForEach-Object {
                    @{ Name = $_; BodyJson = (@{ '@odata.type' = '#microsoft.graph.typeOne'; displayName = $_; description = 'Imported by Intune Hydration Kit' } | ConvertTo-Json) }
                })
            $script:invoke = { @(Invoke-GraphBatchOperation -Items $script:items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType' -MaxRetries 3 -RetryDelaySeconds 2) }
            function script:New-StatusException([int]$Status) {
                $exception = [System.Exception]::new("status $Status")
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $Status
                return $exception
            }
        }

        It 'Should wait, read the tenant and send only the absent item again after HTTP 503' {
            $result = & $script:invoke

            $result.Action | Should -Be @('Created', 'Created')
            $script:sent | Should -HaveCount 2
            @($script:sent[1]) | Should -Be @('[IHD] A')
            $script:events | Should -Be @('create', 'wait 2', 'wait 3', 'read beta/test/endpoint', 'wait 5', 'read beta/test/endpoint', 'create')
        }

        It 'Should use Retry-After as the wait and still read the tenant' {
            $script:failureHeaders = @{ 'Retry-After' = '7' }

            $null = & $script:invoke

            $script:events[1..3] | Should -Be @('wait 7', 'wait 3', 'read beta/test/endpoint')
        }

        It 'Should report Created without a resend when the object exists after <Case>' -ForEach @(
            @{ Case = 'HTTP 503'; Status = 503; Cause = 'HTTP 503' }
            @{ Case = 'HTTP 500'; Status = 500; Cause = 'HTTP 500' }
            @{ Case = 'a missing response'; Status = $null; Cause = 'a lost response' }
        ) {
            $script:failureStatus = $Status
            $script:tenant = @([pscustomobject]@{ id = 'found'; displayName = '[IHD] A'; description = 'Imported by Intune Hydration Kit' })

            $result = & $script:invoke

            $script:sent | Should -HaveCount 1
            $found = $result | Where-Object Name -EQ '[IHD] A'
            $found.Action | Should -Be 'Created'
            $found.Id | Should -Be 'found'
            $found.Status | Should -Be "Created (confirmed after $Cause)"
        }

        It 'Should not send the create again after <Case> when the object is absent' -ForEach @(
            @{ Case = 'HTTP 500'; Status = 500 }
            @{ Case = 'HTTP 504'; Status = 504 }
            @{ Case = 'a missing response'; Status = $null }
        ) {
            $script:failureStatus = $Status

            $result = & $script:invoke

            $script:sent | Should -HaveCount 1
            $failed = @($result | Where-Object Action -EQ 'Failed')
            $failed | Should -HaveCount 1
            $failed[0].Status | Should -BeLike 'Create indeterminate:*not found in the tenant*not sent again*'
            $failed[0].HttpStatus | Should -Be $Status
        }

        It 'Should stop after the last retry' {
            $script:failures = [int]::MaxValue

            $result = & $script:invoke

            $script:sent | Should -HaveCount 4
            ($result | Where-Object Name -EQ '[IHD] A').Status | Should -BeLike 'Create indeterminate:*not found in the tenant*'
        }

        It 'Should not send the create again when the tenant cannot be read' {
            $script:readError = 'read refused'

            $result = & $script:invoke

            $script:sent | Should -HaveCount 1
            ($result | Where-Object Name -EQ '[IHD] A').Status | Should -BeLike 'Create indeterminate:*could not be read*'
        }

        It 'Should check every item and send the absent ones again when the whole batch answers 503' {
            $script:batchError = New-StatusException 503
            $script:tenant = @([pscustomobject]@{ id = 'found'; displayName = '[IHD] B' })

            $result = & $script:invoke

            $result.Action | Should -Be @('Created', 'Created')
            @($script:sent[1]) | Should -Be @('[IHD] A')
        }

        It 'Should check but not send again when the whole batch gets no response' {
            $script:batchError = 'transport timeout'

            $result = & $script:invoke

            $script:sent | Should -HaveCount 1
            $result | Should -HaveCount 2
            $result | ForEach-Object { $_.Status | Should -BeLike 'Create indeterminate: batch request failed before responses: transport timeout*not sent again*' }
        }

        It 'Should fail without a tenant read when Graph refuses the whole batch' {
            $script:batchError = New-StatusException 403

            $result = & $script:invoke

            $result.Action | Should -Be @('Failed', 'Failed')
            $result[0].Status | Should -BeLike 'Create failed: batch request refused:*'
            $script:events | Should -Be @('create')
        }
    }

    Context 'DELETE retries 5xx with eventual success' {
        BeforeAll {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 503; body = @{ error = @{ message = 'Service Unavailable' } } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 204; body = $null }
                    )
                }
            }

            $items = @(
                @{ Name = 'RetryDeleteItem'; Id = 'delete-guid' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/test/endpoint' -ResultType 'TestType' -MaxRetries 3 -RetryDelaySeconds 0
        }

        It 'Should eventually return Deleted' {
            $script:result | Should -HaveCount 1
            $script:result[0].Action | Should -Be 'Deleted'
        }

        It 'Should have called Graph API twice' {
            $script:callCount | Should -Be 2
        }

        It 'Should have called Start-Sleep for the retry delay' {
            Should -Invoke Start-Sleep -Times 1 -Scope Context
        }
    }

    Context 'Retry on 429 throttle with Retry-After header' {
        BeforeAll {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 429; headers = @{ 'Retry-After' = '5' }; body = @{ error = @{ message = 'Too Many Requests' } } }
                        )
                    }
                } else {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'throttle-guid'; displayName = 'ThrottledItem' } }
                        )
                    }
                }
            }

            $items = @(
                @{ Name = 'ThrottledItem'; BodyJson = '{"displayName":"ThrottledItem"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType' -MaxRetries 3 -RetryDelaySeconds 1
        }

        It 'Should eventually succeed after 429 throttle' {
            $created = $script:result | Where-Object { $_.Action -eq 'Created' }
            $created | Should -Not -BeNullOrEmpty
            $created.Id | Should -Be 'throttle-guid'
        }

        It 'Should have called Graph API twice' {
            $script:callCount | Should -Be 2
        }

        It 'Should honor Retry-After delay value' {
            Should -Invoke Start-Sleep -Times 1 -Scope Context -ParameterFilter { $Seconds -eq 5 }
        }
    }

    Context 'Retry on top-level POST batch 429 exception' {
        BeforeAll {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    $exception = [System.Exception]::new('Too Many Requests')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 429
                    throw $exception
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'retry-guid'; displayName = 'TopLevelThrottledItem' } }
                    )
                }
            }

            $items = @(
                @{ Name = 'TopLevelThrottledItem'; BodyJson = '{"displayName":"TopLevelThrottledItem"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType' -MaxRetries 3 -RetryDelaySeconds 1
        }

        It 'Should eventually succeed after top-level 429 throttle' {
            $script:result | Should -HaveCount 1
            $script:result[0].Action | Should -Be 'Created'
            $script:result[0].Id | Should -Be 'retry-guid'
        }

        It 'Should retry the throttled batch once' {
            $script:callCount | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Scope Context -ParameterFilter { $Seconds -eq 1 }
        }
    }

    Context 'Throttle-sensitive intent writes use longer retries without Retry-After header' {
        BeforeAll {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -lt 3) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 429; body = @{ error = @{ message = 'Too Many Requests' } } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'intent-guid'; displayName = 'IntentItem' } }
                    )
                }
            }

            $items = @(
                @{ Name = 'IntentItem'; Url = '/deviceManagement/intents'; BodyJson = '{"displayName":"IntentItem"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -ResultType 'TestType' -MaxRetries 1 -RetryDelaySeconds 1
        }

        It 'Should keep retrying throttled device intent writes beyond the default retry count' {
            $created = $script:result | Where-Object { $_.Action -eq 'Created' }
            $created | Should -Not -BeNullOrEmpty
            $created.Id | Should -Be 'intent-guid'
            $script:callCount | Should -Be 3
        }

        It 'Should use a longer fallback delay for device intent throttling' {
            Should -Invoke Start-Sleep -Times 1 -Scope Context -ParameterFilter { $Seconds -eq 15 }
            Should -Invoke Start-Sleep -Times 1 -Scope Context -ParameterFilter { $Seconds -eq 30 }
        }
    }

    Context 'DELETE retry exhaustion maps to Failed' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 500; body = @{ error = @{ message = 'Internal Server Error' } } }
                    )
                }
            }

            $items = @(
                @{ Name = 'FailItem'; Id = 'fail-guid' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/test/endpoint' -ResultType 'TestType' -MaxRetries 2 -RetryDelaySeconds 0
        }

        It 'Should return Failed after retries exhausted' {
            $failed = $script:result | Where-Object { $_.Action -eq 'Failed' }
            $failed | Should -Not -BeNullOrEmpty
        }

        It 'Should include error message in status' {
            $failed = $script:result | Where-Object { $_.Action -eq 'Failed' }
            $failed.Status | Should -BeLike '*Internal Server Error*'
        }
    }

    Context 'Response id out of bounds maps to Failed' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '99'; status = 201; body = @{ id = 'oob-guid' } }
                    )
                }
            }

            $items = @(
                @{ Name = 'OnlyItem'; BodyJson = '{"displayName":"OnlyItem"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return a Failed result for unmatched response' {
            $failed = $script:result | Where-Object { $_.Action -eq 'Failed' }
            $failed | Should -Not -BeNullOrEmpty
            # Out-of-bounds response ID generates an unmatched error
            $unmatched = $failed | Where-Object { $_.Status -like '*Unmatched batch response*' }
            $unmatched | Should -Not -BeNullOrEmpty
            # The actual item with no matching response is marked as missing
            $missing = $failed | Where-Object { $_.Status -like '*No response received*' }
            $missing | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Empty responses array maps to Failed' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @()
                }
            }

            $items = @(
                @{ Name = 'Item1'; BodyJson = '{"displayName":"Item1"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Failed for all items' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Failed'
        }

        It 'Should indicate missing responses' {
            $script:result[0].Status | Should -BeLike '*indeterminate*'
        }
    }

    Context 'Missing responses property maps to Failed' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{}
            }

            $items = @(
                @{ Name = 'Item1'; Id = 'guid-1' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/test/endpoint' -ResultType 'TestType'
        }

        It 'Should return Failed' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Failed'
        }
    }

    Context 'Empty items array' {
        It 'Should reject empty collection via parameter validation' {
            { Invoke-GraphBatchOperation -Items @() -Operation 'POST' -BaseUrl '/test' -ResultType 'Test' } | Should -Throw
        }
    }

    Context 'POST with missing BaseUrl and no item Url maps to Failed' {
        BeforeAll {
            $items = @(
                @{ Name = 'NoUrl'; BodyJson = '{"displayName":"NoUrl"}' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '' -ResultType 'TestType'
        }

        It 'Should return Failed with URL error' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Failed'
            $script:result[0].Status | Should -BeLike '*No API endpoint*'
        }
    }

    Context 'Per-item Url override' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 204; body = $null }
                    )
                }
            }

            $items = @(
                @{ Name = 'CustomUrl'; Id = 'guid-1'; Url = '/custom/path/guid-1' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -ResultType 'TestType'
        }

        It 'Should succeed using custom URL' {
            $script:result.Count | Should -Be 1
            $script:result[0].Action | Should -Be 'Deleted'
        }
    }

    Context 'Item Type override' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'typed-guid' } }
                    )
                }
            }

            $items = @(
                @{ Name = 'TypedItem'; BodyJson = '{"displayName":"TypedItem"}'; Type = 'CustomType' }
            )

            $script:result = Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/test' -ResultType 'DefaultType'
        }

        It 'Should use per-item Type override' {
            $script:result[0].Type | Should -Be 'CustomType'
        }
    }

    Context 'POST 400 agent license refusal on a Conditional Access create' {
        BeforeAll {
            $script:agentLicenseMessage = "1267: Cannot create or update Conditional Access policies that target agents. This capability requires a Microsoft Agent 365 or Microsoft 365 E7 license. Upgrade your organization's license and try again."
            $script:agentLicenseStatus = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        }

        It 'Should skip with the license reason when the message is in <Shape>' -ForEach @(
            @{ Shape = 'error.message'; UseInner = $false; UseItemType = $false }
            @{ Shape = 'error.innerError.message'; UseInner = $true; UseItemType = $false }
            @{ Shape = 'error.message with item Type'; UseInner = $false; UseItemType = $true }
        ) {
            $graphError = if ($UseInner) {
                @{ code = 'BadRequest'; message = 'Bad request'; innerError = @{ message = $script:agentLicenseMessage } }
            } else {
                @{ code = 'BadRequest'; message = $script:agentLicenseMessage }
            }
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = $graphError } }) }
            }

            $item = @{ Name = '[IHD] Block all agent identities'; BodyJson = '{"displayName":"x"}' }
            $resultType = 'ConditionalAccessPolicy'
            if ($UseItemType) {
                $item.Type = 'ConditionalAccessPolicy'
                $resultType = 'OtherType'
            }

            $result = @(Invoke-GraphBatchOperation -Items @($item) -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType $resultType -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:agentLicenseStatus
            $result[0].Type | Should -Be 'ConditionalAccessPolicy'
            Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It
            Should -Invoke Start-Sleep -Times 0 -Scope It
        }

        It 'Should skip with the license reason when the message is in a lowercase innererror key' {
            $graphError = [System.Collections.Generic.Dictionary[string, object]]::new()
            $graphError['message'] = 'Bad request'
            $graphError['innererror'] = @{ message = $script:agentLicenseMessage }
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = $graphError } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CA'; BodyJson = '{"displayName":"x"}' }) -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy')

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:agentLicenseStatus
        }

        It 'Should keep a Conditional Access 400 with <Case> as Failed' -ForEach @(
            @{ Case = 'another message'; Message = 'Invalid condition' }
            @{ Case = 'a longer error code'; Message = '1012670: unrelated code' }
        ) {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ message = $Message } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CA'; BodyJson = '{"displayName":"x"}' }) -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy')

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be $Message
        }

        It 'Should keep the license message on a non Conditional Access create as Failed' {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ message = $script:agentLicenseMessage } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'Filter'; BodyJson = '{"displayName":"x"}' }) -Operation 'POST' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter')

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be $script:agentLicenseMessage
        }
    }

    Context 'POST 400 private preview authorization (1101) and retired agent users condition (1342)' {
        BeforeAll {
            $script:malformedMessage = 'The server could not process the request because it is malformed or incorrect.'
            $script:previewMessage = '1101: The tenant must be explicitly authorized to use the private preview feature: AccountRecovery.'
            $script:previewStatus = 'Requires tenant authorization for Microsoft Graph private preview feature: AccountRecovery'
            $script:retiredMessage = "1342: Targeting 'AllAgentIdUsers' in the users condition is no longer supported. Please use the agents includeAgentUsers condition to target all agent users."
            $script:retiredStatus = "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"
            $script:agentLicenseMessage = '1267: Cannot create or update Conditional Access policies that target agents.'

            function Invoke-RefusedPost {
                param([hashtable]$GraphError, [string]$ResultType, [string]$Operation = 'POST')
                $script:refusedError = $GraphError
                Mock Invoke-MgGraphRequest {
                    return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = $script:refusedError } }) }
                }
                $item = if ($Operation -eq 'POST') { @{ Name = 'Item'; BodyJson = '{"displayName":"x"}' } } else { @{ Name = 'Item'; Id = 'item-1' } }
                return @(Invoke-GraphBatchOperation -Items @($item) -Operation $Operation -BaseUrl '/test' -ResultType $ResultType -RetryDelaySeconds 0)
            }
        }

        It 'Should skip a <ResultType> create when error.innerError.message is a 1101 refusal' -ForEach @(
            @{ ResultType = 'ConditionalAccessPolicy' }
            @{ ResultType = 'DeviceFilter' }
        ) {
            $result = Invoke-RefusedPost -ResultType $ResultType -GraphError @{ code = 'BadRequest'; message = $script:malformedMessage; innerError = @{ message = $script:previewMessage } }

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:previewStatus
            $result[0].HttpStatus | Should -Be 400
            $result[0].ErrorCode | Should -BeExactly 'BadRequest'
            Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It
        }

        It 'Should read the 1101 refusal from error.message when there is no inner message' {
            $result = Invoke-RefusedPost -ResultType 'DeviceFilter' -GraphError @{ code = 'BadRequest'; message = $script:previewMessage }

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:previewStatus
        }

        It 'Should not read error.message for 1101 when the inner message is another text, as the web app does' {
            $result = Invoke-RefusedPost -ResultType 'DeviceFilter' -GraphError @{ code = 'BadRequest'; message = $script:previewMessage; innerError = @{ message = 'Other detail' } }

            $result[0].Action | Should -Be 'Failed'
        }

        It 'Should keep a 1101 message without the authorization text as Failed' {
            $result = Invoke-RefusedPost -ResultType 'ConditionalAccessPolicy' -GraphError @{ code = 'BadRequest'; message = '1101: Some other refusal' }

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be '1101: Some other refusal'
        }

        It 'Should give the 1101 refusal precedence over the agent license refusal' {
            $result = Invoke-RefusedPost -ResultType 'ConditionalAccessPolicy' -GraphError @{ code = 'BadRequest'; message = $script:agentLicenseMessage; innerError = @{ message = $script:previewMessage } }

            $result[0].Status | Should -BeExactly $script:previewStatus
        }

        It 'Should skip a Conditional Access create refused with <Case>' -ForEach @(
            @{ Case = 'the 1342 code in the inner message'; GraphError = @{ code = 'BadRequest'; message = 'Bad request'; innerError = @{ message = "1342: Targeting 'AllAgentIdUsers' in the users condition is no longer supported. Please use the agents includeAgentUsers condition to target all agent users." } } }
            @{ Case = 'the retired condition text only'; GraphError = @{ code = 'BadRequest'; message = "Targeting 'AllAgentIdUsers' in the users condition is no longer supported." } }
        ) {
            $result = Invoke-RefusedPost -ResultType 'ConditionalAccessPolicy' -GraphError $GraphError

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:retiredStatus
            $result[0].HttpStatus | Should -Be 400
            $result[0].ErrorCode | Should -BeExactly 'BadRequest'
        }

        It 'Should keep a 1342 refusal of a non Conditional Access create as Failed' {
            $result = Invoke-RefusedPost -ResultType 'DeviceFilter' -GraphError @{ code = 'BadRequest'; message = $script:retiredMessage }

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be $script:retiredMessage
        }

        It 'Should give the agent license refusal precedence over the 1342 refusal' {
            $result = Invoke-RefusedPost -ResultType 'ConditionalAccessPolicy' -GraphError @{ code = 'BadRequest'; message = $script:retiredMessage; innerError = @{ message = $script:agentLicenseMessage } }

            $result[0].Status | Should -BeExactly 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        }

        It 'Should keep a DELETE answered with the <Code> text as Failed' -ForEach @(
            @{ Code = '1101'; Message = '1101: The tenant must be explicitly authorized to use the private preview feature: AccountRecovery.' }
            @{ Code = '1342'; Message = "1342: Targeting 'AllAgentIdUsers' in the users condition is no longer supported. Please use the agents includeAgentUsers condition to target all agent users." }
        ) {
            $result = Invoke-RefusedPost -Operation 'DELETE' -ResultType 'ConditionalAccessPolicy' -GraphError @{ code = 'BadRequest'; message = $Message }

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike 'Delete failed: *'
        }
    }

    Context 'DELETE 400 for a device filter that assignments use' {
        BeforeAll {
            $script:filterInUseStatus = 'Device filter is used by one or more assignments. Remove the filter from those assignments, then delete it again.'
        }

        It 'Should skip with the in-use reason when the message is <Shape>' -ForEach @(
            @{ Shape = 'plain text'; Message = '5001: An assignment filter is associated with existing assignments. Delete all the assignments for the filter and try again.' }
            @{ Shape = 'a JSON string'; Message = '{ "_version": 3, "Message": "5001:An assignment filter is associated with existing assignments. Delete all the assignments for the filter and try again." }' }
            @{ Shape = 'text without the code'; Message = 'An assignment filter is associated with existing assignments.' }
        ) {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = $Message } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = '[IHD] Windows 11'; Id = 'filter-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter' -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:filterInUseStatus
            Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It
            Should -Invoke Start-Sleep -Times 0 -Scope It
        }

        It 'Should skip with the in-use reason when the filter item carries its own Url' {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ message = '5001: An assignment filter is associated with existing assignments.' } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'Filter'; Url = '/deviceManagement/assignmentFilters/filter-1' }) -Operation 'DELETE' -ResultType 'DeviceFilter')

            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeExactly $script:filterInUseStatus
        }

        It 'Should keep a device filter 400 with another message as Failed' {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ message = 'Invalid filter id' } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'Filter'; Id = 'filter-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter')

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be 'Delete failed: Invalid filter id'
        }

        It 'Should keep the in-use message on a non filter delete as Failed' {
            Mock Invoke-MgGraphRequest {
                return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ message = '5001: An assignment filter is associated with existing assignments.' } } }) }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'Script'; Id = 'script-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/deviceComplianceScripts' -ResultType 'CompliancePolicy')

            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike 'Delete failed: 5001*'
        }
    }

    Context 'DELETE 400 ResourceNotFound and retry not-found handling' {
        It 'Should map initial DELETE 400 ResourceNotFound to Skipped without retrying' {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Resource not found' } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already deleted'
            $result[0].HttpStatus | Should -Be 400
            $result[0].ErrorCode | Should -BeExactly 'ResourceNotFound'
            Should -Invoke Invoke-MgGraphRequest -Times 1 -Exactly -Scope It
            Should -Invoke Start-Sleep -Times 0 -Scope It
        }

        It 'Should map DELETE 504 followed by <RetryStatus> <RetryCode> to Deleted' -ForEach @(
            @{ RetryStatus = 400; RetryCode = 'ResourceNotFound'; RetryMessage = 'Resource not found' }
            @{ RetryStatus = 404; RetryCode = 'NotFound'; RetryMessage = 'Not found' }
        ) {
            $script:attempt = 0
            Mock Invoke-MgGraphRequest {
                $script:attempt++
                if ($script:attempt -eq 1) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 504; body = @{ error = @{ code = 'UnknownError'; message = 'Gateway timeout' } } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = $RetryStatus; body = @{ error = @{ code = $RetryCode; message = $RetryMessage } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -MaxRetries 3 -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Deleted'
            $result[0].Status | Should -Be 'Deleted (confirmed on retry)'
            $result[0].HttpStatus | Should -Be $RetryStatus
            $result[0].ErrorCode | Should -BeExactly $RetryCode
            $script:attempt | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Exactly -Scope It
        }

        It 'Should map DELETE missing response followed by 400 ResourceNotFound to Deleted' {
            $script:attempt = 0
            Mock Invoke-MgGraphRequest {
                $script:attempt++
                if ($script:attempt -eq 1) {
                    return @{ responses = @() }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Resource not found' } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -MaxRetries 3 -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Deleted'
            $result[0].Status | Should -Be 'Deleted (confirmed on retry)'
            $script:attempt | Should -Be 2
        }

        It 'Should map DELETE whole-batch non-429 exception followed by 400 ResourceNotFound to Deleted' {
            $script:attempt = 0
            Mock Invoke-MgGraphRequest {
                $script:attempt++
                if ($script:attempt -eq 1) {
                    $exception = [System.Exception]::new('Gateway Timeout')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 504
                    throw $exception
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Resource not found' } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -MaxRetries 3 -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Deleted'
            $result[0].Status | Should -Be 'Deleted (confirmed on retry)'
            $script:attempt | Should -Be 2
        }

        It 'Should map DELETE 429 followed by 400 ResourceNotFound to Skipped' {
            $script:attempt = 0
            Mock Invoke-MgGraphRequest {
                $script:attempt++
                if ($script:attempt -eq 1) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 429; body = @{ error = @{ code = 'TooManyRequests'; message = 'Throttled' } } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Resource not found' } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -MaxRetries 3 -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already deleted'
            $script:attempt | Should -Be 2
        }

        It 'Should keep DELETE 400 with another error code as Failed' {
            Mock Invoke-MgGraphRequest {
                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = 'Invalid request' } } }
                    )
                }
            }

            $result = @(Invoke-GraphBatchOperation -Items @(@{ Name = 'CIS Policy'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/configurationPolicies' -ResultType 'CISBaselinePolicy' -RetryDelaySeconds 0)

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -Be 'Delete failed: Invalid request'
        }
    }
}
