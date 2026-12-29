function Invoke-HydrationGraphCreate {
    <#
    .SYNOPSIS
        Creates one Graph object and checks the tenant when the response does not tell whether it was created
    .DESCRIPTION
        Sends the POST through Invoke-HydrationGraphPost. After a 5xx response or a lost response, looks for the
        object by the name in the body (Resolve-HydrationUnknownCreate) and returns it when it exists. Only after
        HTTP 503, and only when the object is absent, the create is sent again. Every other outcome throws the
        Graph error, with a note that Get-GraphErrorMessage adds to its text.

        Use it only for a POST that adds an object to a collection. Actions such as commit or renewUpload go
        through Invoke-HydrationGraphRequest.
    .PARAMETER Uri
        Graph URI of the collection.
    .PARAMETER Body
        Request body: a JSON string, a dictionary or an object.
    .PARAMETER ContentType
        Content type of a string body.
    .PARAMETER OutputType
        Output type, as for Invoke-MgGraphRequest.
    .PARAMETER Recovered
        Set to $true when the object was found by the lookup. Nothing then proves that Graph applied the whole
        body, for example owners@odata.bind.
    .PARAMETER MaxRetries
        Retries after the first attempt.
    .PARAMETER RetryDelaySeconds
        Base delay when Graph sends no Retry-After. Doubles with each retry.
    .EXAMPLE
        $policy = Invoke-HydrationGraphCreate -Uri 'beta/deviceManagement/configurationPolicies' -Body $policyJson
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [object]$Body,

        [Parameter()]
        [string]$ContentType,

        [Parameter()]
        [string]$OutputType,

        [Parameter()]
        [ref]$Recovered,

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2
    )

    $postParams = @{ Uri = $Uri; Body = $Body; ErrorAction = 'Stop' }
    foreach ($name in 'ContentType', 'OutputType') {
        if ($PSBoundParameters.ContainsKey($name)) {
            $postParams[$name] = $PSBoundParameters[$name]
        }
    }
    if ($Recovered) { $Recovered.Value = $false }

    for ($retriesUsed = 0; ; $retriesUsed++) {
        try {
            return Invoke-HydrationGraphPost @postParams
        } catch {
            $createError = $_
        }

        $graphError = Resolve-GraphErrorRecord -ErrorRecord $createError
        $statusCode = Get-GraphStatusCode -ErrorRecord $graphError
        if ($null -ne $statusCode -and ($statusCode -lt 500 -or $statusCode -ge 600)) {
            throw $createError
        }

        if (Test-HydrationCreateResendable -StatusCode $statusCode -Body $Body -RetriesUsed $retriesUsed -MaxRetries $MaxRetries) {
            $delaySeconds = Get-HydrationBatchRetryAfterSeconds -ErrorRecord $graphError
            if (-not $delaySeconds) {
                $delaySeconds = $RetryDelaySeconds * [Math]::Pow(2, $retriesUsed)
            }
            Start-Sleep -Seconds $delaySeconds
        }

        $statusText = if ($null -ne $statusCode) { "HTTP $statusCode" } else { 'no response' }
        Write-Verbose "POST '$Uri' ended with $statusText. Looking for the object in the tenant."
        $decision = Resolve-HydrationUnknownCreate -Uri $Uri -Creates @([pscustomobject]@{ Body = $Body; StatusCode = $statusCode }) -RetriesUsed $retriesUsed -MaxRetries $MaxRetries
        if ($decision.Action -eq 'Recovered') {
            Write-Verbose "POST '$Uri' created the object despite the error (id '$($decision.Object.id)')."
            if ($Recovered) { $Recovered.Value = $true }
            return $decision.Object
        }
        if ($decision.Action -eq 'Fail') {
            $graphError.Exception.Data['HydrationCreateNote'] = $decision.Note
            throw $createError
        }
        Write-Verbose "The object is not in the tenant. Sending the create again (retry $($retriesUsed + 1) of $MaxRetries)."
    }
}
