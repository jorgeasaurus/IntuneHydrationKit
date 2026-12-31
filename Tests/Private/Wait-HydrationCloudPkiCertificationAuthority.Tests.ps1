#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Wait-HydrationCloudPkiCertificationAuthority' {
    BeforeAll {
        Mock Start-Sleep -ModuleName IntuneHydrationKit
    }

    It 'Should return a ready CA without reading it again' {
        Mock Invoke-MgGraphRequest { throw 'not expected' } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit {
            Wait-HydrationCloudPkiCertificationAuthority -CertificationAuthority ([pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'active'; scepServerUrl = 'https://{{CloudPKIFQDN}}/scep' }) -RequiredProperty 'scepServerUrl'
        }

        $result.id | Should -BeExactly 'ca-1'
        Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 0 -Exactly
    }

    It 'Should read the CA again until it is active and has the required property' {
        $script:Reads = 0
        Mock Invoke-MgGraphRequest {
            $script:Reads++
            if ($script:Reads -lt 2) {
                return [pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'signingPending' }
            }
            return [pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'active'; certificateDownloadUrl = 'data:application/x-x509-ca-cert;base64,AA==' }
        } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit {
            Wait-HydrationCloudPkiCertificationAuthority -CertificationAuthority ([pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'signingPending' }) -RequiredProperty 'certificateDownloadUrl' -DelaySeconds 1, 1, 1
        }

        $result.certificationAuthorityStatus | Should -BeExactly 'active'
        Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 2 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/cloudCertificationAuthority/ca-1' }
    }

    It 'Should return the last CA read when it never becomes ready' {
        Mock Invoke-MgGraphRequest { [pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'signingPending' } } -ModuleName IntuneHydrationKit

        $result = InModuleScope IntuneHydrationKit {
            Wait-HydrationCloudPkiCertificationAuthority -CertificationAuthority ([pscustomobject]@{ id = 'ca-1'; certificationAuthorityStatus = 'signingPending' }) -RequiredProperty 'scepServerUrl' -DelaySeconds 1, 1
        }

        $result.certificationAuthorityStatus | Should -BeExactly 'signingPending'
        Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Times 2 -Exactly
    }
}
