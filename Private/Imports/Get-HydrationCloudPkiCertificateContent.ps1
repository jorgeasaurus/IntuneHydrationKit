function Get-HydrationCloudPkiCertificateContent {
    <#
    .SYNOPSIS
        Returns the base64 DER content of a Cloud PKI CA certificate from its download URL
    .DESCRIPTION
        The certificateDownloadUrl of a Cloud PKI certification authority holds the public CA certificate,
        either as a data URI (data:application/x-x509-ca-cert;base64,...) or as an HTTPS URL. The function
        reads the certificate, accepts DER or PEM, checks that it parses as an X.509 certificate, and returns
        the DER bytes as base64 for the trustedRootCertificate property of a trusted certificate profile.
        Data URIs come from the authenticated Graph response. HTTPS downloads must stay on HTTPS after
        redirects, and every certificate is rejected when its SHA-1 thumbprint does not match the thumbprint
        Graph returned for the CA. Only the public certificate is read; no private key is involved.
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
        $response = Invoke-WebRequest -Uri $CertificateDownloadUrl -UseBasicParsing -ErrorAction Stop
        $finalUri = $CertificateDownloadUrl
        if ($response.BaseResponse) {
            if ($response.BaseResponse.RequestMessage -and $response.BaseResponse.RequestMessage.RequestUri) {
                $finalUri = [string]$response.BaseResponse.RequestMessage.RequestUri
            } elseif ($response.BaseResponse.ResponseUri) {
                $finalUri = [string]$response.BaseResponse.ResponseUri
            }
        }
        if ($finalUri -notmatch '^https://') {
            throw "The CA certificate download redirected to a non-HTTPS URL: $finalUri"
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
