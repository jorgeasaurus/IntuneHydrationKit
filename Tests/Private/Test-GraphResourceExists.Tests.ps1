#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-GraphStatusError {
        param(
            [System.Net.HttpStatusCode]$StatusCode,
            [string]$Code,
            [string]$Message = 'Graph error'
        )

        $exception = [System.Exception]::new("Response status code does not indicate success: $([int]$StatusCode).")
        $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $StatusCode }) -Force
        $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'GraphError', 'NotSpecified', $null)
        if ($Code) {
            $errorRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = $Message } } | ConvertTo-Json -Compress))
        }
        return $errorRecord
    }
}

Describe 'Test-GraphResourceExists' {
    It 'Should return true when GET succeeds' {
        Mock Invoke-MgGraphRequest { @{ id = 'policy-1' } } -ModuleName IntuneHydrationKit

        $exists = InModuleScope IntuneHydrationKit {
            Test-GraphResourceExists -Uri 'beta/deviceManagement/configurationPolicies/policy-1'
        }

        $exists | Should -BeTrue
    }

    It 'Should return false when GET returns 404' {
        Mock Invoke-MgGraphRequest {
            throw (New-GraphStatusError -StatusCode NotFound -Code 'NotFound')
        } -ModuleName IntuneHydrationKit

        $exists = InModuleScope IntuneHydrationKit {
            Test-GraphResourceExists -Uri 'beta/deviceManagement/configurationPolicies/policy-1'
        }

        $exists | Should -BeFalse
    }

    It 'Should return false when GET returns 400 ResourceNotFound' {
        Mock Invoke-MgGraphRequest {
            throw (New-GraphStatusError -StatusCode BadRequest -Code 'ResourceNotFound' -Message 'An error has occurred')
        } -ModuleName IntuneHydrationKit

        $exists = InModuleScope IntuneHydrationKit {
            Test-GraphResourceExists -Uri 'beta/deviceManagement/configurationPolicies/policy-1'
        }

        $exists | Should -BeFalse
    }

    It 'Should rethrow <Label>' -ForEach @(
        @{ Label = 'non-ResourceNotFound 400 BadRequest'; StatusCode = [System.Net.HttpStatusCode]::BadRequest; Code = 'BadRequest' }
        @{ Label = '403 Forbidden'; StatusCode = [System.Net.HttpStatusCode]::Forbidden; Code = 'Forbidden' }
        @{ Label = '500 InternalServerError'; StatusCode = [System.Net.HttpStatusCode]::InternalServerError; Code = 'InternalServerError' }
    ) {
        $err = New-GraphStatusError -StatusCode $StatusCode -Code $Code
        Mock Invoke-MgGraphRequest { throw $err }.GetNewClosure() -ModuleName IntuneHydrationKit

        {
            InModuleScope IntuneHydrationKit {
                Test-GraphResourceExists -Uri 'beta/deviceManagement/configurationPolicies/policy-1'
            }
        } | Should -Throw "*$([int]$StatusCode)*"
    }
}
