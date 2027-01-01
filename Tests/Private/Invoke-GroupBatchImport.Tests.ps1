#Requires -Modules Pester

BeforeAll {
    # Import the function under test and its dependencies
    . (Join-Path $PSScriptRoot '../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Invoke-HydrationGraphRequest.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Invoke-HydrationGraphPost.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Invoke-HydrationGraphCreate.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Resolve-HydrationUnknownCreate.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Get-HydrationCreateName.ps1')
    . (Join-Path $PSScriptRoot '../../Private/Graph/Test-HydrationCreateResendable.ps1')
    $functionPath = Join-Path $PSScriptRoot '..\..\Private\Groups\Invoke-GroupBatchImport.ps1'
    $newHydrationResultPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\New-HydrationResult.ps1'
    $newHydrationNameTablePath = Join-Path $PSScriptRoot '..\..\Private\Hydration\New-HydrationNameTable.ps1'
    $newHydrationDescriptionPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\New-HydrationDescription.ps1'
    $convertToHydrationGroupBodyPath = Join-Path $PSScriptRoot '..\..\Private\Groups\ConvertTo-HydrationGroupBody.ps1'
    $getHydrationGroupBatchResponsesPath = Join-Path $PSScriptRoot '..\..\Private\Groups\Get-HydrationGroupBatchResponses.ps1'
    $getHydrationGroupLookupUriPath = Join-Path $PSScriptRoot '..\..\Private\Groups\Get-HydrationGroupLookupUri.ps1'
    $newHydrationBatchCorrelationFailurePath = Join-Path $PSScriptRoot '..\..\Private\Groups\New-HydrationBatchCorrelationFailure.ps1'
    $newHydrationGroupMailNicknamePath = Join-Path $PSScriptRoot '..\..\Private\Groups\New-HydrationGroupMailNickname.ps1'
    $resolveHydrationMissingGroupExistencePath = Join-Path $PSScriptRoot '..\..\Private\Groups\Resolve-HydrationMissingGroupExistence.ps1'
    $selectHydrationGroupLookupMatchPath = Join-Path $PSScriptRoot '..\..\Private\Groups\Select-HydrationGroupLookupMatch.ps1'
    $addHydrationGroupServicePrincipalOwnerPath = Join-Path $PSScriptRoot '..\..\Private\Groups\Add-HydrationGroupServicePrincipalOwner.ps1'
    $newHydrationServicePrincipalOwnerGroupPath = Join-Path $PSScriptRoot '..\..\Private\Groups\New-HydrationServicePrincipalOwnerGroup.ps1'
    $convertToHydrationOrderedHashtablePath = Join-Path $PSScriptRoot '..\..\Private\Hydration\ConvertTo-HydrationOrderedHashtable.ps1'
    $getHydrationPropertyValuePath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Get-HydrationPropertyValue.ps1'
    $resolveHydrationDeleteListPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Resolve-HydrationDeleteList.ps1'
    $getHydrationMarkerSetPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Get-HydrationMarkerSet.ps1'
    $getGraphErrorMessagePath = Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphErrorMessage.ps1'
    $getGraphErrorDetailPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphErrorDetail.ps1'
    $getGraphStatusCodePath = Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphStatusCode.ps1'
    $resolveGraphErrorRecordPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Resolve-GraphErrorRecord.ps1'
    $getHydrationBatchRetryAfterSecondsPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Get-HydrationBatchRetryAfterSeconds.ps1'
    $invokeGraphBatchOperationPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Invoke-GraphBatchOperation.ps1'
    $resolveHydrationBatchResponsePath = Join-Path $PSScriptRoot '..\..\Private\Graph\Resolve-HydrationBatchResponse.ps1'
    $testGraphResourceNotFoundPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Test-GraphResourceNotFound.ps1'
    $testHydrationBatchStatusRetryablePath = Join-Path $PSScriptRoot '..\..\Private\Graph\Test-HydrationBatchStatusRetryable.ps1'
    $testHydrationKitObjectPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Test-HydrationKitObject.ps1'
    $testHydrationTemplateNameMatchPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Test-HydrationTemplateNameMatch.ps1'
    $newHydrationLookupResultPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\New-HydrationLookupResult.ps1'
    $selectHydrationExistingMatchPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Select-HydrationExistingMatch.ps1'
    $newHydrationDeleteDecisionPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\New-HydrationDeleteDecision.ps1'
    $resolveHydrationDeleteDecisionPath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Resolve-HydrationDeleteDecision.ps1'
    $resolveHydrationMarkedDeleteCandidatePath = Join-Path $PSScriptRoot '..\..\Private\Hydration\Resolve-HydrationMarkedDeleteCandidate.ps1'
    $getGraphPagedResultsPath = Join-Path $PSScriptRoot '..\..\Private\Graph\Get-GraphPagedResults.ps1'
    $getHydrationGraphEnvironmentInfoPath = Join-Path $PSScriptRoot '..\..\Private\Auth\Get-HydrationGraphEnvironmentInfo.ps1'
    $writeHydrationLogPath = Join-Path $PSScriptRoot '..\..\Public\Logging\Write-HydrationLog.ps1'
    . $functionPath
    . $newHydrationResultPath
    . $newHydrationNameTablePath
    . $convertToHydrationGroupBodyPath
    . $getHydrationGroupBatchResponsesPath
    . $getHydrationGroupLookupUriPath
    . $newHydrationBatchCorrelationFailurePath
    . $newHydrationGroupMailNicknamePath
    . $resolveHydrationMissingGroupExistencePath
    . $selectHydrationGroupLookupMatchPath
    . $addHydrationGroupServicePrincipalOwnerPath
    . $newHydrationServicePrincipalOwnerGroupPath
    . $convertToHydrationOrderedHashtablePath
    . $getHydrationPropertyValuePath
    . $resolveHydrationDeleteListPath
    . $getHydrationMarkerSetPath
    . $newHydrationDescriptionPath
    . $getGraphStatusCodePath
    . $resolveGraphErrorRecordPath
    . $getGraphErrorMessagePath
    . $getGraphErrorDetailPath
    . $getHydrationBatchRetryAfterSecondsPath
    . $invokeGraphBatchOperationPath
    . $resolveHydrationBatchResponsePath
    . $testGraphResourceNotFoundPath
    . $testHydrationBatchStatusRetryablePath
    . $testHydrationKitObjectPath
    . $testHydrationTemplateNameMatchPath
    . $newHydrationLookupResultPath
    . $selectHydrationExistingMatchPath
    . $newHydrationDeleteDecisionPath
    . $resolveHydrationDeleteDecisionPath
    . $resolveHydrationMarkedDeleteCandidatePath
    . $getGraphPagedResultsPath
    . $getHydrationGraphEnvironmentInfoPath
    . $writeHydrationLogPath
}

