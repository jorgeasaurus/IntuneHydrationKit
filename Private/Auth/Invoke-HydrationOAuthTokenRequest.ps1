function Invoke-HydrationOAuthTokenRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$AuthorityHost,

        [Parameter(Mandatory)]
        [string]$TenantId,

        [Parameter(Mandatory)]
        [hashtable]$Body
    )

    $tokenUri = "$($AuthorityHost.TrimEnd('/'))/$TenantId/oauth2/v2.0/token"
    try {
        Invoke-RestMethod -Method POST -Uri $tokenUri -Body $Body -ContentType 'application/x-www-form-urlencoded' -ErrorAction Stop
    } catch {
        # The exception says only "400 (Bad Request)". The reason (AADSTS...) is in the response body.
        $reason = try {
            $_.ErrorDetails.Message | ConvertFrom-Json -ErrorAction Stop
        } catch {
            Write-Verbose "Could not parse OAuth error response body as JSON: $($_.Exception.Message)"
            $null
        }
        if (-not $reason.error) {
            throw
        }
        throw [System.Exception]::new("Microsoft refused the token request: $($reason.error) - $($reason.error_description)", $_.Exception)
    }
}
