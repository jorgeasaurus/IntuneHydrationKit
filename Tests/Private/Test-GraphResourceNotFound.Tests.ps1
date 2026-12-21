#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-GraphErrorRecord {
        param(
            [Nullable[System.Net.HttpStatusCode]]$StatusCode,
            [string]$Details,
            [string]$ExceptionMessage = 'Graph request failed',
            [switch]$UseResponseStatusCodeProperty
        )

        $exception = [System.Exception]::new($ExceptionMessage)
        if ($null -ne $StatusCode) {
            if ($UseResponseStatusCodeProperty) {
                $exception | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue ([int]$StatusCode) -Force
            } else {
                $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $StatusCode }) -Force
            }
        }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'GraphError', 'NotSpecified', $null)
        if ($Details) {
            $errorRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Details)
        }

        return $errorRecord
    }
}

Describe 'Test-GraphResourceNotFound' {
    Context 'ErrorRecord parameter set' {
        It 'Should return true for HTTP 404 with <Label>' -ForEach @(
            @{ Label = 'NotFound error code'; Details = '{"error":{"code":"NotFound","message":"Resource does not exist"}}' }
            @{ Label = 'Request_ResourceNotFound error code'; Details = '{"error":{"code":"Request_ResourceNotFound","message":"Resource does not exist"}}' }
            @{ Label = 'ResourceNotFound error code'; Details = '{"error":{"code":"ResourceNotFound","message":"Resource not found"}}' }
            @{ Label = 'empty body'; Details = '' }
        ) {
            $errorRecord = New-GraphErrorRecord -StatusCode NotFound -Details $Details

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeTrue
        }

        It 'Should return true for HTTP 404 using ResponseStatusCode property' {
            $errorRecord = New-GraphErrorRecord -StatusCode NotFound -UseResponseStatusCodeProperty

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeTrue
        }

        It 'Should return true for HTTP 400 with error.code ResourceNotFound (<Label>)' -ForEach @(
            @{ Label = 'exact casing'; Details = '{"error":{"code":"ResourceNotFound","message":"An error has occurred"}}' }
            @{ Label = 'case-insensitive casing'; Details = '{"error":{"code":"resourcenotfound","message":"An error has occurred"}}' }
            @{ Label = 'HTTP headers preceding JSON body'; Details = "GET https://graph.microsoft.com/beta/deviceManagement/configurationPolicies/id`nHTTP/1.1 400 Bad Request`n`n{`"error`":{`"code`":`"ResourceNotFound`",`"message`":`"Not found`"}}" }
        ) {
            $errorRecord = New-GraphErrorRecord -StatusCode BadRequest -Details $Details

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeTrue
        }

        It 'Should return true when JSON error body is in Exception.Message with HTTP 400 ResourceNotFound' {
            $errorRecord = New-GraphErrorRecord -StatusCode BadRequest -ExceptionMessage '{"error":{"code":"ResourceNotFound","message":"Not found"}}'

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeTrue
        }

        It 'Should unwrap nested Graph ErrorRecords' {
            $inner = New-GraphErrorRecord -StatusCode BadRequest -Details '{"error":{"code":"ResourceNotFound","message":"Not found"}}'
            $wrapper = [System.Management.Automation.RuntimeException]::new('Wrapped Graph error', $null, $inner)
            $outer = [System.Management.Automation.ErrorRecord]::new($wrapper, 'Wrapped', 'NotSpecified', $null)

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $outer } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeTrue
        }

        It 'Should return false for non-ResourceNotFound HTTP 400 errors (<Label>)' -ForEach @(
            @{ Label = 'BadRequest error code'; Details = '{"error":{"code":"BadRequest","message":"Invalid property"}}' }
            @{ Label = 'InvalidRequest error code'; Details = '{"error":{"code":"InvalidRequest","message":"Validation failed"}}' }
            @{ Label = 'BadRequest whose message mentions ResourceNotFound'; Details = '{"error":{"code":"BadRequest","message":"Validation error: ResourceNotFound in referenced setting"}}' }
            @{ Label = 'no error code in JSON'; Details = '{"error":{"message":"Invalid request"}}' }
            @{ Label = 'no error object in JSON'; Details = '{"message":"Bad request"}' }
            @{ Label = 'empty body'; Details = '' }
        ) {
            $errorRecord = New-GraphErrorRecord -StatusCode BadRequest -Details $Details

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeFalse
        }

        It 'Should return false for HTTP <Status> errors even if code is ResourceNotFound' -ForEach @(
            @{ Status = [System.Net.HttpStatusCode]::Unauthorized; Code = 'InvalidAuthenticationToken' }
            @{ Status = [System.Net.HttpStatusCode]::Forbidden; Code = 'Forbidden' }
            @{ Status = [System.Net.HttpStatusCode]::Conflict; Code = 'Conflict' }
            @{ Status = [System.Net.HttpStatusCode]::TooManyRequests; Code = 'TooManyRequests' }
            @{ Status = [System.Net.HttpStatusCode]::InternalServerError; Code = 'InternalServerError' }
            @{ Status = [System.Net.HttpStatusCode]::InternalServerError; Code = 'ResourceNotFound' }
            @{ Status = [System.Net.HttpStatusCode]::ServiceUnavailable; Code = 'ServiceUnavailable' }
            @{ Status = [System.Net.HttpStatusCode]::GatewayTimeout; Code = 'UnknownError' }
        ) {
            $errorRecord = New-GraphErrorRecord -StatusCode $Status -Details (@{ error = @{ code = $Code; message = 'Error' } } | ConvertTo-Json -Compress)

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeFalse
        }

        It 'Should return false when ErrorRecord has no HTTP status code even if message says 404 NotFound' {
            $errorRecord = New-GraphErrorRecord -ExceptionMessage '404 NotFound ResourceNotFound'

            $result = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
                Test-GraphResourceNotFound -ErrorRecord $ErrorRecord
            }

            $result | Should -BeFalse
        }

        It 'Should work cleanly under Set-StrictMode -Version Latest' {
            $result = & {
                Set-StrictMode -Version Latest
                . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
                . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
                . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
                . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
                . $PSScriptRoot/../../Private/Graph/Test-GraphResourceNotFound.ps1

                $r400Rnf = Test-GraphResourceNotFound -ErrorRecord (New-GraphErrorRecord -StatusCode BadRequest -Details '{"error":{"code":"ResourceNotFound","message":"gone"}}')
                $r400NoError = Test-GraphResourceNotFound -ErrorRecord (New-GraphErrorRecord -StatusCode BadRequest -Details '{"message":"plain"}')
                $r404 = Test-GraphResourceNotFound -ErrorRecord (New-GraphErrorRecord -StatusCode NotFound)
                $rNoStatus = Test-GraphResourceNotFound -ErrorRecord (New-GraphErrorRecord -ExceptionMessage 'boom')
                $rBatchNoError = Test-GraphResourceNotFound -Response ([pscustomobject]@{ status = 400; body = [pscustomobject]@{ message = 'no error prop' } })

                return @($r400Rnf, $r400NoError, $r404, $rNoStatus, $rBatchNoError)
            }

            $result | Should -Be @($true, $false, $true, $false, $false)
        }
    }

    Context 'Response parameter set (batch sub-responses)' {
        It 'Should return <Expected> for batch response <Label>' -ForEach @(
            @{ Label = '404 hashtable'; Response = @{ id = '1'; status = 404; body = @{ error = @{ code = 'NotFound'; message = 'Not found' } } }; Expected = $true }
            @{ Label = '404 with null body'; Response = @{ id = '1'; status = 404; body = $null }; Expected = $true }
            @{ Label = '400 ResourceNotFound hashtable'; Response = @{ id = '1'; status = 400; body = @{ error = @{ code = 'ResourceNotFound'; message = 'Not found' } } }; Expected = $true }
            @{ Label = '400 ResourceNotFound PSCustomObject'; Response = [pscustomobject]@{ id = '1'; status = 400; body = [pscustomobject]@{ error = [pscustomobject]@{ code = 'ResourceNotFound' } } }; Expected = $true }
            @{ Label = '400 ResourceNotFound with string status'; Response = @{ id = '1'; status = '400'; body = @{ error = @{ code = 'ResourceNotFound' } } }; Expected = $true }
            @{ Label = '400 BadRequest'; Response = @{ id = '1'; status = 400; body = @{ error = @{ code = 'BadRequest'; message = 'Invalid' } } }; Expected = $false }
            @{ Label = '400 missing error body'; Response = @{ id = '1'; status = 400; body = $null }; Expected = $false }
            @{ Label = '403 Forbidden'; Response = @{ id = '1'; status = 403; body = @{ error = @{ code = 'Forbidden' } } }; Expected = $false }
            @{ Label = '500 InternalServerError'; Response = @{ id = '1'; status = 500; body = @{ error = @{ code = 'InternalServerError' } } }; Expected = $false }
            @{ Label = '500 with ResourceNotFound code'; Response = @{ id = '1'; status = 500; body = @{ error = @{ code = 'ResourceNotFound' } } }; Expected = $false }
            @{ Label = '204 No Content'; Response = @{ id = '1'; status = 204; body = $null }; Expected = $false }
            @{ Label = 'null response'; Response = $null; Expected = $false }
        ) {
            $result = InModuleScope IntuneHydrationKit -Parameters @{ Response = $Response } {
                Test-GraphResourceNotFound -Response $Response
            }

            $result | Should -Be $Expected
        }
    }

    Context 'StatusCode parameter set' {
        It 'Should return <Expected> for status=<StatusCode> code=<ErrorCode>' -ForEach @(
            @{ StatusCode = 404; ErrorCode = $null; Expected = $true }
            @{ StatusCode = 404; ErrorCode = 'NotFound'; Expected = $true }
            @{ StatusCode = 400; ErrorCode = 'ResourceNotFound'; Expected = $true }
            @{ StatusCode = 400; ErrorCode = 'resourcenotfound'; Expected = $true }
            @{ StatusCode = 400; ErrorCode = 'BadRequest'; Expected = $false }
            @{ StatusCode = 400; ErrorCode = $null; Expected = $false }
            @{ StatusCode = 403; ErrorCode = 'Forbidden'; Expected = $false }
            @{ StatusCode = 500; ErrorCode = 'ResourceNotFound'; Expected = $false }
            @{ StatusCode = $null; ErrorCode = 'ResourceNotFound'; Expected = $false }
        ) {
            $result = InModuleScope IntuneHydrationKit -Parameters @{ StatusCode = $StatusCode; ErrorCode = $ErrorCode } {
                Test-GraphResourceNotFound -StatusCode $StatusCode -ErrorCode $ErrorCode
            }

            $result | Should -Be $Expected
        }
    }
}
