#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Baselines/Get-HydrationTenantScopeTagId.ps1
}

Describe 'Get-HydrationTenantScopeTagId' {
    It 'Should return every scope tag ID as a string' {
        Mock Get-GraphPagedResults { @(@{ id = '0' }, @{ id = 5 }) }

        Get-HydrationTenantScopeTagId | Should -Be @('0', '5')
        Should -Invoke Get-GraphPagedResults -Exactly 1 -ParameterFilter { $Uri -like 'beta/deviceManagement/roleScopeTags*' }
    }

    It 'Should throw when the Default scope tag is not in the list' {
        Mock Get-GraphPagedResults { @() }

        { Get-HydrationTenantScopeTagId } | Should -Throw '*Default scope tag*'
    }
}
