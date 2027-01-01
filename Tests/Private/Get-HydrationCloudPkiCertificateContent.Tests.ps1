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
        $script:CertThumbprint = $certificate.Thumbprint
        $certificate.Dispose()
    } finally {
        $rsa.Dispose()
    }
    $script:CertPem = "-----BEGIN CERTIFICATE-----`n$(($script:CertBase64 -split '(.{64})' | Where-Object { $_ }) -join "`n")`n-----END CERTIFICATE-----`n"

    $otherRsa = [System.Security.Cryptography.RSA]::Create(2048)
    try {
        $otherRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=IHD Other Root', $otherRsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $otherCertificate = $otherRequest.CreateSelfSigned([datetimeoffset]::UtcNow.AddDays(-1), [datetimeoffset]::UtcNow.AddYears(1))
        $script:OtherCertDer = $otherCertificate.RawData
        $script:OtherCertBase64 = [System.Convert]::ToBase64String($otherCertificate.RawData)
        $otherCertificate.Dispose()
    } finally {
        $otherRsa.Dispose()
    }
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Get-HydrationCloudPkiCertificateContent' {
    It 'Should return the base64 DER certificate from a data URI' {
        InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $script:CertBase64; Thumbprint = $script:CertThumbprint } {
            param($Base64, $Thumbprint)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-x509-ca-cert;base64,$Base64" -ExpectedThumbprint $Thumbprint
        } | Should -BeExactly $script:CertBase64
    }

    It 'Should accept a PEM certificate inside a data URI' {
        $pemBase64 = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($script:CertPem))
        InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $pemBase64; Thumbprint = $script:CertThumbprint } {
            param($Base64, $Thumbprint)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-pem-file;base64,$Base64" -ExpectedThumbprint $Thumbprint
        } | Should -BeExactly $script:CertBase64
    }

    It 'Should reject a data URI certificate whose thumbprint does not match Graph' {
        {
            InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $script:OtherCertBase64; Thumbprint = $script:CertThumbprint } {
                param($Base64, $Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-x509-ca-cert;base64,$Base64" -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*thumbprint*'
    }

    It 'Should download DER and PEM certificates from an HTTPS URL when the thumbprint matches Graph' -ForEach @(
        @{ Format = 'DER' }
        @{ Format = 'PEM' }
    ) {
        # Invoke-WebRequest returns byte[] content for a binary response and string content for text.
        if ($Format -eq 'DER') { $script:HttpContent = [byte[]]$script:CertDer } else { $script:HttpContent = $script:CertPem }
        Mock Invoke-WebRequest {
            [pscustomobject]@{
                StatusCode = 200
                Content    = $script:HttpContent
            }
        } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
            param($Thumbprint)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
        } | Should -BeExactly $script:CertBase64

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://primary-cdn.pki.azure.net/ca/root.cer' -and $MaximumRedirection -eq 0 }
    }

    It 'Should follow an HTTPS redirect and keep every hop on HTTPS' {
        Mock Invoke-WebRequest {
            if ($Uri -eq 'https://primary-cdn.pki.azure.net/ca/root.cer') {
                return [pscustomobject]@{
                    StatusCode = 302
                    Headers    = @{ Location = 'https://cdn.example.test/ca/root.cer' }
                }
            }
            return [pscustomobject]@{
                StatusCode = 200
                Content    = [byte[]]$script:CertDer
            }
        } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
            param($Thumbprint)
            Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
        } | Should -BeExactly $script:CertBase64

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://cdn.example.test/ca/root.cer' }
    }

    It 'Should reject a plain HTTP certificate download URL' {
        Mock Invoke-WebRequest { [pscustomobject]@{ Content = [byte[]]$script:CertDer } } -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
                param($Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'http://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*HTTPS*'

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'Should reject an HTTPS download that redirects to HTTP' {
        Mock Invoke-WebRequest {
            [pscustomobject]@{
                StatusCode = 302
                Headers    = @{ Location = 'http://primary-cdn.pki.azure.net/ca/root.cer' }
            }
        } -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
                param($Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*HTTPS*'

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly
        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Uri -like 'http://*' }
    }

    It 'Should reject an HTTPS redirect chain that passes through HTTP' {
        Mock Invoke-WebRequest {
            if ($Uri -eq 'https://primary-cdn.pki.azure.net/ca/root.cer') {
                return [pscustomobject]@{
                    StatusCode = 302
                    Headers    = @{ Location = 'http://insecure.example.test/ca/root.cer' }
                }
            }
            throw "Unexpected certificate request: $Uri"
        } -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
                param($Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*HTTPS*'

        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly
        Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Uri -eq 'http://insecure.example.test/ca/root.cer' }
    }

    It 'Should reject a downloaded certificate whose thumbprint does not match Graph' {
        Mock Invoke-WebRequest {
            [pscustomobject]@{
                StatusCode = 200
                Content    = [byte[]]$script:OtherCertDer
            }
        } -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
                param($Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer' -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*thumbprint*'
    }

    It 'Should reject an HTTPS download when Graph did not provide a thumbprint' {
        Mock Invoke-WebRequest {
            [pscustomobject]@{
                StatusCode = 200
                Content    = [byte[]]$script:CertDer
            }
        } -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit {
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'https://primary-cdn.pki.azure.net/ca/root.cer'
            }
        } | Should -Throw '*thumbprint*'
    }

    It 'Should throw for content that is not an X.509 certificate' {
        $notCert = [System.Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes('not a certificate'))
        {
            InModuleScope IntuneHydrationKit -Parameters @{ Base64 = $notCert; Thumbprint = $script:CertThumbprint } {
                param($Base64, $Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl "data:application/x-x509-ca-cert;base64,$Base64" -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*not a valid X.509 certificate*'
    }

    It 'Should throw for an unsupported URL format' {
        {
            InModuleScope IntuneHydrationKit -Parameters @{ Thumbprint = $script:CertThumbprint } {
                param($Thumbprint)
                Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl 'ftp://example.com/root.cer' -ExpectedThumbprint $Thumbprint
            }
        } | Should -Throw '*Unsupported certificate download URL format*'
    }
}
