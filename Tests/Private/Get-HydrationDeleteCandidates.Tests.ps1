#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Get-HydrationGraphEnvironmentInfo.ps1
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
    . $PSScriptRoot/../../Private/Graph/Test-GraphResourceNotFound.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationTemplateNameMatch.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationDeleteDecision.ps1
    . $PSScriptRoot/../../Private/Hydration/Resolve-HydrationDeleteDecision.ps1
    . $PSScriptRoot/../../Private/Hydration/Resolve-HydrationMarkedDeleteCandidate.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationDeleteCandidates.ps1

    function Get-TestTemplateNameSet {
        param(
            [Parameter(Mandatory)]
            [string[]]$Name
        )

        $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($currentName in $Name) {
            [void]$names.Add($currentName)
        }
        return $names
    }
}

Describe 'Get-HydrationDeleteCandidates' {
    BeforeEach {
        $script:ImportPrefix = '[IHD] '
        $script:HydrationMarker = 'Imported by Intune Hydration Kit'
        $script:HydrationMarkerAlt = 'Imported by Intune-Hydration-Kit'
    }

    It 'Should return marked objects that match the current template set' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
            )
        }
        Mock Invoke-MgGraphRequest {}

        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy'))

        $result | Should -HaveCount 1
        $result[0].Name | Should -Be '[IHD] Test Policy'
        $result[0].Url | Should -Be '/deviceManagement/deviceConfigurations/policy-1'
        Should -Invoke Invoke-MgGraphRequest -Times 0
    }

    It 'Should fail closed when the template name set is empty' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
            )
        }
        Mock Invoke-MgGraphRequest {}

        $emptyNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames $emptyNames)

        $result | Should -BeNullOrEmpty
        Should -Invoke Invoke-MgGraphRequest -Times 0
    }

    It 'Should use a targeted GET when the list response omits marker fields' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy' }
            )
        }
        Mock Invoke-MgGraphRequest {
            @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
        } -ParameterFilter {
            $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/deviceConfigurations/policy-1'
        }

        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy'))

        $result | Should -HaveCount 1
        $result[0].Name | Should -Be '[IHD] Test Policy'
        Should -Invoke Invoke-MgGraphRequest -Times 1 -ParameterFilter {
            $Method -eq 'GET' -and $Uri -eq 'beta/deviceManagement/deviceConfigurations/policy-1'
        }
    }

    It 'Should skip objects whose full object still lacks the hydration marker' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy' }
            )
        }
        Mock Invoke-MgGraphRequest {
            @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Created manually' }
        }

        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy'))

        $result | Should -BeNullOrEmpty
    }

    It 'Should skip out-of-scope template names without fetching the full object' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Other Policy'; description = 'Imported by Intune Hydration Kit' }
            )
        }
        Mock Invoke-MgGraphRequest {}

        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy'))

        $result | Should -BeNullOrEmpty
        Should -Invoke Invoke-MgGraphRequest -Times 0
    }

    It 'Should skip objects rejected by the candidate filter' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit'; '@odata.type' = '#microsoft.graph.expectedType' }
                @{ id = 'policy-2'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit'; '@odata.type' = '#microsoft.graph.otherType' }
            )
        }
        Mock Invoke-MgGraphRequest {}

        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy') `
                -CandidateFilter { param($candidate) [string]$candidate.'@odata.type' -eq '#microsoft.graph.expectedType' })

        $result | Should -HaveCount 1
        $result[0].Id | Should -Be 'policy-1'
        Should -Invoke Invoke-MgGraphRequest -Times 0
    }

    It 'Should accept InputObject candidates when CandidateFilter is omitted or null' {
        Mock Invoke-MgGraphRequest {}

        $result = @(Get-HydrationDeleteCandidates `
                -InputObject @(
                    @{
                        id          = 'nested-1'
                        displayName = '[IHD] Test Policy'
                        description = 'Imported by Intune Hydration Kit'
                        DeleteUrl   = '/deviceManagement/nested/nested-1'
                    }
                ) `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy') `
                -CandidateFilter $null)

        $result | Should -HaveCount 1
        $result[0].Id | Should -Be 'nested-1'
        $result[0].Url | Should -Be '/deviceManagement/nested/nested-1'
        Should -Invoke Invoke-MgGraphRequest -Times 0
    }

    It 'Should record failed endpoints in ListFailures while keeping candidates from healthy endpoints' {
        Mock Get-GraphPagedResults {
            if ($Uri -eq 'beta/deviceManagement/deviceConfigurations') {
                throw 'Service unavailable'
            }
            return @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy'; description = 'Imported by Intune Hydration Kit' }
            )
        }
        Mock Invoke-MgGraphRequest {}

        $listFailures = [System.Collections.Generic.List[object]]::new()
        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint @('beta/deviceManagement/deviceConfigurations', 'beta/deviceManagement/configurationPolicies') `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy') `
                -ListFailures $listFailures `
                -WarningAction SilentlyContinue)

        $result | Should -HaveCount 1
        $result[0].Id | Should -Be 'policy-1'
        $listFailures | Should -HaveCount 1
        $listFailures[0].Endpoint | Should -Be 'beta/deviceManagement/deviceConfigurations'
        $listFailures[0].ErrorRecord.Exception.Message | Should -Be 'Service unavailable'
    }

    It 'Should record non-404 marker verification failures in ListFailures instead of silently skipping' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-1'; displayName = '[IHD] Test Policy' }
            )
        }
        Mock Invoke-MgGraphRequest {
            $ex = [System.Exception]::new('Too many requests')
            $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 429 -Force
            throw [System.Management.Automation.ErrorRecord]::new($ex, 'Throttle', 'LimitsExceeded', $null)
        }

        $listFailures = [System.Collections.Generic.List[object]]::new()
        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy') `
                -ListFailures $listFailures `
                -WarningAction SilentlyContinue)

        $result | Should -BeNullOrEmpty
        $listFailures | Should -HaveCount 1
        $listFailures[0].Endpoint | Should -Be '[IHD] Test Policy'
        $listFailures[0].IsVerificationFailure | Should -BeTrue
        $listFailures[0].Message | Should -BeLike '*Could not verify ownership; not deleted*'
    }

    It 'Should skip without recording a failure when marker verification GET returns 404' {
        Mock Get-GraphPagedResults {
            @(
                @{ id = 'policy-gone'; displayName = '[IHD] Test Policy' }
            )
        }
        Mock Invoke-MgGraphRequest {
            $ex = [System.Exception]::new('Not found')
            $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 404 -Force
            throw [System.Management.Automation.ErrorRecord]::new($ex, 'NotFound', 'ObjectNotFound', $null)
        }

        $listFailures = [System.Collections.Generic.List[object]]::new()
        $result = @(Get-HydrationDeleteCandidates `
                -Endpoint 'beta/deviceManagement/deviceConfigurations' `
                -KnownTemplateNames (Get-TestTemplateNameSet -Name 'Test Policy') `
                -ListFailures $listFailures)

        $result | Should -BeNullOrEmpty
        $listFailures | Should -BeNullOrEmpty
    }
}
