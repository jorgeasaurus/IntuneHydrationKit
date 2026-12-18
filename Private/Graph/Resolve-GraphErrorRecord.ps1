function Resolve-GraphErrorRecord {
    <#
    .SYNOPSIS
        Unwraps a nested Graph ErrorRecord when a wrapper rethrows an inner Graph error.
    .DESCRIPTION
        Returns the original ErrorRecord when it already carries an HTTP status code.
        Otherwise checks Exception.ErrorRecord and Exception.InnerException.ErrorRecord
        for a distinct inner ErrorRecord, preferring one with an HTTP status code.
    .OUTPUTS
        System.Management.Automation.ErrorRecord
    #>
    [CmdletBinding()]
    [OutputType([System.Management.Automation.ErrorRecord])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    if ($null -ne (Get-GraphStatusCode -ErrorRecord $ErrorRecord)) {
        return $ErrorRecord
    }

    $fallbackRecord = $null
    $innerException = if ($ErrorRecord.Exception) { $ErrorRecord.Exception.InnerException } else { $null }
    foreach ($exception in @($ErrorRecord.Exception, $innerException)) {
        if ($exception -and
            $exception.PSObject.Properties['ErrorRecord'] -and
            $exception.ErrorRecord -is [System.Management.Automation.ErrorRecord] -and
            -not [object]::ReferenceEquals($exception.ErrorRecord, $ErrorRecord)) {
            $candidateRecord = $exception.ErrorRecord
            if ($null -ne (Get-GraphStatusCode -ErrorRecord $candidateRecord)) {
                return $candidateRecord
            }
            if ($null -eq $fallbackRecord) {
                $fallbackRecord = $candidateRecord
            }
        }
    }

    if ($null -ne $fallbackRecord) {
        return $fallbackRecord
    }

    return $ErrorRecord
}
