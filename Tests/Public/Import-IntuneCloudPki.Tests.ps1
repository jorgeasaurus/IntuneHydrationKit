#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
    $script:CertificatesPath = Join-Path $script:RepoRoot 'Templates/Certificates'

    # Public test certificates only; no private key is kept.
    function New-TestCertificateBase64 {
        param([string]$Subject)
        $rsa = [System.Security.Cryptography.RSA]::Create(2048)
        try {
            $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new($Subject, $rsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $certificate = $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddDays(-1), [datetimeoffset]::UtcNow.AddYears(1))
            try {
                return [System.Convert]::ToBase64String($certificate.RawData)
            } finally {
                $certificate.Dispose()
            }
        } finally {
            $rsa.Dispose()
        }
    }
    $script:RootCertBase64 = New-TestCertificateBase64 -Subject 'CN=IHD Test Root'
    $script:IssuingCertBase64 = New-TestCertificateBase64 -Subject 'CN=IHD Test Issuing'
    $script:RootCertThumbprint = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([System.Convert]::FromBase64String($script:RootCertBase64)).Thumbprint
    $script:IssuingCertThumbprint = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([System.Convert]::FromBase64String($script:IssuingCertBase64)).Thumbprint

    $script:Marker = 'Imported by Intune Hydration Kit'
    $script:ScepUrl = 'https://{{CloudPKIFQDN}}/TrafficGateway/PassThroughRoutingService/CloudPki/CloudPkiService/Scep/issuing-1'

    function Set-CloudPkiTestState {
        param(
            [object[]]$Cas = @(),
            [object[]]$Profiles = @(),
            [bool]$Licensed = $true,
            [string]$CreatedCaStatus = 'active',
            [string[]]$FailCreateFor = @(),
            [bool]$FailCaList = $false
        )

        $state = @{
            Cas             = @($Cas)
            Profiles        = @($Profiles)
            Licensed        = $Licensed
            CreatedCaStatus = $CreatedCaStatus
            FailCreateFor   = @($FailCreateFor)
            FailCaList      = $FailCaList
            RootCertBase64  = $script:RootCertBase64
            IssuingCertBase64 = $script:IssuingCertBase64
            ScepUrl         = $script:ScepUrl
            Creates         = [System.Collections.Generic.List[object]]::new()
            Deletes         = [System.Collections.Generic.List[string]]::new()
        }
        # Mock bodies run in the test script scope, so they read this state from there.
        $script:CloudPkiTest = $state
        return $state
    }

    function New-TestCa {
        param([string]$Id, [string]$Name, [string]$Type, [string]$Status = 'active', [string]$IssuerId, [string]$Description = "x - $script:Marker")
        [pscustomobject]@{
            id                              = $Id
            displayName                     = $Name
            description                     = $Description
            cloudCertificationAuthorityType = $Type
            certificationAuthorityStatus    = $Status
            certificationAuthorityIssuerId  = $IssuerId
            certificateDownloadUrl          = "data:application/x-x509-ca-cert;base64,$(if ($Type -eq 'rootCertificationAuthority') { $script:RootCertBase64 } else { $script:IssuingCertBase64 })"
            thumbprint                      = $(if ($Type -eq 'rootCertificationAuthority') { $script:RootCertThumbprint } else { $script:IssuingCertThumbprint })
            scepServerUrl                   = $script:ScepUrl
        }
    }
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Cloud PKI certificate templates' {
    BeforeAll {
        $script:TemplateFiles = @(Get-ChildItem -LiteralPath $script:CertificatesPath -Filter '*.json' -File -Recurse)
    }

    It 'Should bundle a root CA, an issuing CA, and trusted root, trusted issuing CA, and SCEP profiles per platform' {
        $script:TemplateFiles | Should -HaveCount 14
        @(Get-ChildItem -LiteralPath $script:CertificatesPath -Directory | ForEach-Object { $_.Name }) | Sort-Object | Should -Be @('Android', 'CloudPKI', 'iOS', 'macOS', 'Windows')
    }

    It 'Should define the CA templates with the Cloud PKI create properties' {
        $root = Get-Content (Join-Path $script:CertificatesPath 'CloudPKI/Cloud-PKI-Root-CA.json') -Raw | ConvertFrom-Json
        $issuing = Get-Content (Join-Path $script:CertificatesPath 'CloudPKI/Cloud-PKI-Issuing-CA.json') -Raw | ConvertFrom-Json

        foreach ($ca in @($root, $issuing)) {
            $ca.'@odata.type' | Should -BeExactly '#microsoft.graph.cloudCertificationAuthority'
            $ca.commonName | Should -Not -BeNullOrEmpty
            $ca.certificateKeySize | Should -BeIn @('rsa2048', 'rsa3072', 'rsa4096')
            $ca.cloudCertificationAuthorityHashingAlgorithm | Should -BeIn @('sha256', 'sha384', 'sha512')
            $ca.extendedKeyUsages.objectIdentifier | Should -Contain '1.3.6.1.5.5.7.3.2'
            $ca.extendedKeyUsages.objectIdentifier | Should -Not -Contain '2.5.29.37.0'
        }
        $root.cloudCertificationAuthorityType | Should -BeExactly 'rootCertificationAuthority'
        $issuing.cloudCertificationAuthorityType | Should -BeExactly 'issuingCertificationAuthority'
        $issuing.validityPeriodInYears | Should -BeLessThan $root.validityPeriodInYears
        $issuing.PSObject.Properties.Name | Should -Not -Contain 'certificationAuthorityIssuerId'
    }

    It 'Should keep issuing CA EKUs within the root CA EKUs' {
        $root = Get-Content (Join-Path $script:CertificatesPath 'CloudPKI/Cloud-PKI-Root-CA.json') -Raw | ConvertFrom-Json
        $issuing = Get-Content (Join-Path $script:CertificatesPath 'CloudPKI/Cloud-PKI-Issuing-CA.json') -Raw | ConvertFrom-Json
        foreach ($oid in $issuing.extendedKeyUsages.objectIdentifier) {
            $root.extendedKeyUsages.objectIdentifier | Should -Contain $oid
        }
    }

    It 'Should keep runtime references, secrets, and assignments out of every template' {
        foreach ($file in $script:TemplateFiles) {
            $template = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            $names = @($template.PSObject.Properties.Name)
            foreach ($forbidden in @('id', 'assignments', 'trustedRootCertificate', 'scepServerUrls', 'rootCertificate@odata.bind', 'certificationAuthorityIssuerId', 'certificateDownloadUrl', 'scepServerUrl', 'certificateSigningRequest', 'privateKey')) {
                $names | Should -Not -Contain $forbidden -Because "$($file.Name) must not hold $forbidden"
            }
            (Get-Content -LiteralPath $file.FullName -Raw) | Should -Not -Match 'PRIVATE KEY'
        }
    }

    It 'Should deploy the macOS trusted certificate profiles on the same channel as the macOS SCEP profile' {
        $macOSPath = Join-Path $script:CertificatesPath 'macOS'
        $scep = Get-Content (Join-Path $macOSPath 'macOS-Cloud-PKI-SCEP-User-Certificate.json') -Raw | ConvertFrom-Json
        $scep.certificateStore | Should -BeExactly 'user'
        $scep.deploymentChannel | Should -BeExactly 'userChannel'
        foreach ($name in @('macOS-Cloud-PKI-Trusted-Root.json', 'macOS-Cloud-PKI-Trusted-Issuing-CA.json')) {
            $trusted = Get-Content (Join-Path $macOSPath $name) -Raw | ConvertFrom-Json
            $trusted.deploymentChannel | Should -BeExactly $scep.deploymentChannel -Because "Intune links a SCEP profile only to a trusted certificate profile on the same deployment channel ($name)"
        }
    }

    It 'Should keep the SCEP profile EKUs within the issuing CA EKUs' {
        $issuing = Get-Content (Join-Path $script:CertificatesPath 'CloudPKI/Cloud-PKI-Issuing-CA.json') -Raw | ConvertFrom-Json
        foreach ($file in @($script:TemplateFiles | Where-Object { $_.Name -like '*SCEP*' })) {
            $template = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            $template.'@odata.type' | Should -BeLike '#microsoft.graph.*ScepCertificateProfile'
            foreach ($oid in $template.extendedKeyUsages.objectIdentifier) {
                $issuing.extendedKeyUsages.objectIdentifier | Should -Contain $oid
            }
        }
    }
}

