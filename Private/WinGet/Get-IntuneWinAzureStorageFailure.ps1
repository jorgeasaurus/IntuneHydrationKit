function Get-IntuneWinAzureStorageFailure {
    <#
    .SYNOPSIS
        Reads the HTTP status and the Azure Storage error code from a failed Azure Storage request.
    .DESCRIPTION
        AzureAuthDetail is a closed set (signatureMismatch, timeWindow, other, or empty), so the
        raw AuthenticationErrorDetail text never reaches a log.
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

    $body = if ($ErrorRecord.ErrorDetails) { [string]$ErrorRecord.ErrorDetails.Message } else { '' }
    if (-not $azureErrorCode -and $body -match '<Code>([^<]+)</Code>') {
        $azureErrorCode = $Matches[1]
    }

    $azureAuthDetail = ''
    if ($body -match '(?s)<AuthenticationErrorDetail>(.*?)</AuthenticationErrorDetail>') {
        $azureAuthDetail = switch -Regex ($Matches[1]) {
            'Signature did not match' { 'signatureMismatch'; break }
            'time frame|expir|start time' { 'timeWindow'; break }
            default { 'other' }
        }
    }

    return [pscustomobject]@{
        StatusCode             = $statusCode
        AzureErrorCode         = $azureErrorCode
        AzureAuthDetail        = $azureAuthDetail
        IsAuthenticationFailed = $statusCode -eq 403 -and $azureErrorCode -ceq 'AuthenticationFailed'
        IsAuthorizationFailure = $statusCode -in 401, 403
    }
}
