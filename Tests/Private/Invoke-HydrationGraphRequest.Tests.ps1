#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Get-HydrationGraphEnvironmentInfo.ps1
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
}

Describe 'Invoke-HydrationGraphRequest' {
    BeforeAll {
        $script:GraphEndpoint = 'https://graph.microsoft.us'
        Mock Start-Sleep {}
    }

    Context 'URI normalization' {
        It 'Should trim the configured Graph endpoint from absolute URIs' {
            Mock Invoke-MgGraphRequest { @{ ok = $true } }

            $null = Invoke-HydrationGraphRequest -Method GET -Uri 'https://graph.microsoft.us/beta/deviceAppManagement/mobileApps'

            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter {
                $Uri -eq 'beta/deviceAppManagement/mobileApps'
            }
        }

        It 'Should fall back to the Global Graph endpoint when GraphEndpoint is unset' {
            Mock Invoke-MgGraphRequest { @{ ok = $true } }
            $previousEndpoint = $script:GraphEndpoint
            try {
                $script:GraphEndpoint = $null
                $null = Invoke-HydrationGraphRequest -Method GET -Uri 'https://graph.microsoft.com/beta/deviceAppManagement/mobileApps'
            } finally {
                $script:GraphEndpoint = $previousEndpoint
            }

            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter {
                $Uri -eq 'beta/deviceAppManagement/mobileApps'
            }
        }

        It 'Should preserve relative URIs' {
            Mock Invoke-MgGraphRequest { @{ ok = $true } }

            $null = Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps'

            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter {
                $Uri -eq 'beta/deviceAppManagement/mobileApps'
            }
        }
    }

    Context 'Body handling' {
        It 'Should pass JSON strings with content type through unchanged' {
            Mock Invoke-MgGraphRequest { @{ ok = $true } }

            $null = Invoke-HydrationGraphRequest -Method POST -Uri 'beta/deviceAppManagement/mobileApps' -Body '{"displayName":"Test"}'

            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -ParameterFilter {
                $Body -eq '{"displayName":"Test"}' -and $ContentType -eq 'application/json'
            }
        }
    }

    Context 'Retry behavior' {
        It 'Should not retry a 400 that says <Message>' -ForEach @(
            @{ Message = "SAS renewal can not be started until status for SAS request or prior a renewal has transitioned to 'Success'." }
            @{ Message = 'The mobile app content cannot be updated before the first content version is committed.' }
        ) {
            Mock Invoke-MgGraphRequest {
                $exception = [System.Exception]::new($Message)
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 400 -Force
                throw [System.Management.Automation.ErrorRecord]::new($exception, 'BadRequest', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
            }

            { Invoke-HydrationGraphRequest -Method POST -Uri 'beta/deviceAppManagement/mobileApps/app-1' -Body @{} } | Should -Throw "*$Message*"

            Should -Invoke Invoke-MgGraphRequest -Exactly 1
        }

        It 'Should not retry POST on HTTP <StatusCode> server failures to avoid duplicate creation' -ForEach @(
            @{ StatusCode = 500 }
            @{ StatusCode = 502 }
            @{ StatusCode = 503 }
            @{ StatusCode = 504 }
        ) {
            Mock Invoke-MgGraphRequest {
                $exception = [System.Exception]::new("Server failure $StatusCode")
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue $StatusCode -Force
                throw [System.Management.Automation.ErrorRecord]::new($exception, 'ServerFailure', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
            }

            { Invoke-HydrationGraphRequest -Method POST -Uri 'beta/deviceAppManagement/mobileApps' -Body @{ displayName = 'Test App' } -MaxRetries 3 -RetryDelaySeconds 1 } |
                Should -Throw "*Server failure $StatusCode*"

            Should -Invoke Invoke-MgGraphRequest -Exactly 1 -Scope It
            Should -Invoke Start-Sleep -Exactly 0 -Scope It
        }

        It 'Should still retry POST on HTTP 429 throttling' {
            $script:attemptCount = 0
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                if ($script:attemptCount -eq 1) {
                    $exception = [System.Exception]::new('Too many requests')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                    $exception | Add-Member -NotePropertyName 'ResponseHeaders' -NotePropertyValue @{ 'Retry-After' = '5' } -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                }

                return @{ id = 'app-created' }
            }

            $result = Invoke-HydrationGraphRequest -Method POST -Uri 'beta/deviceAppManagement/mobileApps' -Body @{ displayName = 'Test App' } -RetryDelaySeconds 1

            $result.id | Should -Be 'app-created'
            $script:attemptCount | Should -Be 2
            Should -Invoke Start-Sleep -Exactly 1 -Scope It -ParameterFilter { $Seconds -eq 5 }
        }

        It 'Should retry idempotent <Method> requests on HTTP 503 server failures' -ForEach @(
            @{ Method = 'GET' }
            @{ Method = 'PUT' }
            @{ Method = 'PATCH' }
            @{ Method = 'DELETE' }
        ) {
            $script:attemptCount = 0
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                if ($script:attemptCount -eq 1) {
                    $exception = [System.Exception]::new('Transient failure')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'TransientFailure', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                }

                return @{ id = 'success' }
            }

            $result = Invoke-HydrationGraphRequest -Method $Method -Uri 'beta/deviceAppManagement/mobileApps/app-1' -RetryDelaySeconds 1

            $result.id | Should -Be 'success'
            $script:attemptCount | Should -Be 2
            Should -Invoke Start-Sleep -Exactly 1 -Scope It -ParameterFilter { $Seconds -eq 1 }
        }

        It 'Should retry transient server failures' {
            $script:attemptCount = 0
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                if ($script:attemptCount -eq 1) {
                    $exception = [System.Exception]::new('Transient failure')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'TransientFailure', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                    throw $errorRecord
                }

                return @{ id = 'success' }
            }

            $result = Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps' -RetryDelaySeconds 1

            $result.id | Should -Be 'success'
            $script:attemptCount | Should -Be 2
            Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 1 }
        }

        It 'Should interpret MaxRetries as retries after the initial attempt' {
            $script:attemptCount = 0
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                $exception = [System.Exception]::new('Transient failure')
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'TransientFailure', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                throw $errorRecord
            }

            { Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps' -MaxRetries 1 -RetryDelaySeconds 1 } | Should -Throw

            $script:attemptCount | Should -Be 2
            Should -Invoke Start-Sleep -Exactly 1 -Scope It
        }

        It 'Should honor Retry-After headers when present' {
            $script:attemptCount = 0
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                if ($script:attemptCount -eq 1) {
                    $exception = [System.Exception]::new('Too many requests')
                    $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
                    $exception | Add-Member -NotePropertyName 'ResponseHeaders' -NotePropertyValue @{ 'Retry-After' = '7' } -Force
                    $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'Throttle', [System.Management.Automation.ErrorCategory]::LimitsExceeded, $null)
                    throw $errorRecord
                }

                return @{ id = 'success' }
            }

            $null = Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps'

            Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 7 }
        }

        It 'Should rethrow non-retryable failures' {
            Mock Invoke-MgGraphRequest {
                $exception = [System.Exception]::new('Forbidden')
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 403 -Force
                $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'Forbidden', [System.Management.Automation.ErrorCategory]::PermissionDenied, $null)
                throw $errorRecord
            }

            { Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps' } | Should -Throw
            Should -Invoke Start-Sleep -Exactly 0 -Scope It
        }

        It 'Should treat status code 0 as a resolved non-retryable status' {
            Mock Invoke-MgGraphRequest {
                $innerException = [System.Exception]::new('Nested retryable')
                $innerException | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                $innerErrorRecord = [System.Management.Automation.ErrorRecord]::new($innerException, 'NestedRetryable', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)

                $outerException = [System.Exception]::new('Proxy status', $innerException)
                $zeroStatusException = [System.Exception]::new('Status zero')
                $zeroStatusException | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 0 -Force
                $zeroStatusRecord = [System.Management.Automation.ErrorRecord]::new($zeroStatusException, 'StatusZero', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                $outerException | Add-Member -NotePropertyName 'ErrorRecord' -NotePropertyValue $zeroStatusRecord -Force
                $innerException | Add-Member -NotePropertyName 'ErrorRecord' -NotePropertyValue $innerErrorRecord -Force

                throw [System.Management.Automation.ErrorRecord]::new($outerException, 'Outer', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
            }

            { Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps' } | Should -Throw
            Should -Invoke Start-Sleep -Exactly 0 -Scope It
        }

        It 'Should not retry transient failures when -NoRetry is specified and should invoke token refresh internally' {
            $script:attemptCount = 0
            Mock Update-HydrationGraphTokenIfNeeded { $false }
            Mock Invoke-MgGraphRequest {
                $script:attemptCount++
                $exception = [System.Exception]::new('Transient failure')
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                throw [System.Management.Automation.ErrorRecord]::new($exception, 'TransientFailure', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
            }

            { Invoke-HydrationGraphRequest -Method GET -Uri 'beta/deviceAppManagement/mobileApps' -NoRetry } | Should -Throw

            $script:attemptCount | Should -Be 1
            Should -Invoke Start-Sleep -Exactly 0 -Scope It
            Should -Invoke Update-HydrationGraphTokenIfNeeded -Exactly 1 -Scope It
        }

        It 'Should throw ArgumentException when -NoRetry is combined with -Create' {
            Mock Invoke-HydrationGraphCreate { }
            Mock Invoke-MgGraphRequest { }

            {
                Invoke-HydrationGraphRequest -Method POST -Uri 'beta/groups' -Body '{}' -Create -NoRetry
            } | Should -Throw '*cannot be combined with -Create*'

            Should -Invoke Invoke-HydrationGraphCreate -Exactly 0 -Scope It
            Should -Invoke Invoke-MgGraphRequest -Exactly 0 -Scope It
        }
    }
}
