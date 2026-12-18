function Test-GraphResourceNotFound {
    <#
    .SYNOPSIS
        Tests whether a Microsoft Graph error or batch response means the target resource is missing or already deleted.
    .DESCRIPTION
        Returns $true for HTTP 404 (any error code) and for HTTP 400 with Graph error code
        'ResourceNotFound' (returned by Intune endpoints such as configurationPolicies and
        compliancePolicies for deleted IDs). Returns $false for all other HTTP statuses and
        for HTTP 400 responses with any other error code so validation, permission (403), and
        server (5xx) errors are never masked.
    .PARAMETER ErrorRecord
        ErrorRecord thrown by Invoke-MgGraphRequest, Invoke-HydrationGraphRequest, or Invoke-RestMethod.
    .PARAMETER Response
        Sub-response object from a Microsoft Graph $batch response (with status and optional body.error.code).
    .PARAMETER StatusCode
        HTTP status code to evaluate directly.
    .PARAMETER ErrorCode
        Top-level Graph error code associated with StatusCode.
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding(DefaultParameterSetName = 'ErrorRecord')]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ErrorRecord')]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter(Mandatory, ParameterSetName = 'Response')]
        [AllowNull()]
        [object]$Response,

        [Parameter(Mandatory, ParameterSetName = 'StatusCode')]
        [AllowNull()]
        [Nullable[int]]$StatusCode,

        [Parameter(ParameterSetName = 'StatusCode')]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ErrorCode
    )

    function Get-ResponseProperty {
        param(
            [AllowNull()]
            [object]$InputObject,

            [Parameter(Mandatory)]
            [string]$Name
        )

        if ($null -eq $InputObject) {
            return $null
        }

        if ($InputObject -is [System.Collections.IDictionary]) {
            foreach ($key in $InputObject.Keys) {
                if ([string]::Equals([string]$key, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return $InputObject[$key]
                }
            }
            return $null
        }

        $property = $InputObject.PSObject.Properties[$Name]
        if ($property) {
            return $property.Value
        }

        return $null
    }

    $resolvedStatus = $null
    $resolvedErrorCode = $null

    switch ($PSCmdlet.ParameterSetName) {
        'ErrorRecord' {
            $detail = Get-GraphErrorDetail -ErrorRecord $ErrorRecord
            $resolvedStatus = $detail.HttpStatus
            $resolvedErrorCode = $detail.ErrorCode
        }
        'Response' {
            if ($null -eq $Response) {
                return $false
            }

            $rawStatus = Get-ResponseProperty -InputObject $Response -Name 'status'
            if ($null -ne $rawStatus) {
                if ($rawStatus -is [int] -or $rawStatus.GetType().IsEnum) {
                    $resolvedStatus = [int]$rawStatus
                } else {
                    $parsedStatus = 0
                    if ([int]::TryParse([string]$rawStatus, [ref]$parsedStatus)) {
                        $resolvedStatus = $parsedStatus
                    }
                }
            }

            $body = Get-ResponseProperty -InputObject $Response -Name 'body'
            $graphError = Get-ResponseProperty -InputObject $body -Name 'error'
            $rawCode = Get-ResponseProperty -InputObject $graphError -Name 'code'
            if ($rawCode -is [string]) {
                $resolvedErrorCode = $rawCode
            }
        }
        'StatusCode' {
            $resolvedStatus = $StatusCode
            $resolvedErrorCode = $ErrorCode
        }
    }

    if ($resolvedStatus -eq 404) {
        return $true
    }

    if ($resolvedStatus -eq 400 -and
        [string]::Equals($resolvedErrorCode, 'ResourceNotFound', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }

    return $false
}
