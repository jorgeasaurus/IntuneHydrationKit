#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-GraphErrorRecord {
        param(
            [System.Net.HttpStatusCode]$StatusCode,
            [string]$Details,
            [string]$ExceptionMessage = 'Graph request failed'
        )

        $exception = [System.Exception]::new($ExceptionMessage)
        if ($StatusCode) {
            $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $StatusCode }) -Force
        }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'GraphError', 'NotSpecified', $null)
        if ($Details) {
            $errorRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Details)
        }

        return $errorRecord
    }
}

Describe 'Get-GraphErrorDetail' {
    It 'Should return the status, the top-level error code and the Get-GraphErrorMessage text' {
        $errorRecord = New-GraphErrorRecord -StatusCode BadRequest -Details '{"error":{"code":"BadRequest","message":"1267: Cannot create or update Conditional Access policies that target agents.","innerError":{"code":"InnerCode"}}}'

        $detail = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
            [pscustomobject]@{
                Detail  = Get-GraphErrorDetail -ErrorRecord $ErrorRecord
                Message = Get-GraphErrorMessage -ErrorRecord $ErrorRecord
            }
        }

        $detail.Detail.HttpStatus | Should -Be 400
        $detail.Detail.ErrorCode | Should -BeExactly 'BadRequest'
        $detail.Detail.Message | Should -BeExactly $detail.Message
    }

    It 'Should read the error code when the request and headers come before the JSON body' {
        $details = "POST https://graph.microsoft.com/beta/deviceManagement/deviceEnrollmentConfigurations`nHTTP/1.1 403 Forbidden`nrequest-id: 1`n`n" +
        '{"error":{"code":"Forbidden","message":"Application is not authorized to perform this operation."}}'
        $errorRecord = New-GraphErrorRecord -StatusCode Forbidden -Details $details

        $detail = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
            Get-GraphErrorDetail -ErrorRecord $ErrorRecord
        }

        $detail.HttpStatus | Should -Be 403
        $detail.ErrorCode | Should -BeExactly 'Forbidden'
    }

    It 'Should return null status and code for an error that is not a Graph response' {
        $errorRecord = New-GraphErrorRecord -ExceptionMessage 'Cannot find path'

        $detail = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
            Get-GraphErrorDetail -ErrorRecord $ErrorRecord
        }

        $detail.HttpStatus | Should -BeNullOrEmpty
        $detail.ErrorCode | Should -BeNullOrEmpty
        $detail.Message | Should -BeExactly 'Cannot find path'
    }

    It 'Should return a null code when the body has no error object' {
        $errorRecord = New-GraphErrorRecord -StatusCode BadGateway -Details '{"message":"upstream failed"}'

        $detail = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $errorRecord } {
            Get-GraphErrorDetail -ErrorRecord $ErrorRecord
        }

        $detail.HttpStatus | Should -Be 502
        $detail.ErrorCode | Should -BeNullOrEmpty
    }

    It 'Should read status and code from a Graph error record that a wrapper rethrew inside its exception' {
        $inner = New-GraphErrorRecord -StatusCode Conflict -Details '{"error":{"code":"Conflict","message":"Already exists"}}'
        $exception = [System.Management.Automation.RuntimeException]::new('Wrapped', $null, $inner)
        $outer = [System.Management.Automation.ErrorRecord]::new($exception, 'Wrapped', 'NotSpecified', $null)

        $detail = InModuleScope IntuneHydrationKit -Parameters @{ ErrorRecord = $outer } {
            Get-GraphErrorDetail -ErrorRecord $ErrorRecord
        }

        $detail.HttpStatus | Should -Be 409
        $detail.ErrorCode | Should -BeExactly 'Conflict'
    }
}
