#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    # Public test certificate only; no private key is kept.
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    try {
        $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=IHD Test Root', $rsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $certificate = $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddDays(-1), [datetimeoffset]::UtcNow.AddYears(1))
        $script:CertDer = $certificate.RawData
        $script:CertBase64 = [System.Convert]::ToBase64String($certificate.RawData)
        $certificate.Dispose()
    } finally {
        $rsa.Dispose()
    }
    $script:CertPem = "-----BEGIN CERTIFICATE-----`n$(($script:CertBase64 -split '(.{64})' | Where-Object { $_ }) -join "`n")`n-----END CERTIFICATE-----`n"
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Get-HydrationCloudPkiCertificateContent' {
    It 'Should return the base64 DER certificate from a data URI' {
        InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $script:CertBase64 } {
            param($Base64)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-x509-ca-cert;base64,$Base64"
        } | Should -BeExactly $script:CertBase64
    }

    It 'Should accept a PEM certificate inside a data URI' {
        $pemBase64 = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($script:CertPem))
        InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $pemBase64 } {
            param($Base64)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-pem-file;base64,$Base64"
        } | Should -BeExactly $script:CertBase64
    }

    It 'Should download DER and PEM certificates from an HTTP URL' -ForEach @(
        @{ Format = 'DER' }
        @{ Format = 'PEM' }
    ) {
        # Invoke-WebRequest returns byte[] content for a binary response and string content for text.
        if ($Format -eq 'DER') { $script:HttpContent = [byte[]]$script:CertDer } else { $script:HttpContent = $script:CertPem }
        Mock Invoke-WebRequest { [pscustomobject]@{ Content = $script:HttpContent } } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit {
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'http://primary-cdn.pki.azure.net/ca/root.cer'
        } | Should -BeExactly $script:CertBase64

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $Uri -eq 'http://primary-cdn.pki.azure.net/ca/root.cer' }
    }

    It 'Should throw for content that is not an X.509 certificate' {
        $notCert = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes('not a certificate'))
        {
            InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $notCert } {
                param($Base64)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-x509-ca-cert;base64,$Base64"
            }
        } | Should -Throw '*not a valid X.509 certificate*'
    }

    It 'Should throw for an unsupported URL format' {
        {
            InModuleScope IntuneHydrationKit {
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'ftp://example.com/root.cer'
            }
        } | Should -Throw '*Unsupported certificate download URL format*'
    }
}
