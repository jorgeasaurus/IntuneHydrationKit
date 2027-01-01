#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ManifestPath = Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1'
    Import-Module $script:ManifestPath -Force
}

Describe 'New-HydrationLookupResult' {
    Context 'Variant shapes and fail-closed contract' {
        It 'Should construct a Found lookup result and derive Id and DisplayName from Item' {
            $item = [pscustomobject]@{ id = 'obj-1'; displayName = '[IHD] Device Filter' }
            $result = InModuleScope IntuneHydrationKit -Parameters @{ Target = $item } {
                New-HydrationLookupResult -Kind Found -Item $Target -MatchType Exact
            }

            $result.Kind | Should -BeExactly 'Found'
            $result.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.LookupResult'
            $result.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.LookupResult.Found'
            $result.Item | Should -Be $item
            $result.Id | Should -BeExactly 'obj-1'
            $result.DisplayName | Should -BeExactly '[IHD] Device Filter'
            $result.MatchType | Should -BeExactly 'Exact'
            $result.PSObject.Properties['Message'] | Should -BeNullOrEmpty
        }

        It 'Should construct a NotFound lookup result carrying only Kind and QueriedName' {
            $result = InModuleScope IntuneHydrationKit {
                New-HydrationLookupResult -Kind NotFound -QueriedName '[IHD] Missing Policy'
            }

            $result.Kind | Should -BeExactly 'NotFound'
            $result.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.LookupResult.NotFound'
            $result.QueriedName | Should -BeExactly '[IHD] Missing Policy'
            $result.PSObject.Properties.Name | Should -Be @('Kind', 'QueriedName')
        }

        It 'Should construct a Failed lookup result with optional HttpStatus and ErrorCode' {
            $result = InModuleScope IntuneHydrationKit {
                New-HydrationLookupResult `
                    -Kind Failed `
                    -QueriedName '[IHD] Group' `
                    -Message 'Service unavailable' `
                    -HttpStatus 503 `
                    -ErrorCode 'ServiceUnavailable'
            }

            $result.Kind | Should -BeExactly 'Failed'
            $result.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.LookupResult.Failed'
            $result.QueriedName | Should -BeExactly '[IHD] Group'
            $result.Message | Should -BeExactly 'Service unavailable'
            $result.HttpStatus | Should -Be 503
            $result.ErrorCode | Should -BeExactly 'ServiceUnavailable'
            $result.PSObject.Properties['Item'] | Should -BeNullOrEmpty
        }

        It 'Should omit HttpStatus and ErrorCode on Failed when not provided' {
            $result = InModuleScope IntuneHydrationKit {
                New-HydrationLookupResult -Kind Failed -QueriedName '[IHD] Group' -Message 'Timeout'
            }

            $result.PSObject.Properties['HttpStatus'] | Should -BeNullOrEmpty
            $result.PSObject.Properties['ErrorCode'] | Should -BeNullOrEmpty
        }

        It 'Should reject unknown Kind or MatchType values via ValidateSet' {
            { InModuleScope IntuneHydrationKit { New-HydrationLookupResult -Kind 'Unknown' } } | Should -Throw
            { InModuleScope IntuneHydrationKit { New-HydrationLookupResult -Kind Found -MatchType 'Fuzzy' } } | Should -Throw
        }
    }

    Context 'Select-HydrationExistingMatch -AsLookupResult integration' {
        It 'Should return Found with MatchType <ExpectedMatchType> and NotFound when absent' -ForEach @(
            @{ CandidateName = '[IHD] Windows Devices'; ExpectedMatchType = 'Exact' }
            @{ CandidateName = '[ihd] windows devices'; ExpectedMatchType = 'Normalized' }
            @{ CandidateName = 'Windows Devices'; ExpectedMatchType = 'LegacyUnprefixed' }
        ) {
            $lookup = InModuleScope IntuneHydrationKit -Parameters @{ CandName = $CandidateName } {
                $candidate = [pscustomobject]@{
                    id          = 'grp-1'
                    displayName = $CandName
                    description = 'Imported by Intune Hydration Kit'
                }
                Select-HydrationExistingMatch `
                    -Candidates @($candidate) `
                    -Name '[IHD] Windows Devices' `
                    -LegacyName 'Windows Devices' `
                    -PreferTagged `
                    -AsLookupResult
            }

            $lookup.Kind | Should -BeExactly 'Found'
            $lookup.Id | Should -BeExactly 'grp-1'
            $lookup.MatchType | Should -BeExactly $ExpectedMatchType
            $lookup.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.LookupResult'
        }

        It 'Should return NotFound via -AsLookupResult when no candidate matches' {
            $lookup = InModuleScope IntuneHydrationKit {
                Select-HydrationExistingMatch `
                    -Candidates @() `
                    -Name '[IHD] Missing Policy' `
                    -AsLookupResult
            }

            $lookup.Kind | Should -BeExactly 'NotFound'
            $lookup.QueriedName | Should -BeExactly '[IHD] Missing Policy'
        }
    }

    Context 'Reload safety and New-HydrationResult smoke-results.schema.json fidelity' {
        It 'Should bind LookupResult and HydrationResult across double Import-Module -Force reload' {
            $lookupBefore = InModuleScope IntuneHydrationKit {
                New-HydrationLookupResult -Kind Found -Id 'id-1' -DisplayName '[IHD] Policy' -MatchType Exact
            }
            $resultBefore = New-HydrationResult -Name '[smokeps] Policy' -Action 'Created' -Status 'Success' -Id 'id-1' -ImportKey 'deviceFilters'

            Import-Module $script:ManifestPath -Force
            Import-Module $script:ManifestPath -Force

            function Test-AcceptLookup {
                param(
                    [Parameter(Mandatory)]
                    [PSTypeName('IntuneHydrationKit.LookupResult')]
                    [PSCustomObject]$Lookup
                )
                return "$($Lookup.Kind):$($Lookup.Id)"
            }

            function Test-AcceptHydrationResult {
                param(
                    [Parameter(Mandatory)]
                    [PSTypeName('IntuneHydrationKit.HydrationResult')]
                    [PSCustomObject]$Result
                )
                return "$($Result.Action):$($Result.Name)"
            }

            Test-AcceptLookup -Lookup $lookupBefore | Should -BeExactly 'Found:id-1'
            Test-AcceptHydrationResult -Result $resultBefore | Should -BeExactly 'Created:[smokeps] Policy'
            { Test-AcceptLookup -Lookup ([pscustomobject]@{ Kind = 'Found' }) } | Should -Throw
            { Test-AcceptHydrationResult -Result ([pscustomobject]@{ Action = 'Created' }) } | Should -Throw
        }

        It 'Should preserve exact JSON serialization and validate through ConvertTo-SmokeResult.ps1 against smoke-results.schema.json' {
            $r1 = New-HydrationResult -Name '[smokeps] Filter A' -Type 'DeviceFilter' -Action 'Created' -Status 'Success' -Id 'f-1' -ImportKey 'deviceFilters' -TemplatePath 'Filters/Windows.json'
            $r2 = New-HydrationResult -Name 'App B - [smokeps]' -Type 'WinGetApp' -Action 'Created' -Status 'Success' -Id 'a-2' -ImportKey 'mobileApps' -Attempts 2
            $r3 = New-HydrationResult -Name '[smokeps] CA Policy' -Type 'ConditionalAccessPolicy' -Action 'Skipped' -Status 'Requires Premium P2 license' -ImportKey 'conditionalAccess'
            $r4 = New-HydrationResult -Name '[smokeps] Failed Item' -Type 'CompliancePolicy' -Action 'Failed' -Status 'HTTP 400 - Invalid request - 1267: Cannot create' -HttpStatus 400 -ErrorCode 'BadRequest' -ImportKey 'complianceTemplates'

            # Raw result objects must not leak PSTypeName and must omit Attempts when 0
            $rawParsed = ($r1 | ConvertTo-Json -Depth 5 -Compress) | ConvertFrom-Json -AsHashtable
            $rawParsed.ContainsKey('PSTypeName') | Should -BeFalse
            $rawParsed.ContainsKey('Attempts') | Should -BeFalse

            $summaryPath = Join-Path $TestDrive 'Hydration-Summary.json'
            $smokeOutPath = Join-Path $TestDrive 'smoke-results.json'
            @{ Results = @($r1, $r2, $r3, $r4) } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $summaryPath -Encoding utf8

            $converter = Join-Path $script:RepoRoot 'scripts/smoke/ConvertTo-SmokeResult.ps1'
            $schemaPath = Join-Path $script:RepoRoot 'smoke/smoke-results.schema.json'

            & $converter `
                -ReportPath $summaryPath `
                -Slice core `
                -Phase create `
                -Mode offline `
                -Prefix '[smokeps] ' `
                -ToolSha '0000000000000000000000000000000000000000' `
                -OutFile $smokeOutPath

            $smokeJson = Get-Content -LiteralPath $smokeOutPath -Raw -Encoding utf8
            (Test-Json -Json $smokeJson -SchemaFile $schemaPath) | Should -BeTrue

            $smokeData = $smokeJson | ConvertFrom-Json -Depth 10
            $smokeData.items.Count | Should -Be 4
            $smokeData.items[0].outcome | Should -BeExactly 'created'
            $smokeData.items[0].PSObject.Properties['attempts'] | Should -BeNullOrEmpty
            $smokeData.items[1].outcome | Should -BeExactly 'created'
            $smokeData.items[1].attempts | Should -Be 2
            $smokeData.items[2].outcome | Should -BeExactly 'skipped-gated'
            $smokeData.items[3].outcome | Should -BeExactly 'failed'
            $smokeData.items[3].graphStatus | Should -Be 400
            $smokeData.items[3].graphCode | Should -BeExactly 'BadRequest'
            $smokeData.items[3].subCode | Should -BeExactly '1267'
        }
    }
}
