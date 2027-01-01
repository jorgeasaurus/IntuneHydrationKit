function Invoke-HydrationGraphRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')]
        [string]$Method,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Uri,

        [Parameter()]
        [AllowNull()]
        [object]$Body,

        [Parameter()]
        [string]$ContentType = 'application/json',

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2,

        # For a POST that adds an object to a collection: after a 5xx or lost response, look for the object
        # and send the create again only when it is absent (Invoke-HydrationGraphCreate).
        [Parameter()]
        [switch]$Create,

        # Disable transient 429/5xx retries for callers that manage their own retry/polling or expect single-attempt behavior.
        [Parameter()]
        [switch]$NoRetry
    )

    function Resolve-GraphUri {
        param(
            [Parameter(Mandatory)]
            [string]$RawUri
        )

        if ([string]::IsNullOrWhiteSpace($RawUri)) {
            return $RawUri
        }

        if ($RawUri -match '^https?://') {
            $graphEndpoint = if ($script:GraphEndpoint) {
                $script:GraphEndpoint.TrimEnd('/')
            } else {
                (Get-HydrationGraphEnvironmentInfo -Environment 'Global').Endpoint.TrimEnd('/')
            }

            if ($RawUri.StartsWith($graphEndpoint, [System.StringComparison]::OrdinalIgnoreCase)) {
                return ($RawUri.Substring($graphEndpoint.Length)).TrimStart('/')
            }

            return $RawUri
        }

        return $RawUri.TrimStart('/')
    }

    function Get-GraphUriForLogging {
        param(
            [Parameter(Mandatory)]
            [string]$RawUri
        )

        $uriSegments = $RawUri -split '\?', 2
        if ($uriSegments.Count -eq 1) {
            return $uriSegments[0]
        }

        $queryKeys = foreach ($pair in ($uriSegments[1] -split '&')) {
            if ([string]::IsNullOrWhiteSpace($pair)) {
                continue
            }

            $queryPair = $pair -split '=', 2
            '{0}=...' -f $queryPair[0]
        }

        return '{0}?{1}' -f $uriSegments[0], ($queryKeys -join '&')
    }

    function Get-GraphBodySummary {
        param(
            [Parameter()]
            [AllowNull()]
            [object]$Value,

            [Parameter()]
            [string]$ResolvedContentType
        )

        if ($null -eq $Value) {
            return 'Body=None'
        }

        if ($Value -is [string]) {
            return "Body=String(Length=$($Value.Length), ContentType='$ResolvedContentType')"
        }

        if ($Value -is [System.Collections.IDictionary]) {
            $bodyKeys = @($Value.Keys)
            return "Body=Dictionary(KeyCount=$($bodyKeys.Count), Keys='$((@($bodyKeys | Select-Object -First 8)) -join ', ')')"
        }

        $propertyNames = @($Value.PSObject.Properties.Name)
        if ($propertyNames.Count -gt 0) {
            return "Body=Object(Type='$($Value.GetType().FullName)', PropertyCount=$($propertyNames.Count), Properties='$((@($propertyNames | Select-Object -First 8)) -join ', ')')"
        }

        return "Body=Object(Type='$($Value.GetType().FullName)')"
    }

    function Get-RetryDelay {
        param(
            [Parameter(Mandatory)]
            [System.Management.Automation.ErrorRecord]$ErrorRecord,

            [Parameter(Mandatory)]
            [int]$Attempt,

            [Parameter(Mandatory)]
            [int]$BaseDelaySeconds
        )

        $retryAfterSeconds = Get-HydrationBatchRetryAfterSeconds -ErrorRecord $ErrorRecord
        if ($null -ne $retryAfterSeconds -and $retryAfterSeconds -gt 0) {
            return $retryAfterSeconds
        }

        return $BaseDelaySeconds * [Math]::Pow(2, $Attempt - 1)
    }

    $resolvedUri = Resolve-GraphUri -RawUri $Uri
    $uriForLogging = Get-GraphUriForLogging -RawUri $resolvedUri
    $invokeParams = @{
        Method      = $Method
        Uri         = $resolvedUri
        ErrorAction = 'Stop'
    }

    if ($PSBoundParameters.ContainsKey('Body')) {
        if ($Body -is [string]) {
            $invokeParams['Body'] = $Body
            if ($ContentType) {
                $invokeParams['ContentType'] = $ContentType
            }
        } else {
            $invokeParams['Body'] = $Body
        }
    }

    $bodySummary = Get-GraphBodySummary -Value $Body -ResolvedContentType $ContentType
    Write-Debug "Invoking Graph request Method='$Method', Uri='$uriForLogging', $bodySummary."

    if ($Create) {
        if ($NoRetry) {
            throw [System.ArgumentException]::new('The -NoRetry switch cannot be combined with -Create.')
        }
        if ($Method -ne 'POST') {
            throw "-Create needs -Method POST, not '$Method'."
        }
        $createParams = $invokeParams.Clone()
        $createParams.Remove('Method')
        return Invoke-HydrationGraphCreate @createParams -MaxRetries $MaxRetries -RetryDelaySeconds $RetryDelaySeconds
    }

    # MaxRetries means retries after the initial attempt.
    $effectiveMaxRetries = if ($NoRetry) { 0 } else { $MaxRetries }
    for ($attempt = 0; $attempt -le $effectiveMaxRetries; $attempt++) {
        try {
            if ($Method -eq 'POST') {
                $postParams = $invokeParams.Clone()
                $postParams.Remove('Method')
                return Invoke-HydrationGraphPost @postParams -MaxThrottleRetries 0
            }
            $null = Update-HydrationGraphTokenIfNeeded
            return Invoke-MgGraphRequest @invokeParams
        } catch {
            $graphErrorRecord = Resolve-GraphErrorRecord -ErrorRecord $_
            $statusCode = Get-GraphStatusCode -ErrorRecord $graphErrorRecord
            # Never retry POST after a 5xx response: the outcome is indeterminate and Graph may have
            # already done the work. -Create, handled above, checks the tenant first.
            $isRetryableStatusCode = $null -ne $statusCode -and (
                $statusCode -eq 429 -or (
                    $Method -ne 'POST' -and $statusCode -ge 500 -and $statusCode -lt 600
                )
            )
            $attemptNumber = $attempt + 1
            Write-Debug "Graph request failed Method='$Method', Uri='$uriForLogging', StatusCode='$statusCode', Attempt=$attemptNumber, MaxRetries=$effectiveMaxRetries, Retryable=$isRetryableStatusCode, Error='$($_.Exception.Message)'."
            if (-not $isRetryableStatusCode -or $attempt -ge $effectiveMaxRetries) {
                throw
            }

            $retryNumber = $attempt + 1
            $delaySeconds = Get-RetryDelay -ErrorRecord $graphErrorRecord -Attempt $retryNumber -BaseDelaySeconds $RetryDelaySeconds
            Write-Verbose "Graph request failed with HTTP $statusCode. Retrying in $delaySeconds second(s) (retry $retryNumber of $effectiveMaxRetries)."
            Start-Sleep -Seconds $delaySeconds
        }
    }
}
