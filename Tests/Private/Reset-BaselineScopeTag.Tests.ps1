#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Baselines/Reset-BaselineScopeTag.ps1
}

Describe 'Reset-BaselineScopeTag' {
    It 'Should replace a tenant-specific scope tag ID with the Default scope tag' {
        $body = [PSCustomObject]@{ name = 'Policy'; roleScopeTagIds = @('2') }

        Reset-BaselineScopeTag -InputObject $body

        @($body.roleScopeTagIds) | Should -Be @('0')
    }

    It 'Should collapse multiple scope tag IDs to the Default scope tag' {
        $body = [PSCustomObject]@{ name = 'Policy'; roleScopeTagIds = @('0', '5', '12') }

        Reset-BaselineScopeTag -InputObject $body

        @($body.roleScopeTagIds) | Should -Be @('0')
    }

    It 'Should not add roleScopeTagIds when the property is absent' {
        $body = [PSCustomObject]@{ name = 'Policy' }

        Reset-BaselineScopeTag -InputObject $body

        $body.PSObject.Properties['roleScopeTagIds'] | Should -BeNullOrEmpty
    }

    It 'Should normalize hashtable bodies' {
        $body = @{ name = 'Policy'; roleScopeTagIds = @('2') }

        Reset-BaselineScopeTag -InputObject $body

        @($body['roleScopeTagIds']) | Should -Be @('0')
    }
}
