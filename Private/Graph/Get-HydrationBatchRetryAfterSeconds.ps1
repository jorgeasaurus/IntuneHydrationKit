function Get-HydrationBatchRetryAfterSeconds {
    <#
    .SYNOPSIS
        Extracts a retry delay in seconds from response headers, response body, or an ErrorRecord.
    .DESCRIPTION
        Supports integer seconds, millisecond headers (x-ms-retry-after-ms), HTTP-date Retry-After
        values, dictionary/PSObject/HttpResponseHeaders collections, and Graph batch error bodies.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [object]$Headers,

        [Parameter()]
        [object]$Body,

        [Parameter()]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    function Resolve-RetryAfterHeaderValue {
        param(
            [Parameter(Mandatory)]
            [object]$HeaderCollection,

            [Parameter(Mandatory)]
            [string]$HeaderName
        )

        if ($HeaderCollection -is [System.Collections.IDictionary]) {
            if ($HeaderCollection.Contains($HeaderName)) {
                return $HeaderCollection[$HeaderName]
            }
            return $null
        }

        if ($HeaderCollection -is [System.Net.Http.Headers.HttpHeaders]) {
            $values = $null
            if ($HeaderCollection.TryGetValues($HeaderName, [ref]$values)) {
                return @($values)[0]
            }
            return $null
        }

        if ($HeaderCollection.PSObject -and $HeaderCollection.PSObject.Properties[$HeaderName]) {
            return $HeaderCollection.$HeaderName
        }

        return $null
    }

    function ConvertTo-RetryAfterSeconds {
        param(
            [Parameter()]
            [object]$RawValue,

            [Parameter()]
            [switch]$IsMilliseconds
        )

        if ($null -eq $RawValue) {
            return $null
        }

        $text = ([string]$RawValue).Trim()
        if ([string]::IsNullOrWhiteSpace($text)) {
            return $null
        }

        $parsedValue = 0
        if ([int]::TryParse($text, [ref]$parsedValue) -and $parsedValue -gt 0) {
            if ($IsMilliseconds) {
                return [int][Math]::Ceiling($parsedValue / 1000)
            }

            return $parsedValue
        }

        if (-not $IsMilliseconds) {
            $parsedDate = [DateTimeOffset]::MinValue
            if ([DateTimeOffset]::TryParse($text, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedDate)) {
                $deltaSeconds = [int][Math]::Ceiling(($parsedDate - [DateTimeOffset]::UtcNow).TotalSeconds)
                if ($deltaSeconds -gt 0) {
                    return $deltaSeconds
                }
            }
        }

        return $null
    }

    $headerCollections = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $Headers) {
        $headerCollections.Add($Headers)
    }
    if ($null -ne $ErrorRecord -and $null -ne $ErrorRecord.Exception) {
        foreach ($candidate in @(
                $ErrorRecord.Exception.ResponseHeaders,
                $ErrorRecord.Exception.Response.Headers,
                $ErrorRecord.Exception.Headers
            )) {
            if ($null -ne $candidate) {
                $headerCollections.Add($candidate)
            }
        }
    }

    $headerCandidates = @('Retry-After', 'retry-after', 'x-ms-retry-after-ms', 'X-Ms-Retry-After-Ms')
    foreach ($headerCollection in $headerCollections) {
        foreach ($headerName in $headerCandidates) {
            $headerValue = Resolve-RetryAfterHeaderValue -HeaderCollection $headerCollection -HeaderName $headerName
            $seconds = ConvertTo-RetryAfterSeconds -RawValue $headerValue -IsMilliseconds:($headerName -like '*-ms')
            if ($null -ne $seconds) {
                return $seconds
            }
        }
    }

    $retryAfterCandidates = @(
        $Body.error.innerError.retryAfterSeconds,
        $Body.error.innerError.retryAfter,
        $Body.error.details.retryAfterSeconds,
        $Body.error.details.retryAfter
    )
    foreach ($candidate in $retryAfterCandidates) {
        $seconds = ConvertTo-RetryAfterSeconds -RawValue $candidate
        if ($null -ne $seconds) {
            return $seconds
        }
    }

    return $null
}
