function Get-IntuneWinAzureStorageFailure {
    <#
    .SYNOPSIS
        Reads the HTTP status and the Azure Storage error code from a failed Azure Storage request.
    .DESCRIPTION
        AzureAuthDetail is a closed set (signedIdentifierNotFound, signatureMismatch, timeWindow, other,
        or empty when no detail is present), so the raw AuthenticationErrorDetail text never reaches a log.
        pwsh 7 gives the 403 body in one of two forms. With a UTF-8 BOM it is U+FEFF and the XML text
        without tags, and the detail is the text after the Time:<timestamp>Z token. Without a BOM it is XML.
    .PARAMETER ErrorRecord
        Error record from Invoke-WebRequest or Invoke-RestMethod.
    .OUTPUTS
        PSCustomObject with StatusCode, AzureErrorCode, AzureAuthDetail, IsAuthenticationFailed and IsAuthorizationFailure.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $response = $ErrorRecord.Exception.Response
    $statusCode = if ($response -and $null -ne $response.StatusCode) { [int]$response.StatusCode } else { $null }

    $azureErrorCode = ''
    $headerValues = $null
    if ($response -and $response.Headers -and $response.Headers.TryGetValues('x-ms-error-code', [ref]$headerValues)) {
        $azureErrorCode = [string]@($headerValues)[0]
    }

    $body = if ($ErrorRecord.ErrorDetails) { ([string]$ErrorRecord.ErrorDetails.Message).Trim([char]0xFEFF, ' ', "`t", "`r", "`n") } else { '' }
    if (-not $azureErrorCode) {
        if ($body -match '<Code>([^<]+)</Code>') {
            $azureErrorCode = $Matches[1]
        } elseif ($body -cmatch '^AuthenticationFailed') {
            $azureErrorCode = 'AuthenticationFailed'
        }
    }

    $detailText = if ($body -match '(?s)<AuthenticationErrorDetail>(.*?)</AuthenticationErrorDetail>') {
        $Matches[1]
    } elseif ($body -notmatch '<' -and $body -match '(?s)Time:\d{4}-\d{2}-\d{2}T[\d:.]+Z(.*)$') {
        $Matches[1].Trim()
    } else {
        ''
    }
    $azureAuthDetail = switch -Regex ($detailText) {
        '^$' { ''; break }
        'SAS identifier cannot be found' { 'signedIdentifierNotFound'; break }
        'Signature did not match' { 'signatureMismatch'; break }
        'time frame|expir|start time' { 'timeWindow'; break }
        default { 'other' }
    }

    return [pscustomobject]@{
        StatusCode             = $statusCode
        AzureErrorCode         = $azureErrorCode
        AzureAuthDetail        = $azureAuthDetail
        IsAuthenticationFailed = $statusCode -eq 403 -and $azureErrorCode -ceq 'AuthenticationFailed'
        IsAuthorizationFailure = $statusCode -in 401, 403
    }
}