Describe 'Import-IntuneCloudPki' {
    BeforeAll {
        Mock Invoke-MgGraphRequest {
            if ($Method -eq 'DELETE') {
                $script:CloudPkiTest.Deletes.Add($Uri)
                return $null
            }
            if ($Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/cloudCertificationAuthority/*') {
                $id = ($Uri -split '/')[-1]
                return @($script:CloudPkiTest.Cas | Where-Object { $_.id -eq $id }) | Select-Object -First 1
            }
            throw "Unexpected Graph call: $Method $Uri"
        } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Start-Sleep -ModuleName IntuneHydrationKit
        Mock Get-HydrationEnabledServicePlan {
            if ($script:CloudPkiTest.Licensed) {
                return , @([pscustomobject]@{ ServicePlanName = 'CLOUD_PKI'; SkuPartNumber = 'Microsoft_Cloud_PKI' })
            }
            return , @([pscustomobject]@{ ServicePlanName = 'INTUNE_A'; SkuPartNumber = 'INTUNE_A' })
        } -ModuleName IntuneHydrationKit
        Mock Get-GraphPagedResults {
            # Match Get-GraphPagedResults: emit one array object, including when the list is empty.
            if ($Uri -like 'beta/deviceManagement/cloudCertificationAuthority*') {
                if ($script:CloudPkiTest.FailCaList) { throw 'CA list failed' }
                return , @($script:CloudPkiTest.Cas)
            }
            if ($Uri -like 'beta/deviceManagement/deviceConfigurations*') {
                return , @($script:CloudPkiTest.Profiles)
            }
            throw "Unexpected list: $Uri"
        } -ModuleName IntuneHydrationKit
        Mock Invoke-HydrationGraphCreate {
            $content = $Body | ConvertFrom-Json
            $script:CloudPkiTest.Creates.Add([pscustomobject]@{ Uri = $Uri; Body = $content })
            if ($content.displayName -in $script:CloudPkiTest.FailCreateFor) {
                throw 'Graph create failed'
            }
            $id = "id-$($script:CloudPkiTest.Creates.Count)"
            if ($Uri -eq 'beta/deviceManagement/cloudCertificationAuthority') {
                $created = [pscustomobject]@{
                    id                              = $id
                    displayName                     = $content.displayName
                    description                     = $content.description
                    cloudCertificationAuthorityType = $content.cloudCertificationAuthorityType
                    certificationAuthorityStatus    = $script:CloudPkiTest.CreatedCaStatus
                    certificateDownloadUrl          = "data:application/x-x509-ca-cert;base64,$(if ($content.cloudCertificationAuthorityType -eq 'rootCertificationAuthority') { $script:CloudPkiTest.RootCertBase64 } else { $script:CloudPkiTest.IssuingCertBase64 })"
                    thumbprint                      = $(if ($content.cloudCertificationAuthorityType -eq 'rootCertificationAuthority') { $script:RootCertThumbprint } else { $script:IssuingCertThumbprint })
                    scepServerUrl                   = $script:CloudPkiTest.ScepUrl
                }
                $script:CloudPkiTest.Cas = @($script:CloudPkiTest.Cas) + $created
                return $created
            }
            return [pscustomobject]@{ id = $id; displayName = $content.displayName }
        } -ModuleName IntuneHydrationKit
        Mock Invoke-GraphBatchOperation {
            foreach ($item in $Items) {
                $script:CloudPkiTest.Deletes.Add($item.Url)
                New-HydrationResult -Name $item.Name -Id $item.Id -Type $ResultType -Action 'Deleted' -Status 'Success'
            }
        } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit {
            $script:ImportPrefix = '[IHD] '
            $script:GraphEndpoint = 'https://graph.microsoft.com'
            $script:HydrationState = @{ Connected = $true }
        }
    }

    Context 'License gate' {
        It 'Should skip every template with a clear message when the Cloud PKI license is missing' {
            $state = Set-CloudPkiTestState -Licensed $false

            $results = @(Import-IntuneCloudPki)

            $results | Should -HaveCount 14
            foreach ($result in $results) {
                $result.Action | Should -BeExactly 'Skipped'
                $result.Status | Should -BeExactly 'Skipped: Microsoft Cloud PKI license is missing (Cloud PKI add-on or Microsoft 365 E5 required)'
            }
            $state.Creates | Should -HaveCount 0
            Should -Invoke Get-GraphPagedResults -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should skip every template under -WhatIf when the license is missing' {
            $null = Set-CloudPkiTestState -Licensed $false

            $results = @(Import-IntuneCloudPki -WhatIf)

            @($results | Where-Object { $_.Action -ne 'Skipped' }) | Should -HaveCount 0
            $results[0].Status | Should -BeLike '*license is missing*'
        }

        It 'Should fail closed when the license cannot be verified' {
            $state = Set-CloudPkiTestState
            Mock Get-HydrationEnabledServicePlan { throw 'subscribedSkus failed' } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki)

            $results | Should -HaveCount 14
            $results[0].Action | Should -BeExactly 'Skipped'
            $results[0].Status | Should -BeLike 'Skipped: the Microsoft Cloud PKI license could not be verified*Nothing was created'
            $state.Creates | Should -HaveCount 0
        }
    }

    Context 'Dry run' {
        It 'Should plan every object under -WhatIf without writes or dependency resolution' {
            $state = Set-CloudPkiTestState
            Mock Get-HydrationCloudPkiCertificateContent { throw 'not expected' } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -WhatIf)

            $results | Should -HaveCount 14
            @($results | Where-Object { $_.Action -ne 'WouldCreate' }) | Should -HaveCount 0
            $state.Creates | Should -HaveCount 0
            $state.Deletes | Should -HaveCount 0
            Should -Invoke Get-HydrationCloudPkiCertificateContent -ModuleName IntuneHydrationKit -Times 0 -Exactly
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should report existing CAs as Skipped and plan dependents under -WhatIf' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -WhatIf)

            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Skipped', 'Skipped')
            @($results | Where-Object { $_.Type -ne 'CloudPkiCertificationAuthority' -and $_.Action -eq 'WouldCreate' }) | Should -HaveCount 12
            $state.Creates | Should -HaveCount 0
        }
    }

    Context 'Create' {
        It 'Should create the CAs and profiles in dependency order with runtime references' {
            $state = Set-CloudPkiTestState

            $results = @(Import-IntuneCloudPki)

            @($results | Where-Object { $_.Action -ne 'Created' }) | Should -HaveCount 0
            $state.Creates | Should -HaveCount 14

            $root = $state.Creates[0]
            $issuing = $state.Creates[1]
            $root.Uri | Should -BeExactly 'beta/deviceManagement/cloudCertificationAuthority'
            $root.Body.displayName | Should -BeExactly '[IHD] Cloud PKI Root CA'
            $root.Body.description | Should -BeLike "*$script:Marker"
            $root.Body.PSObject.Properties.Name | Should -Not -Contain 'certificationAuthorityIssuerId'
            $issuing.Body.displayName | Should -BeExactly '[IHD] Cloud PKI Issuing CA'
            $issuing.Body.certificationAuthorityIssuerId | Should -BeExactly 'id-1'

            $profileCreates = @($state.Creates | Select-Object -Skip 2)
            foreach ($create in $profileCreates) {
                $create.Uri | Should -BeExactly 'beta/deviceManagement/deviceConfigurations'
                $create.Body.displayName | Should -BeLike '`[IHD`] *'
                $create.Body.description | Should -BeLike "*$script:Marker"
                $create.Body.PSObject.Properties.Name | Should -Not -Contain 'assignments'
            }

            foreach ($platform in @('Windows', 'macOS', 'iOS', 'Android Enterprise Fully Managed')) {
                $creates = @(for ($i = 0; $i -lt $state.Creates.Count; $i++) {
                        if ($state.Creates[$i].Body.displayName -like "``[IHD``] $platform - *") {
                            [pscustomobject]@{ Id = "id-$($i + 1)"; Index = $i; Body = $state.Creates[$i].Body }
                        }
                    })
                $trustedRoot = $creates | Where-Object { $_.Body.displayName -like '*Trusted Root Certificate' }
                $trustedIssuing = $creates | Where-Object { $_.Body.displayName -like '*Trusted Issuing CA Certificate' }
                $scep = $creates | Where-Object { $_.Body.'@odata.type' -like '*ScepCertificateProfile' }

                $trustedRoot.Body.trustedRootCertificate | Should -BeExactly $script:RootCertBase64
                $trustedIssuing.Body.trustedRootCertificate | Should -BeExactly $script:IssuingCertBase64
                $scep.Index | Should -BeGreaterThan $trustedRoot.Index
                @($scep.Body.scepServerUrls) | Should -Be @($script:ScepUrl)
                $scep.Body.scepServerUrls[0] | Should -BeLike 'https://{{CloudPKIFQDN}}/*'
                $scep.Body.'rootCertificate@odata.bind' | Should -BeExactly "https://graph.microsoft.com/beta/deviceManagement/deviceConfigurations('$($trustedRoot.Id)')"
            }
        }

        It 'Should bind the trusted root profile to the Graph host of the connected cloud' {
            $state = Set-CloudPkiTestState
            InModuleScope IntuneHydrationKit { $script:GraphEndpoint = 'https://graph.microsoft.us/' }
            try {
                $null = Import-IntuneCloudPki -Platform Windows
            } finally {
                InModuleScope IntuneHydrationKit { $script:GraphEndpoint = 'https://graph.microsoft.com' }
            }

            $scep = $state.Creates | Where-Object { $_.Body.'@odata.type' -eq '#microsoft.graph.windows81SCEPCertificateProfile' }
            $scep.Body.'rootCertificate@odata.bind' | Should -BeLike "https://graph.microsoft.us/beta/deviceManagement/deviceConfigurations('*')"
        }

        It 'Should create only the CAs and the profiles of the selected platform' {
            $state = Set-CloudPkiTestState

            $results = @(Import-IntuneCloudPki -Platform Windows)

            $results | Should -HaveCount 5
            @($state.Creates | ForEach-Object { $_.Body.'@odata.type' }) | Should -Be @(
                '#microsoft.graph.cloudCertificationAuthority'
                '#microsoft.graph.cloudCertificationAuthority'
                '#microsoft.graph.windows81TrustedRootCertificate'
                '#microsoft.graph.windows81TrustedRootCertificate'
                '#microsoft.graph.windows81SCEPCertificateProfile'
            )
            ($state.Creates | Where-Object { $_.Body.displayName -like '*Trusted Issuing CA Certificate' }).Body.destinationStore | Should -BeExactly 'computerCertStoreIntermediate'
        }

        It 'Should reuse every existing CA when the paged list returns one array object' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -Platform Windows)

            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Skipped', 'Skipped')
            @($state.Creates | Where-Object { $_.Uri -eq 'beta/deviceManagement/cloudCertificationAuthority' }) | Should -HaveCount 0
        }

        It 'Should keep an existing trusted profile when the paged configuration list returns one array object' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -IssuerId 'root-1')
            ) -Profiles @(
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81TrustedRootCertificate'; id = 'trusted-win'; displayName = '[IHD] Windows - Cloud PKI Trusted Root Certificate'; description = $script:Marker }
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81ScepCertificateProfile'; id = 'other-scep'; displayName = 'Unrelated SCEP'; description = 'Admin profile' }
            )

            $results = @(Import-IntuneCloudPki -Platform Windows)

            ($results | Where-Object { $_.Name -eq '[IHD] Windows - Cloud PKI Trusted Root Certificate' }).Action | Should -BeExactly 'Skipped'
            @($state.Creates | Where-Object { $_.Body.displayName -eq '[IHD] Windows - Cloud PKI Trusted Root Certificate' }) | Should -HaveCount 0
        }

        It 'Should reuse existing CAs and trusted root profiles for the dependent profiles' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -IssuerId 'root-1')
            ) -Profiles @(
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81TrustedRootCertificate'; id = 'trusted-win'; displayName = '[IHD] Windows - Cloud PKI Trusted Root Certificate'; description = $script:Marker }
            )

            $results = @(Import-IntuneCloudPki -Platform Windows)

            @($results | ForEach-Object { $_.Action }) | Should -Be @('Skipped', 'Skipped', 'Created', 'Skipped', 'Created')
            $state.Creates | Should -HaveCount 2
            $state.Creates[0].Body.trustedRootCertificate | Should -BeExactly $script:IssuingCertBase64
            $state.Creates[1].Body.'rootCertificate@odata.bind' | Should -BeLike "*deviceConfigurations('trusted-win')"
        }

        It 'Should skip the dependents with a re-run message when a new CA is not active yet' {
            $state = Set-CloudPkiTestState -CreatedCaStatus 'signingPending'

            $results = @(Import-IntuneCloudPki -Platform Windows)

            $root = $results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Root CA' }
            $root.Action | Should -BeExactly 'Created'
            $root.Status | Should -BeLike "Created; not active yet (status 'signingPending')*Run the hydration again*"
            @($results | Where-Object { $_.Name -ne '[IHD] Cloud PKI Root CA' } | ForEach-Object { $_.Action }) | Should -Be @('Skipped', 'Skipped', 'Skipped', 'Skipped')
            $state.Creates | Should -HaveCount 1
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 5 -Exactly
        }

        It 'Should skip only the SCEP profiles when the issuing CA create fails' {
            $state = Set-CloudPkiTestState -FailCreateFor @('[IHD] Cloud PKI Issuing CA')

            $results = @(Import-IntuneCloudPki)

            ($results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Issuing CA' }).Action | Should -BeExactly 'Failed'
            $createdTrusted = @($results | Where-Object { $_.Type -eq 'TrustedCertificateProfile' -and $_.Action -eq 'Created' })
            $createdTrusted | Should -HaveCount 4
            foreach ($result in $createdTrusted) {
                $result.Name | Should -BeLike '*Trusted Root Certificate'
            }
            @($results | Where-Object { $_.Name -like '*Trusted Issuing CA Certificate' -and $_.Action -eq 'Skipped' }) | Should -HaveCount 4
            foreach ($scep in @($results | Where-Object { $_.Type -eq 'ScepCertificateProfile' })) {
                $scep.Action | Should -BeExactly 'Skipped'
                $scep.Status | Should -BeLike "Skipped: dependency not available - '``[IHD``] Cloud PKI Issuing CA' could not be created"
            }
            @($state.Creates | Where-Object { $_.Body.'@odata.type' -like '*ScepCertificateProfile' }) | Should -HaveCount 0
        }

        It 'Should not create CAs or dependents when existing CAs cannot be read' {
            $state = Set-CloudPkiTestState -FailCaList $true

            $results = @(Import-IntuneCloudPki -Platform Windows)

            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Failed', 'Failed')
            @($results | Where-Object { $_.Type -ne 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Skipped', 'Skipped', 'Skipped')
            $state.Creates | Should -HaveCount 0
        }

        It 'Should not take a CA of another type as the root CA' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'admin-root' -Name '[IHD] Cloud PKI Root CA' -Type 'issuingCertificationAuthority')
            )

            $null = Import-IntuneCloudPki -Platform Windows

            $state.Creates[0].Body.cloudCertificationAuthorityType | Should -BeExactly 'rootCertificationAuthority'
        }

        It 'Should not adopt an untagged CA of the same name' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'admin-root' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority' -Description 'Admin CA')
                (New-TestCa -Id 'admin-root-legacy' -Name 'Cloud PKI Root CA' -Type 'rootCertificationAuthority' -Description $script:Marker)
            )

            $null = Import-IntuneCloudPki -Platform Windows

            $state.Creates[0].Body.displayName | Should -BeExactly '[IHD] Cloud PKI Root CA'
            $state.Creates[1].Body.certificationAuthorityIssuerId | Should -BeExactly 'id-1'
        }

        It 'Should stop at a revoked or paused kit CA without waiting' -ForEach @(
            @{ Status = 'revoked'; Hint = '*Run the delete to remove it*' }
            @{ Status = 'paused'; Hint = '*Resume it in the Intune admin center*' }
        ) {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status $Status -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -Platform Windows)

            $scep = $results | Where-Object { $_.Type -eq 'ScepCertificateProfile' }
            $scep.Action | Should -BeExactly 'Skipped'
            $scep.Status | Should -BeLike "*is $Status. $Hint"
            @($state.Creates | ForEach-Object { $_.Body.displayName }) | Should -Be @('[IHD] Windows - Cloud PKI Trusted Root Certificate')
            Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }

    Context 'Delete' {
        BeforeEach {
            $script:KitProfiles = @(
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81SCEPCertificateProfile'; id = 'scep-win'; displayName = '[IHD] Windows - Cloud PKI SCEP User Certificate'; description = $script:Marker }
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81TrustedRootCertificate'; id = 'trusted-win'; displayName = '[IHD] Windows - Cloud PKI Trusted Root Certificate'; description = $script:Marker }
                [pscustomobject]@{ '@odata.type' = '#microsoft.graph.windows81TrustedRootCertificate'; id = 'admin-trusted'; displayName = '[IHD] Windows - Cloud PKI Trusted Root Certificate'; description = 'Admin profile' }
            )
        }

        It 'Should delete SCEP profiles before trusted root profiles and leave active CAs with manual steps' {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            @($state.Deletes) | Should -Be @('/deviceManagement/deviceConfigurations/scep-win', '/deviceManagement/deviceConfigurations/trusted-win')
            $issuing = $results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Issuing CA' }
            $issuing.Action | Should -BeExactly 'Skipped'
            $issuing.Status | Should -BeLike "Not deleted: CA status is 'active'*does not revoke CAs*"
            $root = $results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Root CA' }
            $root.Action | Should -BeExactly 'Skipped'
            $root.Status | Should -BeLike 'Not deleted: 1 issuing CA(s) are still anchored to this root CA*'
        }

        It 'Should delete every matching kit CA when the paged CA list returns one array object' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            @($state.Deletes) | Should -Be @('beta/deviceManagement/cloudCertificationAuthority/issuing-1', 'beta/deviceManagement/cloudCertificationAuthority/root-1')
            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Deleted', 'Deleted')
        }

        It 'Should delete a revoked issuing CA and then its root CA' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            @($state.Deletes) | Should -Be @('beta/deviceManagement/cloudCertificationAuthority/issuing-1', 'beta/deviceManagement/cloudCertificationAuthority/root-1')
            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' } | ForEach-Object { $_.Action }) | Should -Be @('Deleted', 'Deleted')
        }

        It 'Should keep a root CA that anchors an issuing CA the kit does not own' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'admin-issuing' -Name 'Contoso Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1' -Description 'Admin CA')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $state.Deletes | Should -HaveCount 0
            ($results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Root CA' }).Action | Should -BeExactly 'Skipped'
        }

        It 'Should not delete CAs without the hydration marker' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority' -Description 'Admin CA')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $state.Deletes | Should -HaveCount 0
            @($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }) | Should -HaveCount 0
        }

        It 'Should leave the shared CAs in place on a platform-scoped delete' {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1')
            )

            $null = Import-IntuneCloudPki -RemoveExisting -Platform Windows

            @($state.Deletes) | Should -Be @('/deviceManagement/deviceConfigurations/scep-win', '/deviceManagement/deviceConfigurations/trusted-win')
            Should -Invoke Get-GraphPagedResults -ModuleName IntuneHydrationKit -Times 0 -Exactly -ParameterFilter { $Uri -like 'beta/deviceManagement/cloudCertificationAuthority*' }
        }

        It 'Should not delete trusted root profiles or CAs when a SCEP profile delete fails' {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked')
            )
            Mock Invoke-GraphBatchOperation {
                foreach ($item in $Items) {
                    New-HydrationResult -Name $item.Name -Type $ResultType -Action 'Failed' -Status 'Delete failed'
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $state.Deletes | Should -HaveCount 0
            ($results | Where-Object { $_.Type -eq 'TrustedCertificateProfile' }).Action | Should -BeExactly 'Skipped'
            ($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }).Action | Should -BeExactly 'Skipped'
        }

        It 'Should skip the CAs, not fail, when the CA list fails on a tenant without the license' {
            $state = Set-CloudPkiTestState -Licensed $false -FailCaList $true

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $ca = $results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }
            $ca.Action | Should -BeExactly 'Skipped'
            $ca.Status | Should -BeLike '*license is missing*'
            @($results | Where-Object { $_.Action -eq 'Failed' }) | Should -HaveCount 0
            $state.Deletes | Should -HaveCount 0
        }

        It 'Should fail the CA delete when the CA list fails on a licensed tenant' {
            $null = Set-CloudPkiTestState -FailCaList $true

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            ($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }).Action | Should -BeExactly 'Failed'
        }

        It 'Should fail, not skip, the CA delete when the CA list fails and the license cannot be verified' {
            $state = Set-CloudPkiTestState -Licensed $false -FailCaList $true
            Mock Get-HydrationEnabledServicePlan { throw 'subscribedSkus read failed' } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $ca = $results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }
            $ca.Action | Should -BeExactly 'Failed'
            $ca.Status | Should -Not -BeLike '*license is missing*'
            $state.Deletes | Should -HaveCount 0
        }

        It 'Should not delete trusted root profiles or CAs when the SCEP profile delete is declined' {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked')
            )
            # A declined -Confirm returns no results, the same as Invoke-HydrationDeleteCandidates does.
            Mock Invoke-HydrationDeleteCandidates { @() } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            $state.Deletes | Should -HaveCount 0
            Should -Invoke Invoke-HydrationDeleteCandidates -ModuleName IntuneHydrationKit -Times 1 -Exactly
            ($results | Where-Object { $_.Type -eq 'TrustedCertificateProfile' }).Action | Should -BeExactly 'Skipped'
            ($results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }).Action | Should -BeExactly 'Skipped'
        }

        It 'Should not delete CAs when the trusted root profile delete is declined' {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked')
            )
            Mock Invoke-HydrationDeleteCandidates {
                if ($Label -like 'trusted*') { return @() }
                foreach ($candidate in $Candidates) {
                    $script:CloudPkiTest.Deletes.Add($candidate.Url)
                    New-HydrationResult -Name $candidate.Name -Type $ResultType -Action 'Deleted' -Status 'Success'
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            @($state.Deletes) | Should -Be @('/deviceManagement/deviceConfigurations/scep-win')
            $ca = $results | Where-Object { $_.Type -eq 'CloudPkiCertificationAuthority' }
            $ca.Action | Should -BeExactly 'Skipped'
            $ca.Status | Should -BeLike '*not all certificate profiles were deleted*'
        }

        It 'Should continue past already-deleted SCEP profiles but stop after a tenant-refused SCEP delete' -ForEach @(
            @{ Status = 'Already deleted'; ExpectTrustedDelete = $true }
            @{ Status = 'Tenant refused the delete'; ExpectTrustedDelete = $false }
        ) {
            $state = Set-CloudPkiTestState -Profiles $script:KitProfiles
            $script:SkipStatus = $Status
            Mock Invoke-HydrationDeleteCandidates {
                foreach ($candidate in $Candidates) {
                    if ($Label -like 'SCEP*') {
                        New-HydrationResult -Name $candidate.Name -Type $ResultType -Action 'Skipped' -Status $script:SkipStatus
                    } else {
                        $script:CloudPkiTest.Deletes.Add($candidate.Url)
                        New-HydrationResult -Name $candidate.Name -Type $ResultType -Action 'Deleted' -Status 'Success'
                    }
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneCloudPki -RemoveExisting)

            if ($ExpectTrustedDelete) {
                @($state.Deletes) | Should -Be @('/deviceManagement/deviceConfigurations/trusted-win')
            } else {
                $state.Deletes | Should -HaveCount 0
                ($results | Where-Object { $_.Type -eq 'TrustedCertificateProfile' }).Action | Should -BeExactly 'Skipped'
            }
        }

        It 'Should keep the root CA when the issuing CA delete is declined' {
            $state = Set-CloudPkiTestState -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1')
            )
            function Invoke-DecliningCaller {
                # Run with -WhatIf, its ShouldProcess returns $false; the helper is told this is no dry run,
                # as a -Confirm answered No does.
                [CmdletBinding(SupportsShouldProcess)]
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'The helper calls ShouldProcess on this cmdlet')]
                param([object[]]$Cas)

                InModuleScope IntuneHydrationKit -Parameters @{ Caller = $PSCmdlet; Cas = $Cas } {
                    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    [void]$names.Add('Cloud PKI Root CA')
                    [void]$names.Add('Cloud PKI Issuing CA')
                    Remove-HydrationCloudPkiCertificationAuthority -TenantCas $Cas -KnownTemplateNames $names -CaUri 'beta/deviceManagement/cloudCertificationAuthority' -ResultType 'CloudPkiCertificationAuthority' -CommandRuntime $Caller -WhatIfEnabled $false
                }
            }

            $results = @(Invoke-DecliningCaller -Cas $state.Cas -WhatIf)

            $state.Deletes | Should -HaveCount 0
            $issuing = $results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Issuing CA' }
            $issuing.Action | Should -BeExactly 'Skipped'
            $issuing.Status | Should -BeExactly 'Not deleted: delete was not confirmed'
            $root = $results | Where-Object { $_.Name -eq '[IHD] Cloud PKI Root CA' }
            $root.Action | Should -BeExactly 'Skipped'
            $root.Status | Should -BeLike 'Not deleted: 1 issuing CA(s) are still anchored to this root CA*'
            @($results | Where-Object { $_.Action -eq 'WouldDelete' }) | Should -HaveCount 0
        }

        It 'Should report planned deletes under -WhatIf without writes or a license check' {
            $state = Set-CloudPkiTestState -Licensed $false -Profiles $script:KitProfiles -Cas @(
                (New-TestCa -Id 'root-1' -Name '[IHD] Cloud PKI Root CA' -Type 'rootCertificationAuthority')
                (New-TestCa -Id 'issuing-1' -Name '[IHD] Cloud PKI Issuing CA' -Type 'issuingCertificationAuthority' -Status 'revoked' -IssuerId 'root-1')
            )

            $results = @(Import-IntuneCloudPki -RemoveExisting -WhatIf)

            $state.Deletes | Should -HaveCount 0
            @($results | ForEach-Object { $_.Action }) | Should -Be @('WouldDelete', 'WouldDelete', 'WouldDelete', 'WouldDelete')
            Should -Invoke Get-HydrationEnabledServicePlan -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }
    }
}
