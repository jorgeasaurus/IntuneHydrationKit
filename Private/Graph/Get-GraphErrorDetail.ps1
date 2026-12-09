function Get-GraphErrorDetail {
    <#
    .SYNOPSIS
        Returns the HTTP status, the top-level error code and the message of a failed Graph call.
    .DESCRIPTION
        Message is the text Get-GraphErrorMessage returns, so result Status texts do not change.
        ErrorCode is error.code of the JSON body, read from the first '{' to the last '}' of the
        error details because Invoke-MgGraphRequest can put the request and headers before the body.
    .OUTPUTS
        PSCustomObject with HttpStatus, ErrorCode and Message. HttpStatus and ErrorCode can be null.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    # A wrapper can rethrow the Graph error inside its exception; read status and code from that record.
    $source = $ErrorRecord
    foreach ($exception in @($ErrorRecord.Exception, $ErrorRecord.Exception.InnerException)) {
        if ($exception -and $exception.PSObject.Properties['ErrorRecord'] -and $exception.ErrorRecord -is [System.Management.Automation.ErrorRecord] -and
            -not [object]::ReferenceEquals($exception.ErrorRecord, $ErrorRecord)) {
            $source = $exception.ErrorRecord
            break
        }
    }

    $rawMessage = if ($source.ErrorDetails -and $source.ErrorDetails.Message) {
        $source.ErrorDetails.Message
    } else {
        $source.Exception.Message
    }

    $errorCode = $null
    $bodyStart = "$rawMessage".IndexOf('{')
    $bodyEnd = "$rawMessage".LastIndexOf('}')
    if ($bodyStart -ge 0 -and $bodyEnd -gt $bodyStart) {
        try {
            $body = $rawMessage.Substring($bodyStart, $bodyEnd - $bodyStart + 1) | ConvertFrom-Json -ErrorAction Stop
            if ($body.error.code -is [string]) {
                $errorCode = $body.error.code
            }
        } catch {
            Write-Verbose "Graph error details are not JSON: $($_.Exception.Message)"
        }
    }

    return [pscustomobject]@{
        HttpStatus = Get-GraphStatusCode -ErrorRecord $source
        ErrorCode  = $errorCode
        Message    = Get-GraphErrorMessage -ErrorRecord $ErrorRecord
    }
}