Describe 'Invoke-GroupBatchImport' {
    BeforeEach {
        # Mock Get-MgContext to simulate an active connection
        Mock Get-MgContext {
            return @{
                Environment = 'Global'
                TenantId    = '00000000-0000-0000-0000-000000000000'
            }
        }
        Mock Start-Sleep {}
        Mock Write-HydrationLog {}
    }

    Context 'Parameter validation' {
        It 'Should validate GroupType is Dynamic or Static' {
            { Invoke-GroupBatchImport -GroupDefinitions @() -GroupType 'Invalid' } | Should -Throw
        }

        It 'Should accept Dynamic as GroupType' {
            Mock Invoke-MgGraphRequest { return @{ responses = @() } }
            { Invoke-GroupBatchImport -GroupDefinitions @() -GroupType 'Dynamic' } | Should -Not -Throw
        }

        It 'Should accept Static as GroupType' {
            Mock Invoke-MgGraphRequest { return @{ responses = @() } }
            { Invoke-GroupBatchImport -GroupDefinitions @() -GroupType 'Static' } | Should -Not -Throw
        }

        It 'Should accept Delete switch without GroupDefinitions' {
            Mock Invoke-MgGraphRequest { return @{ value = @() } }
            { Invoke-GroupBatchImport -GroupType 'Dynamic' -Delete } | Should -Not -Throw
        }
    }

    Context 'When no groups are provided' {
        It 'Should return empty array for empty GroupDefinitions' {
            $result = Invoke-GroupBatchImport -GroupDefinitions @() -GroupType 'Dynamic'
            $result | Should -BeNullOrEmpty
        }
    }

    Context 'When Graph connection is not established' {
        It 'Should return empty result when Get-MgContext returns null' {
            Mock Get-MgContext { return $null }
            Mock Write-Error {}

            $result = Invoke-GroupBatchImport -GroupDefinitions @(@{ displayName = 'Test' }) -GroupType 'Dynamic'
            $result | Should -BeNullOrEmpty
        }
    }

    Context 'When checking group existence' {
        BeforeEach {
            $script:testGroupDefs = @(
                @{ displayName = 'Test Group 1'; description = 'Description 1'; membershipRule = '(device.deviceOSType -eq "Windows")' }
                @{ displayName = 'Test Group 2'; description = 'Description 2'; membershipRule = '(device.deviceOSType -eq "macOS")' }
            )
        }

        It 'Should skip groups that already exist' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{
                    responses = @(
                        @{
                            id     = '1'
                            status = 200
                            body   = @{
                                value = @(@{ id = 'existing-id-1'; displayName = 'Test Group 1'; description = 'Existing' })
                            }
                        }
                        @{
                            id     = '2'
                            status = 200
                            body   = @{
                                value = @(@{ id = 'existing-id-2'; displayName = 'Test Group 2'; description = 'Existing' })
                            }
                        }
                    )
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 2
            $result[0].Action | Should -Be 'Skipped'
            $result[1].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Group already exists'
        }

        It 'Should proceed to create groups that do not exist' {
            # First batch call - existence check returns no matches
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                # Check if this is an existence check (GET requests) or creation (POST requests)
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 200; body = @{ value = @() } }
                            @{ id = '2'; status = 200; body = @{ value = @() } }
                        )
                    }
                } else {
                    # Creation batch
                    return @{
                        responses = @(
                            @{ id = '1'; status = 201; body = @{ id = 'new-id-1'; displayName = 'Test Group 1' } }
                            @{ id = '2'; status = 201; body = @{ id = 'new-id-2'; displayName = 'Test Group 2' } }
                        )
                    }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 2
            $result[0].Action | Should -Be 'Created'
            $result[1].Action | Should -Be 'Created'
        }

        It 'Should verify but not retry groups with missing create batch responses' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 200; body = @{ value = @() } }
                            @{ id = '2'; status = 200; body = @{ value = @() } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'new-id-1'; displayName = '[IHD] Test Group 1' } }
                    )
                }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups?*' } {
                return @{ value = @() }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'beta/groups' } {
                throw 'Direct create retry should not be called'
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
            $created.Count | Should -Be 1
            $created.Id | Should -Contain 'new-id-1'
            $failed.Count | Should -Be 1
            $failed[0].Status | Should -BeLike 'Creation indeterminate: No response*was not found in the tenant*not sent again*'
            Should -Invoke Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'beta/groups' } -Times 0 -Scope It
        }

        It 'Should retry throttled group create responses' {
            $script:createBatchCallCount = 0
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 200; body = @{ value = @() } }
                            @{ id = '2'; status = 200; body = @{ value = @() } }
                        )
                    }
                }

                $script:createBatchCallCount++
                if ($script:createBatchCallCount -eq 1) {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 429; headers = @{ 'Retry-After' = '3' }; body = @{ error = @{ message = 'Too Many Requests' } } }
                            @{ id = '2'; status = 201; body = @{ id = 'new-id-2'; displayName = '[IHD] Test Group 2' } }
                        )
                    }
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'new-id-1'; displayName = '[IHD] Test Group 1' } }
                    )
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

            ($result | Where-Object { $_.Action -eq 'Created' }) | Should -HaveCount 2
            $script:createBatchCallCount | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Scope It -ParameterFilter { $Seconds -eq 3 }
        }

        It 'Should retry top-level throttled group create batch exceptions' {
            $script:createBatchCallCount = 0
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 200; body = @{ value = @() } }
                            @{ id = '2'; status = 200; body = @{ value = @() } }
                        )
                    }
                }

                $script:createBatchCallCount++
                if ($script:createBatchCallCount -eq 1) {
                    $exception = [System.Exception]::new('Too Many Requests')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 429
                    throw $exception
                }

                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'new-id-1'; displayName = '[IHD] Test Group 1' } }
                        @{ id = '2'; status = 201; body = @{ id = 'new-id-2'; displayName = '[IHD] Test Group 2' } }
                    )
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

            ($result | Where-Object { $_.Action -eq 'Created' }) | Should -HaveCount 2
            $script:createBatchCallCount | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Scope It -ParameterFilter { $Seconds -eq 2 }
        }

        Context 'When a group create answers 503' {
            BeforeEach {
                $script:events = [System.Collections.Generic.List[string]]::new()
                $script:createBatches = [System.Collections.Generic.List[object]]::new()
                $script:tenantGroups = @()
                $script:firstStatus = 503
                $script:recoverAfter = 1
                Mock Start-Sleep { $script:events.Add("wait $Seconds") }
                Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                    $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                    if ($bodyObj.requests[0].method -eq 'GET') {
                        return @{ responses = @(1..2 | ForEach-Object { @{ id = "$_"; status = 200; body = @{ value = @() } } }) }
                    }
                    $names = @($bodyObj.requests | ForEach-Object { $_.body.displayName })
                    $script:createBatches.Add($names)
                    $script:events.Add('create')
                    $attempt = $script:createBatches.Count
                    return @{ responses = @(foreach ($request in $bodyObj.requests) {
                                if ($request.body.displayName -like '*Group 1' -and $attempt -le $script:recoverAfter) {
                                    @{ id = $request.id; status = $script:firstStatus; body = @{ error = @{ code = 'serviceUnavailable'; message = 'Service Unavailable' } } }
                                } else {
                                    @{ id = $request.id; status = 201; body = @{ id = "id of $($request.body.displayName)" } }
                                }
                            }) }
                }
                Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups?*' } {
                    $script:events.Add('read')
                    return @{ value = @($script:tenantGroups) }
                }
            }

            It 'Should wait, read the tenant and create only the absent group again' {
                $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

                $result.Action | Should -Be @('Created', 'Created')
                $script:createBatches | Should -HaveCount 2
                @($script:createBatches[1]) | Should -HaveCount 1
                $script:createBatches[1][0] | Should -BeLike '*Test Group 1'
                $script:events | Should -Be @('create', 'wait 2', 'wait 3', 'read', 'wait 5', 'read', 'create')
            }

            It 'Should report the group as created when it exists despite the 503' {
                $script:tenantGroups = @(@{ id = 'found-id'; displayName = '[IHD] Test Group 1'; description = 'Imported by Intune Hydration Kit' })

                $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

                $found = $result | Where-Object Name -Like '*Test Group 1'
                $found.Action | Should -Be 'Created'
                $found.Id | Should -Be 'found-id'
                $found.Status | Should -Be 'Created (confirmed after HTTP 503)'
                $script:createBatches | Should -HaveCount 1
            }

            It 'Should create the group again when only an untagged group has the name' {
                $script:tenantGroups = @(@{ id = 'manual-id'; displayName = '[IHD] Test Group 1'; description = 'Manual group' })

                $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

                $script:createBatches | Should -HaveCount 2
                $result.Id | Should -Not -Contain 'manual-id'
            }

            It 'Should stop after the last retry' {
                $script:recoverAfter = [int]::MaxValue

                $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

                $script:createBatches | Should -HaveCount 4
                $failed = @($result | Where-Object Action -EQ 'Failed')
                $failed | Should -HaveCount 1
                $failed[0].Status | Should -BeLike 'Creation indeterminate: *Service Unavailable*not found in the tenant*'
                $failed[0].HttpStatus | Should -Be 503
            }

            It 'Should not create a group again after HTTP 500' {
                $script:firstStatus = 500

                $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic'

                $script:createBatches | Should -HaveCount 1
                @($result | Where-Object Action -EQ 'Failed') | Should -HaveCount 1
            }
        }
    }

    Context 'When creating dynamic groups' {
        BeforeEach {
            $script:dynamicGroupDefs = @(
                @{
                    displayName    = 'Windows Devices'
                    description    = 'All Windows devices'
                    membershipRule = '(device.deviceOSType -eq "Windows")'
                }
            )
        }

        It 'Should include dynamic membership properties in creation request' {
            $capturedBody = $null
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    $script:capturedBody = $bodyObj
                    return @{ responses = @(@{ id = '1'; status = 201; body = @{ id = 'new-id'; displayName = 'Windows Devices' } }) }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:dynamicGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
        }

        It 'Should add Hydration Kit marker to description' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    # Verify description contains marker
                    $groupBody = $bodyObj.requests[0].body
                    $groupBody.description | Should -BeLike '*Imported by Intune Hydration Kit*'
                    return @{ responses = @(@{ id = '1'; status = 201; body = @{ id = 'new-id'; displayName = 'Windows Devices' } }) }
                }
            }

            Invoke-GroupBatchImport -GroupDefinitions $script:dynamicGroupDefs -GroupType 'Dynamic'
        }

        It 'Should make mailNickname collision-resistant after sanitizing displayName' {
            $groupDefs = @(
                @{ displayName = 'Test-Group'; description = 'One'; membershipRule = '(device.deviceOSType -eq "Windows")' }
                @{ displayName = 'Test_Group'; description = 'Two'; membershipRule = '(device.deviceOSType -eq "Windows")' }
            )
            $script:capturedNicknames = @()

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 200; body = @{ value = @() } }
                            @{ id = '2'; status = 200; body = @{ value = @() } }
                        )
                    }
                }

                $script:capturedNicknames = @($bodyObj.requests | ForEach-Object { $_.body.mailNickname })
                return @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'new-id-1'; displayName = '[IHD] Test-Group' } }
                        @{ id = '2'; status = 201; body = @{ id = 'new-id-2'; displayName = '[IHD] Test_Group' } }
                    )
                }
            }

            Invoke-GroupBatchImport -GroupDefinitions $groupDefs -GroupType 'Dynamic'

            $script:capturedNicknames | Should -HaveCount 2
            $script:capturedNicknames[0] | Should -Not -Be $script:capturedNicknames[1]
            $script:capturedNicknames[0].Length | Should -BeLessOrEqual 64
            $script:capturedNicknames[1].Length | Should -BeLessOrEqual 64
        }
    }

    Context 'When creating static groups' {
        BeforeEach {
            $script:staticGroupDefs = @(
                @{
                    displayName = 'Pilot Users'
                    description = 'Users for pilot ring'
                }
            )
        }

        It 'Should not include dynamic membership properties for static groups' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    # Verify no dynamic properties
                    $groupBody = $bodyObj.requests[0].body
                    $groupBody.groupTypes | Should -BeNullOrEmpty
                    $groupBody.membershipRule | Should -BeNullOrEmpty
                    return @{ responses = @(@{ id = '1'; status = 201; body = @{ id = 'new-id'; displayName = 'Pilot Users' } }) }
                }
            }

            Invoke-GroupBatchImport -GroupDefinitions $script:staticGroupDefs -GroupType 'Static'
        }
    }

    Context 'When handling service principal owner groups' {
        BeforeEach {
            $script:spOwnerGroupDefs = @(
                @{
                    displayName                   = 'Windows Autopilot device preparation'
                    description                   = 'Autopilot prep group'
                    requiresServicePrincipalOwner = $true
                }
            )
        }

        It 'Should handle groups requiring service principal owner separately' {
            # Mock existence check - group doesn't exist
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }

            # Mock SP lookup
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = @(@{ id = 'sp-id-123' }) }
            }

            # Mock group creation
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                return @{ id = 'new-group-id'; displayName = 'Windows Autopilot device preparation' }
            }

            # Mock owner addition
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners*' } {
                return @{}
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static'

            # Filter to only SP owner results (skip the batch existence check skipped result)
            $spResults = $result | Where-Object { $_.Status -like '*service principal*' }
            $spResults | Should -HaveCount 1
            $spResults[0].Action | Should -Be 'Created'
        }

        It 'Should create service principal if it does not exist' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }

            # Mock SP lookup - not found
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = @() }
            }

            # Mock SP creation
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/servicePrincipals' } {
                return @{ id = 'new-sp-id' }
            }

            # Mock group creation
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                return @{ id = 'new-group-id'; displayName = 'Windows Autopilot device preparation' }
            }

            # Mock owner addition
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners*' } {
                return @{}
            }

            Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static'

            Should -Invoke Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/servicePrincipals' } -Times 1
        }

        It 'Should use canonical Graph environment endpoint for owner references' {
            Mock Get-MgContext {
                return @{
                    Environment = 'USGovDoD'
                    TenantId    = '00000000-0000-0000-0000-000000000000'
                }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = @(@{ id = 'sp-id-123' }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                return @{ id = 'new-group-id'; displayName = 'Windows Autopilot device preparation' }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners*' } {
                return @{}
            }

            Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static'

            Should -Invoke Invoke-MgGraphRequest -ParameterFilter {
                $Method -eq 'POST' -and
                $Uri -eq 'v1.0/groups' -and
                @($Body['owners@odata.bind']) -contains 'https://dod-graph.microsoft.us/v1.0/servicePrincipals/sp-id-123'
            } -Times 1
        }
    }

    Context 'When the create response of a service principal owner group is lost' {
        BeforeEach {
            $script:spOwnerGroupDefs = @(
                @{
                    displayName                   = 'Windows Autopilot device preparation'
                    description                   = 'Autopilot prep group'
                    requiresServicePrincipalOwner = $true
                }
            )
            $script:recoveredGroup = @{ id = 'recovered-id'; displayName = '[IHD] Windows Autopilot device preparation'; description = 'Autopilot prep group - Imported by Intune Hydration Kit' }

            Mock Write-Warning {}
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = @(@{ id = 'sp-id-123' }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                throw [System.Net.Http.HttpRequestException]::new('The response ended prematurely.')
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups`?*' } {
                return @{ value = @($script:recoveredGroup) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups/*/owners*' } {
                return @{ value = @() }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } {
                return $null
            }
        }

        It 'Should add the missing owner to the recovered group without a second create' {
            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            $result[0].Status | Should -Not -BeLike '*not added*'
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/recovered-id/owners/$ref' -and
                $Body.'@odata.id' -eq 'https://graph.microsoft.com/v1.0/servicePrincipals/sp-id-123'
            }
        }

        It 'Should look the group up when the create answers 5xx' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                $exception = [System.Exception]::new('Service Unavailable')
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 503
                throw $exception
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
        }

        It 'Should not add the owner when the recovered group already has it' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups/*/owners*' } {
                return @{ value = @(@{ id = 'other-owner' }, @{ id = 'sp-id-123' }) }
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' }
        }

        It 'Should add the owner when the owners of the recovered group cannot be read' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups/*/owners*' } {
                throw 'Owners read failed'
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/recovered-id/owners/$ref' }
        }

        It 'Should count a 400 already exist answer to the owner add as done' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'beta/groups/*/owners*' } {
                throw 'Owners read failed'
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } {
                $exception = [System.Exception]::new("One or more added object references already exist for the following modified properties: 'owners'.")
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 400
                throw $exception
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            $result[0].Status | Should -Not -BeLike '*not added*'
        }

        It 'Should report the recovered group as created with a warning when the owner cannot be added' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } {
                $exception = [System.Exception]::new('Insufficient privileges to complete the operation.')
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 403
                throw $exception
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            $result[0].Status | Should -BeLike 'Created, but the service principal owner was not added: *'
            Should -Invoke Write-HydrationLog -Scope It -Times 1 -Exactly -ParameterFilter { $Level -eq 'Warning' -and $Message -like '*service principal owner was not added*' }
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
        }

        It 'Should retry the owner add of the recovered group after a 404' {
            $script:recoveredOwnerAddCalls = 0
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } {
                $script:recoveredOwnerAddCalls++
                if ($script:recoveredOwnerAddCalls -eq 1) {
                    $exception = [System.Exception]::new('Resource does not exist')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 404
                    throw $exception
                }
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Action | Should -Be 'Created'
            $result[0].Id | Should -Be 'recovered-id'
            $result[0].Status | Should -Not -BeLike '*not added*'
            $script:recoveredOwnerAddCalls | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Exactly -Scope It -ParameterFilter { $Seconds -eq 1 }
        }

        It 'Should not take a look-alike or untagged group as the recovered group' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups`?*' } {
                return @{
                    value = @(
                        @{ id = 'look-alike-id'; displayName = '[IHD] windows autopilot device preparation'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'untagged-id'; displayName = '[IHD] Windows Autopilot device preparation'; description = 'Manual group' }
                    )
                }
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Id | Should -BeNullOrEmpty
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 0 -Exactly -ParameterFilter { $Uri -like '*owners*' }
        }

        It 'Should fail without a lookup when Graph refuses the create with <Status>' -ForEach @(
            # 400 on the create-with-owner request falls back to one plain create, which is refused too.
            @{ Status = 400; Creates = 2 }
            @{ Status = 409; Creates = 1 }
            # 429 means that Graph did no work, so the POST helper tries three more times.
            @{ Status = 429; Creates = 4 }
        ) {
            Mock Start-Sleep
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                $exception = [System.Exception]::new('Invalid request')
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $Status
                throw $exception
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].HttpStatus | Should -Be $Status
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 0 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups`?*' }
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times $Creates -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
        }
    }

    Context 'When the service principal owner is set in the create request' {
        BeforeEach {
            $script:spOwnerGroupDefs = @(
                @{
                    displayName                   = 'Windows Autopilot device preparation'
                    description                   = 'Autopilot prep group'
                    requiresServicePrincipalOwner = $true
                }
            )
            $script:createBodies = [System.Collections.Generic.List[object]]::new()
            $script:ownerAddCalls = 0
            $script:createErrors = @()
            $script:spLookupValue = @(@{ id = 'sp-id-123' })

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = $script:spLookupValue }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                $script:createBodies.Add($Body)
                $attempt = $script:createBodies.Count
                if ($script:createErrors.Count -ge $attempt -and $script:createErrors[$attempt - 1]) {
                    $exception = [System.Exception]::new('{"error":{"code":"Request_BadRequest","message":"refused"}}')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $script:createErrors[$attempt - 1]
                    throw $exception
                }
                return @{ id = 'new-group-id'; displayName = 'Windows Autopilot device preparation' }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/new-group-id/owners/$ref' } {
                $script:ownerAddCalls++
            }
        }

        It 'Should send the owner in the group POST body as owners@odata.bind with the service principal object id' {
            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $script:createBodies | Should -HaveCount 1
            $body = $script:createBodies[0]
            $body.ContainsKey('owners@odata.bind') | Should -BeTrue
            @($body['owners@odata.bind']) | Should -HaveCount 1
            @($body['owners@odata.bind'])[0] | Should -BeExactly 'https://graph.microsoft.com/v1.0/servicePrincipals/sp-id-123'
            $body.displayName | Should -BeExactly '[IHD] Windows Autopilot device preparation'
            $body.securityEnabled | Should -BeTrue
            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Id | Should -BeExactly 'new-group-id'
            $result[0].Status | Should -BeExactly 'Created with service principal owner'
        }

        It 'Should not call owners/$ref or sleep when the owner is set at creation' {
            $null = Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static'

            $script:ownerAddCalls | Should -Be 0
            Should -Invoke Start-Sleep -Times 0 -Exactly -Scope It
        }

        It 'Should create the group without an owner key when no service principal is available' {
            $script:spLookupValue = @()
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/servicePrincipals' } {
                throw 'service principal create refused'
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $script:createBodies | Should -HaveCount 1
            $script:createBodies[0].ContainsKey('owners@odata.bind') | Should -BeFalse
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Status | Should -BeExactly 'Created (SP owner not available)'
        }

        It 'Should create the group again without the owner and add the owner afterwards when the create-with-owner request is refused with <Status>' -ForEach @(
            @{ Status = 400 }
            @{ Status = 403 }
            @{ Status = 404 }
        ) {
            $script:createErrors = @($Status)

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $script:createBodies | Should -HaveCount 2
            $script:createBodies[0].ContainsKey('owners@odata.bind') | Should -BeTrue
            $script:createBodies[1].ContainsKey('owners@odata.bind') | Should -BeFalse
            $script:ownerAddCalls | Should -Be 1
            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Id | Should -BeExactly 'new-group-id'
            $result[0].Status | Should -BeExactly 'Created with service principal owner'
        }

        It 'Should look the group up instead of creating it a second time when the create-with-owner request fails with a server error' {
            $script:createErrors = @(500)
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups`?*' } {
                return @{ value = @() }
            }

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $script:createBodies | Should -HaveCount 1
            $script:ownerAddCalls | Should -Be 0
            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Failed'
            $result[0].Status | Should -BeLike 'Creation indeterminate*'
            Should -Invoke Invoke-MgGraphRequest -Scope It -Times 2 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups`?*' }
        }

        It 'Should report Failed when the create-with-owner request and the plain create are both refused' {
            $script:createErrors = @(400, 400)

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $script:createBodies | Should -HaveCount 2
            $script:ownerAddCalls | Should -Be 0
            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Failed'
            $result[0].HttpStatus | Should -Be 400
        }
    }

    Context 'When the create-with-owner request is refused and the owner add fails after the group was created' {
        BeforeEach {
            $script:spOwnerGroupDefs = @(
                @{
                    displayName                   = 'Windows Autopilot device preparation'
                    description                   = 'Autopilot prep group'
                    requiresServicePrincipalOwner = $true
                }
            )
            $script:ownerAddCalls = 0
            $script:ownerAddFailures = 0
            $script:ownerAddStatus = 404
            $script:groupCreateFails = $false
            # The create-with-owner request is refused, so the owner is added afterwards (the fallback).
            $script:createWithOwnerRefused = $true

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                return @{ value = @(@{ id = 'sp-id-123' }) }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                if ($script:groupCreateFails) {
                    $exception = [System.Exception]::new('{"error":{"code":"Request_BadRequest","message":"Invalid group"}}')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 400
                    throw $exception
                }
                if ($script:createWithOwnerRefused -and $Body.ContainsKey('owners@odata.bind')) {
                    $exception = [System.Exception]::new('{"error":{"code":"Request_BadRequest","message":"owners@odata.bind refused"}}')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 400
                    throw $exception
                }
                return @{ id = 'new-group-id'; displayName = 'Windows Autopilot device preparation' }
            }
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/new-group-id/owners/$ref' } {
                $script:ownerAddCalls++
                if ($script:ownerAddCalls -le $script:ownerAddFailures) {
                    $exception = [System.Exception]::new('{"error":{"code":"Request_ResourceNotFound","message":"Resource ''new-group-id'' does not exist or one of its queried reference-property objects are not present."}}')
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $script:ownerAddStatus
                    throw $exception
                }
            }
        }

        It 'Should retry the owner add after a 404 and report the group as created with its id' {
            $script:ownerAddFailures = 1

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Id | Should -BeExactly 'new-group-id'
            $result[0].Status | Should -BeExactly 'Created with service principal owner'
            $script:ownerAddCalls | Should -Be 2
            Should -Invoke Start-Sleep -Times 1 -Exactly -Scope It
            Should -Invoke Start-Sleep -Times 1 -Exactly -Scope It -ParameterFilter { $Seconds -eq 1 }
        }

        It 'Should retry the owner add after status <Status>' -ForEach @(
            @{ Status = 429 }
            @{ Status = 503 }
        ) {
            $script:ownerAddFailures = 2
            $script:ownerAddStatus = $Status

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static')

            $result[0].Status | Should -BeExactly 'Created with service principal owner'
            $script:ownerAddCalls | Should -Be 3
        }

        It 'Should report the group as created with its id and a warning when every owner add returns 404' {
            $script:ownerAddFailures = 99

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $result | Should -HaveCount 1
            $result[0].Name | Should -BeExactly '[IHD] Windows Autopilot device preparation'
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Id | Should -BeExactly 'new-group-id'
            $result[0].Status | Should -BeLike 'Created, but the service principal owner was not added: *Request_ResourceNotFound*'
            $result[0].PSObject.Properties.Name | Should -Not -Contain 'HttpStatus'
            $script:ownerAddCalls | Should -Be 4
            Should -Invoke Start-Sleep -Times 3 -Exactly -Scope It
            foreach ($expectedDelay in 1, 2, 4) {
                Should -Invoke Start-Sleep -Times 1 -Exactly -Scope It -ParameterFilter { $Seconds -eq $expectedDelay }
            }
            Should -Invoke Write-HydrationLog -Times 1 -Exactly -Scope It -ParameterFilter {
                $Level -eq 'Warning' -and $Message -like '*Windows Autopilot device preparation*owner was not added*'
            }
        }

        It 'Should not retry an owner add that fails with status 403, and still report the group as created' {
            $script:ownerAddFailures = 99
            $script:ownerAddStatus = 403

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Created'
            $result[0].Id | Should -BeExactly 'new-group-id'
            $result[0].Status | Should -BeLike 'Created, but the service principal owner was not added: *'
            $script:ownerAddCalls | Should -Be 1
            Should -Invoke Start-Sleep -Times 0 -Exactly -Scope It
        }

        It 'Should report Failed and add no owner when the group itself cannot be created' {
            $script:groupCreateFails = $true

            $result = @(Invoke-GroupBatchImport -GroupDefinitions $script:spOwnerGroupDefs -GroupType 'Static' -WarningAction SilentlyContinue)

            $result | Should -HaveCount 1
            $result[0].Action | Should -BeExactly 'Failed'
            $result[0].HttpStatus | Should -Be 400
            $result[0].PSObject.Properties.Name | Should -Not -Contain 'Id'
            $script:ownerAddCalls | Should -Be 0
        }
    }

    Context 'When handling WhatIf mode' {
        BeforeEach {
            $script:testGroupDefs = @(
                @{ displayName = 'Test Group'; description = 'Test'; membershipRule = '(device.deviceOSType -eq "Windows")' }
            )
        }

        It 'Should return WouldCreate action in WhatIf mode' {
            # Mock existence check - group doesn't exist
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic' -WhatIf

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'WouldCreate'
            $result[0].Status | Should -Be 'DryRun'
        }

        It 'Should not emit built-in WhatIf output in create mode' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
            }

            $stream = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic' -WhatIf 6>&1

            @($stream | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should -Be 0
        }

        It 'Should not make creation API calls in WhatIf mode' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    throw "Creation batch should not be called in WhatIf mode"
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $script:testGroupDefs -GroupType 'Dynamic' -WhatIf

            $result[0].Action | Should -Be 'WouldCreate'
        }
    }

    Context 'When handling errors' {
        BeforeEach {
            $script:testGroupDefs = @(
                @{ displayName = 'Test Group'; description = 'Test'; membershipRule = '(device.deviceOSType -eq "Windows")' }
            )
        }

        It 'Should let the SDK resend the read-only existence check' {
            Mock Invoke-HydrationGraphPost { throw 'stop after the first request' }

            $null = Invoke-GroupBatchImport -GroupDefinitions @(@{ displayName = 'Any Group'; description = 'x'; membershipRule = 'x' }) -GroupType 'Dynamic' -WarningAction SilentlyContinue

            Should -Invoke Invoke-HydrationGraphPost -Times 1 -Exactly -ParameterFilter { $AllowResend }
        }

        It 'Should handle existence check failures' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                return @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ message = 'Bad Request' } } }
                    )
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike '*Existence check failed*'
        }

        It 'Should handle creation failures' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 400; body = @{ error = @{ message = 'Invalid membership rule' } } }
                        )
                    }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike '*Creation failed*'
        }

        It 'Should handle 409 Conflict as race condition (group created between check and create)' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    return @{
                        responses = @(
                            @{ id = '1'; status = 409; body = @{ error = @{ message = 'Conflict' } } }
                        )
                    }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Group already exists (race condition)'
        }

        It 'Should not double-prefix Creation failed when batch create request is refused' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                }
                $exception = [System.Exception]::new('Bad Request')
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 400
                throw $exception
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic' -WarningAction SilentlyContinue

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike 'Creation failed: batch request refused:*'
            $result[0].Status | Should -Not -BeLike '*Create failed:*'
        }

        It 'Should handle batch request exception' {
            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                throw "Network error"
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].Status | Should -BeLike '*Batch*failed*'
        }
    }

    Context 'When batching requests' {
        It 'Should create all 25 groups when batching' {
            # Create 25 group definitions to test batching
            $manyGroupDefs = 1..25 | ForEach-Object {
                @{
                    displayName    = "Test Group $_"
                    description    = "Description $_"
                    membershipRule = "(device.deviceOSType -eq 'Windows')"
                }
            }

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }

                if ($bodyObj.requests[0].method -eq 'GET') {
                    # Existence check - return empty for all
                    $responses = $bodyObj.requests | ForEach-Object {
                        @{ id = $_.id; status = 200; body = @{ value = @() } }
                    }
                    return @{ responses = $responses }
                } else {
                    # Creation - return success for all
                    $responses = $bodyObj.requests | ForEach-Object {
                        @{ id = $_.id; status = 201; body = @{ id = "id-$($_.id)"; displayName = $_.body.displayName } }
                    }
                    return @{ responses = $responses }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $manyGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 25
            ($result | Where-Object { $_.Action -eq 'Created' }).Count | Should -Be 25
        }
    }

    Context 'When handling different Azure environments' {
        It 'Should use beta endpoint for batch requests' {
            Mock Get-MgContext {
                return @{ Environment = 'Global'; TenantId = '00000000-0000-0000-0000-000000000000' }
            }

            $testGroupDefs = @(
                @{ displayName = 'Test'; description = 'Test'; membershipRule = '(device.deviceOSType -eq "Windows")' }
            )

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like 'beta/*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @() } }) }
                } else {
                    return @{ responses = @(@{ id = '1'; status = 201; body = @{ id = 'id'; displayName = 'Test' } }) }
                }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $testGroupDefs -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            Should -Invoke Invoke-MgGraphRequest -ParameterFilter { $Uri -like 'beta/*$batch*' } -Times 2
        }
    }

    Context 'When handling special characters in group names' {
        It 'Should handle groups with special characters in display name' {
            $groupWithQuote = @(
                @{
                    displayName    = "Test's Group"
                    description    = 'Test description'
                    membershipRule = '(device.deviceOSType -eq "Windows")'
                }
            )

            Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*$batch*' } {
                param($Body)
                $bodyObj = if ($Body -is [string]) { $Body | ConvertFrom-Json } else { $Body }
                if ($bodyObj.requests[0].method -eq 'GET') {
                    # Verify the URL contains URL-encoded OData-escaped quote
                    $bodyObj.requests[0].url | Should -BeLike '*Test%27%27s%20Group*'
                    [System.Uri]::UnescapeDataString($bodyObj.requests[0].url) | Should -BeLike "*Test''s Group*"
                    return @{ responses = @(@{ id = '1'; status = 200; body = @{ value = @(@{ id = 'id'; displayName = "Test's Group" }) } }) }
                }
                return @{ responses = @() }
            }

            $result = Invoke-GroupBatchImport -GroupDefinitions $groupWithQuote -GroupType 'Dynamic'

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
        }
    }

    It 'Should ask for confirmation before it creates groups' {
        $tokens = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path "$PSScriptRoot/../../Private/Groups/Invoke-GroupBatchImport.ps1").Path, [ref]$tokens, [ref]$null)
        $prompts = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and "$($node.Member)" -eq 'ShouldProcess' }, $true))

        # Group delete, group create and service principal create
        $prompts | Should -HaveCount 3
    }
}
