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

    # ErrorDetails as pwsh 7 gives it for an Azure Storage 403 body with a UTF-8 BOM: U+FEFF, then the XML text without tags.
    function New-TagStrippedErrorRecord {
        param([string]$HeaderCode, [string]$Detail)

        $response = [System.Net.Http.HttpResponseMessage]::new(403)
        if ($HeaderCode) { $response.Headers.Add('x-ms-error-code', $HeaderCode) }
        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 403.', $response)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
            [char]0xFEFF + "AuthenticationFailedServer failed to authenticate the request. Make sure the value of Authorization header is formed correctly including the signature.`nRequestId:11111111-2222-3333-4444-555555555555`nTime:2026-12-08T22:00:00.0000000Z$Detail"
        )
        return $record
    }

    $script:SasIdentifierDetail = 'SAS identifier cannot be found for specified signed identifier'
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

    It 'Should classify the tag-stripped text form as signedIdentifierNotFound' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-TagStrippedErrorRecord -HeaderCode 'AuthenticationFailed' -Detail $script:SasIdentifierDetail)

        $result.AzureErrorCode | Should -BeExactly 'AuthenticationFailed'
        $result.AzureAuthDetail | Should -BeExactly 'signedIdentifierNotFound'
        $result.IsAuthenticationFailed | Should -BeTrue
    }

    It 'Should classify the XML form as signedIdentifierNotFound' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-WebCmdletErrorRecord -Status 403 -HeaderCode 'AuthenticationFailed' -Detail $script:SasIdentifierDetail)

        $result.AzureAuthDetail | Should -BeExactly 'signedIdentifierNotFound'
    }

    It 'Should classify signatureMismatch and timeWindow in the text form' {
        (Get-IntuneWinAzureStorageFailure -ErrorRecord (New-TagStrippedErrorRecord -HeaderCode 'AuthenticationFailed' -Detail 'Signature did not match. String to sign used was rw')).AzureAuthDetail | Should -BeExactly 'signatureMismatch'
        (Get-IntuneWinAzureStorageFailure -ErrorRecord (New-TagStrippedErrorRecord -HeaderCode 'AuthenticationFailed' -Detail 'Signed expiry time [x] must be after signed start time [y]')).AzureAuthDetail | Should -BeExactly 'timeWindow'
    }

    It 'Should return an empty detail when the text form has no detail after Time' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-TagStrippedErrorRecord -HeaderCode 'AuthenticationFailed' -Detail '')

        $result.AzureAuthDetail | Should -BeExactly ''
    }

    It 'Should read AuthenticationFailed from the text form when the header is missing' {
        $result = Get-IntuneWinAzureStorageFailure -ErrorRecord (New-TagStrippedErrorRecord -Detail $script:SasIdentifierDetail)

        $result.AzureErrorCode | Should -BeExactly 'AuthenticationFailed'
        $result.IsAuthenticationFailed | Should -BeTrue
    }

    It 'Should never return the raw detail text' {
        $details = @($script:SasIdentifierDetail, 'Signature did not match. String to sign used was rw', 'Signature not valid in the specified time frame', 'Some new reason with sig=SECRETSIG', '')
        $records = @(
            foreach ($detail in $details) {
                New-TagStrippedErrorRecord -HeaderCode 'AuthenticationFailed' -Detail $detail
                New-WebCmdletErrorRecord -Status 403 -HeaderCode 'AuthenticationFailed' -Detail $detail
            }
        )

        foreach ($record in $records) {
            (Get-IntuneWinAzureStorageFailure -ErrorRecord $record).AzureAuthDetail | Should -BeIn @('signedIdentifierNotFound', 'signatureMismatch', 'timeWindow', 'other', '')
        }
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
