function ConvertFrom-HydrationJwtPayload {
    <#
    .SYNOPSIS
        Decodes the JSON payload of a JWT access token without network calls.
    .DESCRIPTION
        Splits a dot-delimited JWT string, converts the URL-safe Base64 payload segment,
        and deserializes its UTF-8 JSON body. Returns $null for opaque or malformed tokens.
    .OUTPUTS
        PSCustomObject or $null
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter()]
        [AllowNull()]
        [string]$AccessToken
    )

    if ([string]::IsNullOrWhiteSpace($AccessToken)) {
        return $null
    }

    $tokenParts = $AccessToken -split '\.'
    if ($tokenParts.Count -lt 2) {
        return $null
    }

    $payload = $tokenParts[1].Replace('-', '+').Replace('_', '/')
    switch ($payload.Length % 4) {
        2 { $payload += '==' }
        3 { $payload += '=' }
        0 { }
        default { return $null }
    }

    try {
        $payloadJson = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload))
        return ($payloadJson | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        Write-Verbose "Failed to decode JWT payload: $($_.Exception.Message)"
        return $null
    }
}
