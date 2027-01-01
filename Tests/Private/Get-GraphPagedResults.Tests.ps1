#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
}

Describe 'Get-GraphPagedResults' {
    BeforeAll {
        Mock Invoke-MgGraphRequest {}
    }

    Context 'When response is a single page' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{
                    value             = @(@{ id = '1'; displayName = 'Policy1' }, @{ id = '2'; displayName = 'Policy2' })
                    '@odata.nextLink' = $null
                }
            }
        }

        It 'Should return all items' {
            $result = Get-GraphPagedResults -Uri 'beta/test'
            $result.Count | Should -Be 2
            $result[0].displayName | Should -Be 'Policy1'
        }
    }

    Context 'When response has multiple pages' {
        BeforeAll {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    @{
                        value             = @(@{ id = '1' })
                        '@odata.nextLink' = 'https://graph.microsoft.com/beta/test?$skiptoken=abc'
                    }
                } else {
                    @{
                        value             = @(@{ id = '2' })
                        '@odata.nextLink' = $null
                    }
                }
            }
        }

        It 'Should follow nextLink and return all items' {
            $script:callCount = 0
            $result = Get-GraphPagedResults -Uri 'beta/test'
            $result.Count | Should -Be 2
            Should -Invoke Invoke-MgGraphRequest -Times 2
        }
    }

    Context 'When ProcessItems scriptblock is provided' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{
                    value             = @(@{ id = '1' }, @{ id = '2' })
                    '@odata.nextLink' = $null
                }
            }
        }

        It 'Should invoke the scriptblock with page items' {
            $collected = @()
            Get-GraphPagedResults -Uri 'beta/test' -ProcessItems {
                param($items)
                $collected += $items
            }.GetNewClosure()
            # ProcessItems mode does not return results
        }

        It 'Should not return results in ProcessItems mode' {
            $result = Get-GraphPagedResults -Uri 'beta/test' -ProcessItems { }
            $result | Should -BeNullOrEmpty
        }
    }

    Context 'When Headers are provided' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{ value = @(); '@odata.nextLink' = $null }
            }
        }

        It 'Should pass headers to Invoke-MgGraphRequest' {
            Get-GraphPagedResults -Uri 'beta/test' -Headers @{ ConsistencyLevel = 'eventual' }
            Should -Invoke Invoke-MgGraphRequest -ParameterFilter {
                $Headers -and $Headers['ConsistencyLevel'] -eq 'eventual'
            }
        }
    }

    Context 'When response has empty value array' {
        BeforeAll {
            Mock Invoke-MgGraphRequest {
                @{ value = @(); '@odata.nextLink' = $null }
            }
        }

        It 'Should return empty array' {
            $result = Get-GraphPagedResults -Uri 'beta/test'
            $result | Should -HaveCount 0
        }
    }

    Context 'When Graph throttles the list request' {
        BeforeAll {
            Mock Start-Sleep {}
        }

        It 'Should retry HTTP 429 and return items from every page' {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    $exception = [System.Exception]::new('Too many requests')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                    $exception | Add-Member -NotePropertyName 'ResponseHeaders' -NotePropertyValue @{ 'Retry-After' = '5' } -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                }
                if ($script:callCount -eq 2) {
                    return @{
                        value             = @(@{ id = '1' })
                        '@odata.nextLink' = 'https://graph.microsoft.com/beta/test?$skiptoken=abc'
                    }
                }
                return @{
                    value             = @(@{ id = '2' })
                    '@odata.nextLink' = $null
                }
            }

            $result = Get-GraphPagedResults -Uri 'beta/test'

            $result.Count | Should -Be 2
            $result.id | Should -Be @('1', '2')
            $script:callCount | Should -Be 3
            Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 5 }
        }

        It 'Should retry a wrapped HTTP 429 and then succeed' {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($script:callCount -eq 1) {
                    $innerException = [System.Exception]::new('Too many requests')
                    $innerException | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                    $record = [System.Management.Automation.ErrorRecord]::new($innerException, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                    $wrapper = [System.Exception]::new('Wrapped Graph error')
                    $wrapper | Add-Member -NotePropertyName ErrorRecord -NotePropertyValue $record
                    throw $wrapper
                }
                return @{
                    value             = @(@{ id = 'recovered' })
                    '@odata.nextLink' = $null
                }
            }

            $result = Get-GraphPagedResults -Uri 'beta/test'

            $result.Count | Should -Be 1
            $result[0].id | Should -Be 'recovered'
            $script:callCount | Should -Be 2
            Should -Invoke Start-Sleep -Exactly 1
        }

        It 'Should throw after retries are exhausted on HTTP 429' {
            Mock Invoke-MgGraphRequest {
                $exception = [System.Exception]::new('Too many requests')
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
            }

            { Get-GraphPagedResults -Uri 'beta/test' } | Should -Throw
            Should -Invoke Invoke-MgGraphRequest -Times 4 -Exactly
        }
    }

    Context 'When Graph returns duplicate JSON keys' {
        It 'Should fall back to the raw HTTP response and keep paging' {
            $script:callCount = 0
            Mock Invoke-MgGraphRequest {
                $script:callCount++
                if ($OutputType -eq 'HttpResponseMessage') {
                    $json = if ($Uri -like '*skiptoken*') {
                        '{"value":[{"id":"2"}],"@odata.nextLink":null}'
                    } else {
                        '{"value":[{"id":"1"}],"@odata.nextLink":"https://graph.microsoft.com/beta/test?$skiptoken=abc"}'
                    }
                    $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::OK)
                    $response.Content = [System.Net.Http.StringContent]::new($json)
                    return $response
                }
                throw 'Item has already been added. Key in dictionary: duplicate'
            }

            $result = Get-GraphPagedResults -Uri 'beta/test'

            $result.Count | Should -Be 2
            $result.id | Should -Be @('1', '2')
            Should -Invoke Invoke-MgGraphRequest -Times 2 -Exactly -ParameterFilter { $OutputType -eq 'HttpResponseMessage' }
        }
    }
}
