#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force
}

Describe 'Invoke-GraphBatchOperation result fields' {
    BeforeAll {
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Start-Sleep {} -ModuleName IntuneHydrationKit
    }

    Context 'A POST batch where one sub-response is a 400' {
        BeforeAll {
            $script:AgentMessage = '1003: The policy contains invalid conditions.'
            Mock Invoke-MgGraphRequest {
                @{
                    responses = @(
                        @{ id = '1'; status = 201; body = @{ id = 'ca-1' } }
                        @{
                            id     = '2'
                            status = 400
                            body   = @{ error = @{ code = 'BadRequest'; message = $script:AgentMessage; innerError = @{ code = 'InnerCode' } } }
                        }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $script:Results = InModuleScope IntuneHydrationKit {
                $items = @(
                    @{
                        Name     = '[IHD] Block legacy authentication'
                        Path     = Join-Path $script:TemplatesPath 'ConditionalAccess/Block legacy authentication.json'
                        BodyJson = '{"displayName":"[IHD] Block legacy authentication"}'
                        State    = 'disabled'
                    }
                    @{
                        Name         = '[IHD] Block all agent users from accessing resources'
                        TemplatePath = Join-Path $script:TemplatesPath 'ConditionalAccess/Block all agent users from accessing resources.json'
                        BodyJson     = '{"displayName":"[IHD] Block all agent users from accessing resources"}'
                        State        = 'disabled'
                    }
                )
                Invoke-GraphBatchOperation -Items $items -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy'
            }
            $script:Failed = $script:Results | Where-Object { $_.Name -eq '[IHD] Block all agent users from accessing resources' }
            $script:Created = $script:Results | Where-Object { $_.Name -eq '[IHD] Block legacy authentication' }
        }

        It 'Should report the item as Failed with the Graph message as Status, unchanged' {
            $script:Failed.Action | Should -BeExactly 'Failed'
            $script:Failed.Status | Should -BeExactly $script:AgentMessage
        }

        It 'Should keep the HTTP status and the top-level error code' {
            $script:Failed.HttpStatus | Should -Be 400
            $script:Failed.ErrorCode | Should -BeExactly 'BadRequest'
        }

        It 'Should give each item its TemplatePath, from TemplatePath or from Path' {
            $script:Failed.TemplatePath | Should -BeExactly 'ConditionalAccess/Block all agent users from accessing resources.json'
            $script:Created.TemplatePath | Should -BeExactly 'ConditionalAccess/Block legacy authentication.json'
        }

        It 'Should not add a status or code to a successful item' {
            $script:Created.Action | Should -BeExactly 'Created'
            $script:Created.PSObject.Properties.Name | Should -Not -Contain 'HttpStatus'
            $script:Created.PSObject.Properties.Name | Should -Not -Contain 'ErrorCode'
        }
    }

    Context 'A failed sub-response whose reason is in innerError.message' {
        BeforeAll {
            $script:GenericMessage = 'The server could not process the request because it is malformed or incorrect.'
            $script:AgentReason = '1003: The policy contains invalid conditions. Remove the unsupported application from the policy.'
            Mock Invoke-MgGraphRequest {
                # Keys are case-sensitive here, as they can be in a deserialized Graph response.
                $camelCase = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
                $camelCase['code'] = 'BadRequest'
                $camelCase['message'] = $script:GenericMessage
                $camelCase['innerError'] = @{ message = $script:AgentReason; 'request-id' = 'r1' }
                $lowerCase = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
                $lowerCase['code'] = 'BadRequest'
                $lowerCase['message'] = $script:GenericMessage
                $lowerCase['innererror'] = @{ message = $script:AgentReason }
                $requests = if ($Body -is [string]) { ($Body | ConvertFrom-Json).requests } else { $Body.requests }
                if (@($requests)[0].method -eq 'DELETE') {
                    return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = $camelCase } }) }
                }
                @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = $camelCase } }
                        @{ id = '2'; status = 400; body = @{ error = $lowerCase } }
                        @{ id = '3'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = $script:GenericMessage; innerError = @{ 'request-id' = 'r3' } } } }
                        @{ id = '4'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = $script:GenericMessage; innerError = @{ message = '' } } } }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $script:Results = InModuleScope IntuneHydrationKit {
                $items = foreach ($name in 'camelCase', 'lowerCase', 'no inner message', 'empty inner message') {
                    @{ Name = $name; BodyJson = "{`"displayName`":`"$name`"}" }
                }
                Invoke-GraphBatchOperation -Items @($items) -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy'
            }
            $script:DeleteResults = InModuleScope IntuneHydrationKit {
                Invoke-GraphBatchOperation -Items @(@{ Name = 'In use'; Id = 'policy-1' }) -Operation 'DELETE' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy' -MaxRetries 0
            }
        }

        It "Should use the inner message as Status when the key is '<Name>'" -ForEach @(
            @{ Name = 'camelCase' }
            @{ Name = 'lowerCase' }
        ) {
            $result = $script:Results | Where-Object Name -EQ $Name

            $result.Action | Should -BeExactly 'Failed'
            $result.Status | Should -BeExactly $script:AgentReason
            $result.HttpStatus | Should -Be 400
            $result.ErrorCode | Should -BeExactly 'BadRequest'
        }

        It "Should keep error.message as Status when innerError has '<Name>'" -ForEach @(
            @{ Name = 'no inner message' }
            @{ Name = 'empty inner message' }
        ) {
            ($script:Results | Where-Object Name -EQ $Name).Status | Should -BeExactly $script:GenericMessage
        }

        It 'Should use the inner message in the Status of a failed delete' {
            $script:DeleteResults | Should -HaveCount 1
            $script:DeleteResults[0].Action | Should -BeExactly 'Failed'
            $script:DeleteResults[0].Status | Should -BeExactly "Delete failed: $script:AgentReason"
        }
    }

    Context 'A DELETE batch with a 400 and a 404' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = '1001: The filter id is not valid' } } }
                        @{ id = '2'; status = 404; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Not found' } } }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $script:Results = InModuleScope IntuneHydrationKit {
                $items = @(
                    @{ Name = '[IHD] In use'; Id = 'filter-1' }
                    @{ Name = '[IHD] Gone'; Id = 'filter-2' }
                )
                Invoke-GraphBatchOperation -Items $items -Operation 'DELETE' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter' -MaxRetries 0
            }
        }

        It 'Should keep the status and code of a failed delete and leave its Status text as it was' {
            $result = $script:Results | Where-Object { $_.Name -eq '[IHD] In use' }

            $result.Action | Should -BeExactly 'Failed'
            $result.Status | Should -BeExactly 'Delete failed: 1001: The filter id is not valid'
            $result.HttpStatus | Should -Be 400
            $result.ErrorCode | Should -BeExactly 'BadRequest'
        }

        It 'Should keep the status and code of an item that was already deleted' {
            $result = $script:Results | Where-Object { $_.Name -eq '[IHD] Gone' }

            $result.Action | Should -BeExactly 'Skipped'
            $result.Status | Should -BeExactly 'Already deleted'
            $result.HttpStatus | Should -Be 404
            $result.ErrorCode | Should -BeExactly 'ResourceNotFound'
        }
    }

    Context 'A tenant refusal reported as Skipped' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                $requests = if ($Body -is [string]) { ($Body | ConvertFrom-Json).requests } else { $Body.requests }
                if (@($requests)[0].method -eq 'DELETE') {
                    return @{ responses = @(@{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = '5001: The filter is associated with existing assignments' } } }) }
                }
                @{
                    responses = @(@{
                            id     = '1'
                            status = 400
                            body   = @{ error = @{ code = 'BadRequest'; message = '1267: Cannot create or update Conditional Access policies that target agents. This capability requires a Microsoft Agent 365 or Microsoft 365 E7 license.' } }
                        })
                }
            } -ModuleName IntuneHydrationKit

            $script:CreateResult = InModuleScope IntuneHydrationKit {
                $item = @{
                    Name         = '[IHD] Block all agent users from accessing resources'
                    TemplatePath = Join-Path $script:TemplatesPath 'ConditionalAccess/Block all agent users from accessing resources.json'
                    BodyJson     = '{"displayName":"[IHD] Block all agent users from accessing resources"}'
                }
                Invoke-GraphBatchOperation -Items @($item) -Operation 'POST' -BaseUrl '/identity/conditionalAccess/policies' -ResultType 'ConditionalAccessPolicy'
            }
            $script:DeleteResult = InModuleScope IntuneHydrationKit {
                Invoke-GraphBatchOperation -Items @(@{ Name = '[IHD] In use'; Id = 'filter-1' }) -Operation 'DELETE' -BaseUrl '/deviceManagement/assignmentFilters' -ResultType 'DeviceFilter' -MaxRetries 0
            }
        }

        It 'Should keep the HTTP status, error code and TemplatePath on a skipped agent license refusal' {
            $script:CreateResult.Action | Should -BeExactly 'Skipped'
            $script:CreateResult.Status | Should -BeExactly 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
            $script:CreateResult.HttpStatus | Should -Be 400
            $script:CreateResult.ErrorCode | Should -BeExactly 'BadRequest'
            $script:CreateResult.TemplatePath | Should -BeExactly 'ConditionalAccess/Block all agent users from accessing resources.json'
        }

        It 'Should keep the HTTP status and error code on a skipped in-use filter delete' {
            $script:DeleteResult.Action | Should -BeExactly 'Skipped'
            $script:DeleteResult.Status | Should -BeLike 'Device filter is used by one or more assignments*'
            $script:DeleteResult.HttpStatus | Should -Be 400
            $script:DeleteResult.ErrorCode | Should -BeExactly 'BadRequest'
        }
    }
}
