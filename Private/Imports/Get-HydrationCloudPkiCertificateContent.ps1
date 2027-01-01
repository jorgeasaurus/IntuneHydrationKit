function Get-HydrationCloudPkiCertificateContent {
    <#
    .SYNOPSIS
        Returns the base64 DER content of a Cloud PKI CA certificate from its download URL
    .DESCRIPTION
        The certificateDownloadUrl of a Cloud PKI certification authority holds the public CA certificate,
        either as a data URI (data:application/x-x509-ca-cert;base64,...) or as an HTTPS URL. The function
        reads the certificate, accepts DER or PEM, checks that it parses as an X.509 certificate, and returns
        the DER bytes as base64 for the trustedRootCertificate property of a trusted certificate profile.
        Data URIs come from the authenticated Graph response. HTTPS downloads follow redirects one hop at a
        time and reject any HTTP target before it is requested. Every certificate is rejected when its SHA-1
        thumbprint does not match the thumbprint Graph returned for the CA. Only the public certificate is
        read; no private key is involved.
    .PARAMETER CertificateDownloadUrl
        certificateDownloadUrl of the CA.
    .PARAMETER ExpectedThumbprint
        thumbprint of the CA from the authenticated Graph response. Required for every certificate.
    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$CertificateDownloadUrl,

        [Parameter()]
        [string]$ExpectedThumbprint
    )

    $normalizedExpectedThumbprint = if ([string]::IsNullOrWhiteSpace($ExpectedThumbprint)) {
        ''
    } else {
        ($ExpectedThumbprint -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
    }
    if ([string]::IsNullOrWhiteSpace($normalizedExpectedThumbprint)) {
        throw 'The Cloud PKI CA thumbprint from Graph is required before the certificate can be trusted.'
    }

    $dataUriMatch = [regex]::Match($CertificateDownloadUrl, '^data:[^,]*;base64,(?<content>.+)$', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($dataUriMatch.Success) {
        $bytes = [System.Convert]::FromBase64String(($dataUriMatch.Groups['content'].Value -replace '\s', ''))
    } elseif ($CertificateDownloadUrl -match '^https://') {
        # Follow redirects ourselves. PowerShell 7.0-7.3 can follow HTTPS to HTTP to HTTPS,
        # so a final-URI check alone would miss the insecure hop.
        $currentUri = $CertificateDownloadUrl
        $maxRedirects = 5
        $response = $null
        for ($hop = 0; $hop -le $maxRedirects; $hop++) {
            if ($currentUri -notmatch '^https://') {
                throw "The CA certificate download must use HTTPS, including redirects: $currentUri"
            }

            $requestError = $null
            $response = Invoke-WebRequest -Uri $currentUri -UseBasicParsing -MaximumRedirection 0 -SkipHttpErrorCheck -ErrorAction SilentlyContinue -ErrorVariable requestError
            if (-not $response) {
                $message = if ($requestError) { [string]$requestError[0] } else { 'no response' }
                throw "Failed to download CA certificate from ${currentUri}: $message"
            }

            $statusCode = if ($null -ne $response.StatusCode) { [int]$response.StatusCode } else { 200 }
            if ($statusCode -ge 300 -and $statusCode -lt 400) {
                if ($hop -eq $maxRedirects) {
                    throw 'The CA certificate download exceeded the redirect limit.'
                }

                $location = $null
                if ($response.Headers) {
                    $locationHeader = $response.Headers['Location']
                    if (-not $locationHeader) {
                        $locationHeader = $response.Headers.Location
                    }
                    $location = [string](@($locationHeader) | Select-Object -First 1)
                }
                if ([string]::IsNullOrWhiteSpace($location)) {
                    throw 'The CA certificate download redirected without a Location header.'
                }

                $currentUri = ([uri]::new([uri]$currentUri, $location)).AbsoluteUri
                continue
            }

            if ($statusCode -lt 200 -or $statusCode -ge 300) {
                throw "Failed to download CA certificate from ${currentUri}: HTTP $statusCode"
            }
            break
        }

        $bytes = if ($response.Content -is [byte[]]) {
            $response.Content
        } else {
            [System.Text.Encoding]::ASCII.GetBytes([string]$response.Content)
        }
    } elseif ($CertificateDownloadUrl -match '^http://') {
        throw "The CA certificate download URL must use HTTPS: $CertificateDownloadUrl"
    } else {
        throw "Unsupported certificate download URL format: $CertificateDownloadUrl"
    }

    $text = [System.Text.Encoding]::ASCII.GetString($bytes)
    $pemMatch = [regex]::Match($text, '-----BEGIN CERTIFICATE-----(?<content>[A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----')
    if ($pemMatch.Success) {
        $bytes = [System.Convert]::FromBase64String(($pemMatch.Groups['content'].Value -replace '\s', ''))
    }

    try {
        $certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([byte[]]$bytes)
    } catch {
        throw "The CA certificate download is not a valid X.509 certificate: $($_.Exception.Message)"
    }

    try {
        $actualThumbprint = ($certificate.Thumbprint -replace '[^0-9A-Fa-f]', '').ToUpperInvariant()
        if ($actualThumbprint -ne $normalizedExpectedThumbprint) {
            throw "The CA certificate thumbprint '$actualThumbprint' does not match the Graph thumbprint '$normalizedExpectedThumbprint'."
        }
        return [System.Convert]::ToBase64String($certificate.RawData)
    } finally {
        $certificate.Dispose()
    }
}
