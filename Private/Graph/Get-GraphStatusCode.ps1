function Get-GraphStatusCode {
    <#
    .SYNOPSIS
        Extracts an HTTP status code from a Graph-related error record
    .DESCRIPTION
        Looks for status code information across the common exception shapes returned by
        Invoke-MgGraphRequest and returns the integer HTTP status code when available.
    #>
    [CmdletBinding()]
    [OutputType([Nullable[int]])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $exception = $ErrorRecord.Exception
    if ($null -eq $exception) {
        return $null
    }

    $statusCandidates = [System.Collections.Generic.List[object]]::new()
    foreach ($propertyName in @('ResponseStatusCode', 'StatusCode')) {
        $prop = $exception.PSObject.Properties[$propertyName]
        if ($prop) {
            $statusCandidates.Add($prop.Value)
        }
    }

    $responseProp = $exception.PSObject.Properties['Response']
    if ($responseProp -and $null -ne $responseProp.Value) {
        $responseStatusProp = $responseProp.Value.PSObject.Properties['StatusCode']
        if ($responseStatusProp) {
            $statusCandidates.Add($responseStatusProp.Value)
        }
    }

    foreach ($candidate in $statusCandidates) {
        if ($null -eq $candidate) {
            continue
        }

        if ($candidate -is [int] -or $candidate.GetType().IsEnum) {
            return [int]$candidate
        }

        $parsedStatus = 0
        if ([int]::TryParse([string]$candidate, [ref]$parsedStatus)) {
            return $parsedStatus
        }
    }

    return $null
}
