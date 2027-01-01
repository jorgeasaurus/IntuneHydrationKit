#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\IntuneHydrationKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Shared Hydration Prefetch, Lookup, and Delete Helpers' {
    Context 'Get-HydrationPropertyValue and ConvertTo-HydrationOrderedHashtable' {
        It 'Should read values from hashtables, ordered dictionaries, PSObjects, and fall back on missing or null' {
            InModuleScope IntuneHydrationKit {
                Get-HydrationPropertyValue -InputObject @{ foo = 'bar' } -PropertyName 'foo' | Should -Be 'bar'
                Get-HydrationPropertyValue -InputObject ([pscustomobject]@{ foo = 42 }) -PropertyName 'foo' | Should -Be 42
                Get-HydrationPropertyValue -InputObject @{ foo = 'bar' } -PropertyName 'missing' -DefaultValue 'fallback' | Should -Be 'fallback'
                Get-HydrationPropertyValue -InputObject $null -PropertyName 'foo' -DefaultValue 'empty' | Should -Be 'empty'
            }
        }

        It 'Should convert PSObject NoteProperties and dictionaries into mutable OrderedDictionaries' {
            InModuleScope IntuneHydrationKit {
                $fromObj = ConvertTo-HydrationOrderedHashtable -InputObject ([pscustomobject]@{ a = 1; b = 'two' })
                $fromObj | Should -BeOfType [System.Collections.Specialized.OrderedDictionary]
                $fromObj['a'] | Should -Be 1
                $fromObj['c'] = 'added'
                $fromObj['c'] | Should -Be 'added'

                $fromHash = ConvertTo-HydrationOrderedHashtable -InputObject ([ordered]@{ x = 'y' })
                $fromHash['x'] | Should -Be 'y'
            }
        }
    }

    Context 'Get-HydrationExistingResourceMap' {
        It 'Should upgrade duplicate names to prefer kit-tagged records and deduplicate by id' {
            InModuleScope IntuneHydrationKit {
                Mock Get-GraphPagedResults {
                    param($ProcessItems)
                    & $ProcessItems @(
                        @{ id = 'untagged-1'; displayName = '[IHD] Filter A'; description = 'Manual' }
                        @{ id = 'tagged-2'; displayName = '[IHD] Filter A'; description = 'Imported by Intune Hydration Kit' }
                        @{ id = 'tagged-2'; displayName = '[IHD] Filter A'; description = 'Imported by Intune Hydration Kit' }
                    )
                }

                $map = Get-HydrationExistingResourceMap -ResourceLabel 'filters' -Endpoints @(
                    @{ Uri = 'beta/deviceManagement/assignmentFilters?$select=id,displayName,description'; Endpoint = 'beta/deviceManagement/assignmentFilters'; MarkerField = 'description' }
                )

                $map.FailedEndpoints | Should -BeNullOrEmpty
                $map.Items | Should -HaveCount 2
                $map.Lookup['[IHD] Filter A'].Id | Should -Be 'tagged-2'
                $map.Lookup['[IHD] Filter A'].IsTagged | Should -BeTrue
            }
        }

        It 'Should record failed endpoints without throwing so callers can fail closed' {
            InModuleScope IntuneHydrationKit {
                Mock Get-GraphPagedResults { throw 'HTTP 503 Service Unavailable' }
                Mock Write-Warning {}

                $map = Get-HydrationExistingResourceMap -ResourceLabel 'filters' -Endpoints @(
                    @{ Uri = 'beta/deviceManagement/assignmentFilters'; Endpoint = 'beta/deviceManagement/assignmentFilters' }
                )

                $map.FailedEndpoints | Should -Contain 'beta/deviceManagement/assignmentFilters'
                $map.FailedErrors['beta/deviceManagement/assignmentFilters'] | Should -Not -BeNullOrEmpty
                $map.Items | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Select-HydrationPrefetchedMatch' {
        It 'Should match prefixed first, legacy unprefixed when non-strict, and ignore legacy in strict mode' {
            InModuleScope IntuneHydrationKit {
                $existing = @{
                    'Legacy Filter' = @{ Id = 'legacy-1'; IsTagged = $true }
                    'Untagged'      = @{ Id = 'untagged-1'; IsTagged = $false }
                }

                $legacyHit = Select-HydrationPrefetchedMatch -ExistingMap $existing -PrefixedName '[IHD] Legacy Filter' -LegacyNames @('Legacy Filter') -RequireTagged -StrictPrefix $false
                $legacyHit.Kind | Should -Be 'Found'
                $legacyHit.MatchType | Should -Be 'LegacyUnprefixed'
                $legacyHit.Id | Should -Be 'legacy-1'

                $strictMiss = Select-HydrationPrefetchedMatch -ExistingMap $existing -PrefixedName '[lab] Legacy Filter' -LegacyNames @('Legacy Filter') -RequireTagged -StrictPrefix $true
                $strictMiss.Kind | Should -Be 'NotFound'

                $untaggedMiss = Select-HydrationPrefetchedMatch -ExistingMap $existing -PrefixedName 'Untagged' -RequireTagged -StrictPrefix $false
                $untaggedMiss.Kind | Should -Be 'NotFound'
            }
        }
    }

    Context 'Resolve-HydrationDeleteList' {
        It 'Should enforce prefix, template scope, and required state for namePrefixAndTemplate strategy' {
            InModuleScope IntuneHydrationKit {
                Mock Write-HydrationLog {}
                $knownNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                @('Require MFA', '[IHD] Require MFA', 'Block Legacy', '[IHD] Block Legacy') | ForEach-Object { [void]$knownNames.Add($_) }

                $items = @(
                    @{ Name = '[IHD] Require MFA'; Id = 'ca-1'; State = 'disabled'; Endpoint = 'beta/identity/conditionalAccess/policies' }
                    @{ Name = '[IHD] Block Legacy'; Id = 'ca-2'; State = 'enabled'; Endpoint = 'beta/identity/conditionalAccess/policies' }
                    @{ Name = 'Require MFA'; Id = 'ca-3'; State = 'disabled'; Endpoint = 'beta/identity/conditionalAccess/policies' }
                    @{ Name = '[IHD] Custom Admin Policy'; Id = 'ca-4'; State = 'disabled'; Endpoint = 'beta/identity/conditionalAccess/policies' }
                )

                $plan = Resolve-HydrationDeleteList `
                    -Items $items `
                    -KnownTemplateNames $knownNames `
                    -ResultType 'ConditionalAccessPolicy' `
                    -Strategy 'namePrefixAndTemplate' `
                    -NamePrefix '[IHD] ' `
                    -RequiredState 'disabled'

                $plan.Candidates | Should -HaveCount 1
                $plan.Candidates[0].Id | Should -Be 'ca-1'
                $plan.SkipResults | Should -HaveCount 2
                @($plan.SkipResults | Where-Object { $_.Id -eq 'ca-2' })[0].Status | Should -BeLike '*must be disabled*'
                @($plan.SkipResults | Where-Object { $_.Id -eq 'ca-3' })[0].Status | Should -BeLike '*name does not carry the import prefix*'
            }
        }
    }
}
