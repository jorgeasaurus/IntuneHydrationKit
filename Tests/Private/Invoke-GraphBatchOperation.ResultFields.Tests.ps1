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
            $script:AgentMessage = '1267: Cannot create or update Conditional Access policies that target agents. Contact your administrator.'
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

    Context 'A DELETE batch with a 400 and a 404' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{
                    responses = @(
                        @{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = '5001: The filter is in use' } } }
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
            $result.Status | Should -BeExactly 'Delete failed: 5001: The filter is in use'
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
}
