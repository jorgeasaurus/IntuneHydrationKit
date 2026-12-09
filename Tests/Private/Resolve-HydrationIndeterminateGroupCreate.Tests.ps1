#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Groups/Get-HydrationGroupLookupUri.ps1
    . $PSScriptRoot/../../Private/Groups/Select-HydrationGroupLookupMatch.ps1
    . $PSScriptRoot/../../Private/Groups/Resolve-HydrationIndeterminateGroupCreate.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Select-HydrationExistingMatch.ps1
    . $PSScriptRoot/../../Private/Hydration/New-HydrationResult.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    $script:HydrationMarker = 'Imported by Intune Hydration Kit'
    $script:HydrationMarkerAlt = 'Imported by Intune-Hydration-Kit'
}

Describe 'Resolve-HydrationIndeterminateGroupCreate' {
    BeforeEach {
        $script:groupDef = [pscustomobject]@{
            displayName          = '[IHD] Windows Devices'
            _OriginalDisplayName = 'Windows Devices'
        }
        Mock Write-Warning {}
    }

    It 'Should take the group with the exact prefixed name and the hydration marker' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' } {
            return @{ value = @(@{ id = 'exact-id'; displayName = '[IHD] Windows Devices'; description = 'Imported by Intune Hydration Kit' }) }
        }

        $result = Resolve-HydrationIndeterminateGroupCreate -GroupDefinition $script:groupDef -ResultTypeName 'DynamicGroup' -Reason 'No response'

        $result.Action | Should -Be 'Skipped'
        $result.Id | Should -Be 'exact-id'
    }

    It 'Should not take a group whose name differs in case' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' } {
            return @{ value = @(@{ id = 'look-alike-id'; displayName = '[IHD] windows devices'; description = 'Imported by Intune Hydration Kit' }) }
        }

        $result = Resolve-HydrationIndeterminateGroupCreate -GroupDefinition $script:groupDef -ResultTypeName 'DynamicGroup' -Reason 'No response'

        $result.Action | Should -Be 'Failed'
        $result.Id | Should -BeNullOrEmpty
        $result.Status | Should -BeLike 'Creation indeterminate*not retried*'
    }

    It 'Should not take an untagged group with the same name' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' } {
            return @{ value = @(@{ id = 'untagged-id'; displayName = '[IHD] Windows Devices'; description = 'Manual group' }) }
        }

        $result = Resolve-HydrationIndeterminateGroupCreate -GroupDefinition $script:groupDef -ResultTypeName 'DynamicGroup' -Reason 'No response'

        $result.Action | Should -Be 'Failed'
        $result.Id | Should -BeNullOrEmpty
    }

    It 'Should not take a tagged group with the legacy unprefixed name' {
        Mock Invoke-MgGraphRequest -ParameterFilter { $Method -eq 'GET' } {
            return @{ value = @(@{ id = 'legacy-id'; displayName = 'Windows Devices'; description = 'Imported by Intune Hydration Kit' }) }
        }

        $result = Resolve-HydrationIndeterminateGroupCreate -GroupDefinition $script:groupDef -ResultTypeName 'DynamicGroup' -Reason 'No response'

        $result.Action | Should -Be 'Failed'
        $result.Id | Should -BeNullOrEmpty
    }
}
