function Invoke-HydrationGraphPost {
    <#
    .SYNOPSIS
        Sends one Graph POST that is never resent after a 5xx response
    .DESCRIPTION
        The Microsoft Graph SDK resends any request, POST included, after HTTP 429, 503 and 504 (three times by
        default) before Invoke-MgGraphRequest returns. A 503 or 504 does not prove that Graph created nothing, so
        a resend can create a duplicate. This helper turns the SDK resend off for the call and retries only 429,
        which Graph answers before it does any work. Every other error goes to the caller. To create an object,
        use Invoke-HydrationGraphCreate, which checks whether the object exists before it sends the create again.
    .PARAMETER Uri
        Graph URI, as for Invoke-MgGraphRequest.
    .PARAMETER Body
        Request body, as for Invoke-MgGraphRequest.
    .PARAMETER ContentType
        Content type of a string body.
    .PARAMETER OutputType
        Output type, as for Invoke-MgGraphRequest.
    .PARAMETER MaxThrottleRetries
        Retries after HTTP 429. Use 0 when the caller has its own retry loop.
    .PARAMETER RetryDelaySeconds
        Base delay when Graph sends no Retry-After. Doubles with each retry.
    .PARAMETER AllowResend
        Leaves the SDK resend on. Only for a POST that creates nothing, such as a batch of GET requests.
    .EXAMPLE
        Invoke-HydrationGraphPost -Uri 'beta/groups' -Body $groupBody
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter()]
        [object]$Body,

        [Parameter()]
        [string]$ContentType,

        [Parameter()]
        [string]$OutputType,

        [Parameter()]
        [ValidateRange(0, 10)]
        [int]$MaxThrottleRetries = 3,

        [Parameter()]
        [ValidateRange(0, 60)]
        [int]$RetryDelaySeconds = 2,

        [Parameter()]
        [switch]$AllowResend
    )

    $requestParams = @{ Method = 'POST'; Uri = $Uri; ErrorAction = 'Stop' }
    foreach ($name in 'Body', 'ContentType', 'OutputType') {
        if ($PSBoundParameters.ContainsKey($name)) {
            $requestParams[$name] = $PSBoundParameters[$name]
        }
    }

    if (-not $AllowResend) {
        $previousMaxRetry = (Get-MgRequestContext).MaxRetry
        $null = Set-MgRequestContext -MaxRetry 0
    }
    try {
        for ($attempt = 0; ; $attempt++) {
            try {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                return Invoke-MgGraphRequest @requestParams
            } catch {
                $graphErrorRecord = Resolve-GraphErrorRecord -ErrorRecord $_
                if ($attempt -ge $MaxThrottleRetries -or (Get-GraphStatusCode -ErrorRecord $graphErrorRecord) -ne 429) {
                    throw
                }

                $delaySeconds = Get-HydrationBatchRetryAfterSeconds -ErrorRecord $graphErrorRecord
                if (-not $delaySeconds -or $delaySeconds -le 0) {
                    $delaySeconds = $RetryDelaySeconds * [Math]::Pow(2, $attempt)
                }
                Write-Verbose "Graph throttled the request. Retrying in $delaySeconds second(s) (retry $($attempt + 1) of $MaxThrottleRetries)."
                Start-Sleep -Seconds $delaySeconds
            }
        }
    } finally {
        if (-not $AllowResend) {
            $null = Set-MgRequestContext -MaxRetry $previousMaxRetry
        }
    }
}
