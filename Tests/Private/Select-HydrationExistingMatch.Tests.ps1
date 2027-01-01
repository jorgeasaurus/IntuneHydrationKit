#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationLookupResult.ps1
    . $PSScriptRoot/../../Private/Hydration/Select-HydrationExistingMatch.ps1
    $script:HydrationMarker = 'Imported by Intune Hydration Kit'
    $script:HydrationMarkerAlt = 'Imported by Intune-Hydration-Kit'
}

Describe 'Select-HydrationExistingMatch' {
    BeforeEach {
        $script:lookAlike = [pscustomobject]@{ id = 'look-alike'; displayName = '[IHD] windows devices'; description = 'Imported by Intune Hydration Kit' }
        $script:untagged = [pscustomobject]@{ id = 'untagged'; displayName = '[IHD] Windows Devices'; description = 'Manual group' }
        $script:tagged = [pscustomobject]@{ id = 'tagged'; displayName = '[IHD] Windows Devices'; description = 'Imported by Intune Hydration Kit' }
    }

    It 'Should match names case-insensitively by default' {
        $match = Select-HydrationExistingMatch -Candidates @($script:lookAlike) -Name '[IHD] Windows Devices'

        $match.id | Should -Be 'look-alike'
    }

    It 'Should fall back to an untagged match by default' {
        $match = Select-HydrationExistingMatch -Candidates @($script:untagged) -Name '[IHD] Windows Devices' -PreferTagged

        $match.id | Should -Be 'untagged'
    }

    It 'Should reject a name that differs in case with -CaseSensitive' {
        $match = Select-HydrationExistingMatch -Candidates @($script:lookAlike) -Name '[IHD] Windows Devices' -CaseSensitive

        $match | Should -BeNullOrEmpty
    }

    It 'Should reject an untagged candidate with -RequireTagged' {
        $match = Select-HydrationExistingMatch -Candidates @($script:untagged) -Name '[IHD] Windows Devices' -RequireTagged

        $match | Should -BeNullOrEmpty
    }

    It 'Should return the exact tagged candidate with -CaseSensitive -RequireTagged' {
        $match = Select-HydrationExistingMatch -Candidates @($script:lookAlike, $script:untagged, $script:tagged) -Name '[IHD] Windows Devices' -CaseSensitive -RequireTagged

        $match.id | Should -Be 'tagged'
    }

    It 'Should preserve PowerShell -eq matching in non-strict mode while enforcing ordinal equality in strict mode' {
        $softHyphenCandidate = [pscustomobject]@{
            id          = 'soft-hyphen'
            displayName = "[IHD] Windows`u{00AD} Devices"
            description = 'Imported by Intune Hydration Kit'
        }

        $nonStrict = Select-HydrationExistingMatch -Candidates @($softHyphenCandidate) -Name '[IHD] Windows Devices' -AsLookupResult
        $nonStrict.Kind | Should -BeExactly 'Found'
        $nonStrict.Id | Should -BeExactly 'soft-hyphen'
        $nonStrict.MatchType | Should -BeExactly 'Normalized'

        $strict = Select-HydrationExistingMatch -Candidates @($softHyphenCandidate) -Name '[IHD] Windows Devices' -CaseSensitive -AsLookupResult
        $strict.Kind | Should -BeExactly 'NotFound'
    }
}
