#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationTemplateNameMatch.ps1
    $script:ImportPrefix = '[IHD] '
}

Describe 'Test-HydrationTemplateNameMatch' {
    BeforeEach {
        $script:names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        [void]$script:names.Add('Foo')
    }

    It 'Should accept the prefixed name the kit creates' {
        Test-HydrationTemplateNameMatch -Name '[IHD] Foo' -KnownTemplateNames $script:names | Should -BeTrue
    }

    It 'Should accept the legacy unprefixed name' {
        Test-HydrationTemplateNameMatch -Name 'Foo' -KnownTemplateNames $script:names | Should -BeTrue
    }

    It 'Should reject a name whose prefix differs in case' {
        Test-HydrationTemplateNameMatch -Name '[ihd] Foo' -KnownTemplateNames $script:names | Should -BeFalse
    }

    It 'Should reject a prefixed name that differs in case from the template name' {
        Test-HydrationTemplateNameMatch -Name '[IHD] foo' -KnownTemplateNames $script:names | Should -BeFalse
    }

    It 'Should reject an unprefixed name that differs in case from the template name' {
        Test-HydrationTemplateNameMatch -Name 'FOO' -KnownTemplateNames $script:names | Should -BeFalse
    }
}
