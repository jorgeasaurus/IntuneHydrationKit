#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Baselines/Resolve-RepairedScopeTagId.ps1
}

Describe 'Resolve-RepairedScopeTagId' {
    It 'Should fall back to the Default scope tag when every ID is missing' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @('2') -TenantScopeTagId @('0') | Should -Be @('0')
    }

    It 'Should keep valid IDs and drop missing ones' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @('0', '2', '5') -TenantScopeTagId @('0', '5') | Should -Be @('0', '5')
    }

    It 'Should return nothing when every ID exists in the tenant' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @('0', '2') -TenantScopeTagId @('0', '2') | Should -BeNullOrEmpty
    }

    It 'Should return nothing for a policy without scope tags' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @() -TenantScopeTagId @('0') | Should -BeNullOrEmpty
    }

    It 'Should remove an existing ID that is declared stale' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @('2') -TenantScopeTagId @('0', '2') -StaleScopeTagId @('2') | Should -Be @('0')
    }

    It 'Should never remove the Default scope tag' {
        Resolve-RepairedScopeTagId -CurrentScopeTagId @('0') -TenantScopeTagId @('0') -StaleScopeTagId @('0') | Should -BeNullOrEmpty
    }
}
