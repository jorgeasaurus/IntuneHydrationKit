#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinAzureStorageFailure.ps1

    # Loads the web cmdlet assembly that defines HttpResponseException.
    $null = Get-Command -Name Invoke-WebRequest

    # ErrorDetails as Invoke-WebRequest gives it for an application/xml 403: indented XML without the declaration.
    function New-WebCmdletErrorRecord {
        param([int]$Status, [string]$HeaderCode, [string]$Detail)

        $response = [System.Net.Http.HttpResponseMessage]::new($Status)
        if ($HeaderCode) { $response.Headers.Add('x-ms-error-code', $HeaderCode) }
        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Status.", $response)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
            "`n<Error>`n  <Code>AuthenticationFailed</Code>`n  <Message>Server failed to authenticate the request.</Message>`n  <AuthenticationErrorDetail>$Detail</AuthenticationErrorDetail>`n</Error>"
        )
        return $record
    }
}

Describe 'Get-IntuneWinAzureStorageFailure' {
    It 'Should read the status and the x-ms-error-code header' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-WebCmdletErrorRecord -Status 403 -HeaderCode 'AuthenticationFailed' -Detail 'Signature did not match. String to sign used was rw')

        $result.StatusCode | Should -Be 403
        $result.AzureErrorCode | Should -BeExactly 'AuthenticationFailed'
        $result.AzureAuthDetail | Should -BeExactly 'signatureMismatch'
        $result.IsAuthenticationFailed | Should -BeTrue
        $result.IsAuthorizationFailure | Should -BeTrue
    }

    It 'Should fall back to the Code element when the header is missing' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-WebCmdletErrorRecord -Status 403 -Detail 'Signature not valid in the specified time frame: Start [x] - Expiry [y] - Current [z]')

        $result.AzureErrorCode | Should -BeExactly 'AuthenticationFailed'
        $result.AzureAuthDetail | Should -BeExactly 'timeWindow'
        $result.IsAuthenticationFailed | Should -BeTrue
    }

    It 'Should classify any other authentication detail as other' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-WebCmdletErrorRecord -Status 403 -HeaderCode 'AuthenticationFailed' -Detail 'Some new reason')

        $result.AzureAuthDetail | Should -BeExactly 'other'
    }

    It 'Should not mark an error without an HTTP response as an authorization failure' {
        $record = [System.Management.Automation.ErrorRecord]::new([System.TimeoutException]::new('timed out'), 'Timeout', 'OperationTimeout', $null)

        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord $record

        $result.StatusCode | Should -BeNullOrEmpty
        $result.AzureErrorCode | Should -Be ''
        $result.IsAuthorizationFailure | Should -BeFalse
        $result.IsAuthenticationFailed | Should -BeFalse
    }
}
