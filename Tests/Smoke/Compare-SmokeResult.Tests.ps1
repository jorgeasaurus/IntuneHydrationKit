#Requires -Modules Pester

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '../../scripts/smoke/Compare-SmokeResult.ps1'
    $script:Fixtures = Join-Path $PSScriptRoot 'Fixtures'
    Import-Module (Join-Path $PSScriptRoot '../../scripts/smoke/SmokeCommon.psm1') -Force

    function Invoke-Compare {
        param([string]$Module, [string]$WebApp, [switch]$WithCatalogs)

        $outFile = Join-Path $TestDrive 'parity.json'
        $arguments = @{
            ModuleResultsPath    = Join-Path $script:Fixtures $Module
            WebAppResultsPath    = Join-Path $script:Fixtures $WebApp
            ExpectedOutcomesPath = Join-Path $script:Fixtures 'expected-outcomes.json'
            OutFile              = $outFile
        }
        if ($WithCatalogs) {
            $arguments.ModuleCatalogManifestPath = Join-Path $script:Fixtures 'catalog-module.json'
            $arguments.WebAppCatalogManifestPath = Join-Path $script:Fixtures 'catalog-webapp.json'
        }
        & $script:ScriptPath @arguments
        return Read-SmokeJson -Path $outFile
    }

    function Get-Record {
        param($Parity, [string]$Name)

        return , @($Parity.items | Where-Object { $_.name -eq $Name })
    }
}

Describe 'Compare-SmokeResult' {
    Context 'Both tools ran the core create phase' {
        BeforeAll {
            $script:Parity = Invoke-Compare -Module 'parity-module-core-create.json' -WebApp 'parity-webapp-core-create.json'
        }

        It "Should put '<Name>' in the case <Case>" -ForEach @(
            @{ Name = 'Block legacy authentication'; Case = 'match'; Finding = $false }
            @{ Name = 'Windows 11 devices'; Case = 'match'; Finding = $false }
            @{ Name = 'Block all agent users from accessing resources'; Case = 'known-difference'; Finding = $false }
            @{ Name = 'Linux compliance'; Case = 'same-failure'; Finding = $false }
            @{ Name = 'Autopilot profile'; Case = 'different-failure'; Finding = $false }
            @{ Name = 'Require multifactor authentication for all users'; Case = 'parity-regression'; Finding = $true }
            @{ Name = 'Secure account recovery with identity verification (Preview)'; Case = 'only-in-module'; Finding = $false }
            @{ Name = 'Module only policy'; Case = 'only-in-module'; Finding = $true }
            @{ Name = 'Web app only policy'; Case = 'only-in-webapp'; Finding = $true }
            @{ Name = 'All Windows devices'; Case = 'ambiguous'; Finding = $false }
        ) {
            $records = Get-Record -Parity $script:Parity -Name $Name

            $records | Should -HaveCount 1
            $records[0].case | Should -BeExactly $Case
            $records[0].finding | Should -Be $Finding
        }

        It 'Should give a known difference the reason and issue of its entry, and both items' {
            $record = (Get-Record -Parity $script:Parity -Name 'Block all agent users from accessing resources')[0]

            $record.reason | Should -Be 'Needs an agent licence.'
            $record.entryIssue | Should -Be 'jorgeasaurus/IntuneHydrationKit#48'
            $record.module[0].outcome | Should -Be 'skipped-gated'
            $record.module[0].subCode | Should -Be '1267'
            $record.webapp[0].outcome | Should -Be 'skipped-gated'
            $record.webapp[0].subCode | Should -Be '1267'
            $record.webapp[0].message | Should -BeExactly 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        }

        It 'Should give an allowed only-in item the reason from onlyIn' {
            $record = (Get-Record -Parity $script:Parity -Name 'Secure account recovery with identity verification (Preview)')[0]

            $record.reason | Should -Be 'The web app excludes this file.'
            @($record.webapp) | Should -HaveCount 0
        }

        It 'Should join items of the same name from different template files on the template path' {
            $records = Get-Record -Parity $script:Parity -Name 'Baseline - Smartscreen Enhanced Phishing Protection'

            $records | Should -HaveCount 2
            foreach ($record in $records) {
                $record.case | Should -Be 'match'
                $record.module[0].templatePath | Should -Be $record.webapp[0].templatePath
            }
        }

        It 'Should not guess when the category and name key is not unique within a tool' {
            $record = (Get-Record -Parity $script:Parity -Name 'All Windows devices')[0]

            @($record.module) | Should -HaveCount 2
            @($record.webapp) | Should -HaveCount 1
        }

        It 'Should report mobileApps as not comparable, with outcome counts per tool, and never join it' {
            $notComparable = @($script:Parity.notComparable)

            $notComparable | Should -HaveCount 1
            $notComparable[0].category | Should -Be 'mobileApps'
            $notComparable[0].reason | Should -Be 'No shared app catalog.'
            $notComparable[0].module.total | Should -Be 2
            $notComparable[0].module.outcomes.created | Should -Be 1
            $notComparable[0].module.outcomes.failed | Should -Be 1
            $notComparable[0].webapp.total | Should -Be 2
            $notComparable[0].webapp.outcomes.created | Should -Be 2
            @($script:Parity.items | Where-Object { $_.category -eq 'mobileApps' }) | Should -HaveCount 0
        }

        It 'Should count cases and findings without the mobileApps items' {
            $script:Parity.evaluated | Should -BeTrue
            $script:Parity.reason | Should -BeNullOrEmpty
            $script:Parity.slice | Should -Be 'core'
            $script:Parity.phase | Should -Be 'create'
            $script:Parity.findings | Should -Be 3
            $script:Parity.summary.match | Should -Be 4
            $script:Parity.summary.'known-difference' | Should -Be 1
            $script:Parity.summary.'same-failure' | Should -Be 1
            $script:Parity.summary.'different-failure' | Should -Be 1
            $script:Parity.summary.'parity-regression' | Should -Be 1
            $script:Parity.summary.'only-in-module' | Should -Be 2
            $script:Parity.summary.'only-in-webapp' | Should -Be 1
            $script:Parity.summary.ambiguous | Should -Be 1
            $script:Parity.summary.'catalog-differs' | Should -Be 0
            @($script:Parity.items) | Should -HaveCount 12
        }

        It 'Should report both catalog SHAs and the pin drift between them' {
            $script:Parity.moduleCatalogSha | Should -Be '1111111111111111111111111111111111111111'
            $script:Parity.webappCatalogSha | Should -Be '3333333333333333333333333333333333333333'
            $script:Parity.pinDrift | Should -BeTrue
        }
    }

    Context 'Only mobileApps ran' {
        It 'Should join nothing and report the counts per tool' {
            $paths = @{}
            foreach ($tool in 'module', 'webapp') {
                $results = Read-SmokeJson -Path (Join-Path $script:Fixtures "parity-$tool-core-create.json")
                $results.slice = 'apps'
                $results.items = @($results.items | Where-Object { $_.category -eq 'mobileApps' })
                $paths[$tool] = Join-Path $TestDrive "$tool-apps-create.json"
                Write-SmokeJson -InputObject $results -Path $paths[$tool]
            }
            $outFile = Join-Path $TestDrive 'apps-parity.json'

            & $script:ScriptPath -ModuleResultsPath $paths.module -WebAppResultsPath $paths.webapp -ExpectedOutcomesPath (Join-Path $script:Fixtures 'expected-outcomes.json') -OutFile $outFile
            $parity = Read-SmokeJson -Path $outFile

            $parity.evaluated | Should -BeTrue
            $parity.findings | Should -Be 0
            $parity.summary.match | Should -Be 0
            @($parity.items) | Should -HaveCount 0
            @($parity.notComparable)[0].module.total | Should -Be 2
            @($parity.notComparable)[0].webapp.total | Should -Be 2
        }
    }

    Context 'Both catalog manifests are given' {
        BeforeAll {
            $script:Parity = Invoke-Compare -Module 'parity-module-core-create.json' -WebApp 'parity-webapp-core-create.json' -WithCatalogs
        }

        It "Should put '<Name>' in the case <Case>" -ForEach @(
            @{ Name = 'Require multifactor authentication for all users'; Case = 'catalog-differs'; Finding = $false }
            @{ Name = 'Web app only policy'; Case = 'catalog-differs'; Finding = $false }
            @{ Name = 'Module only policy'; Case = 'only-in-module'; Finding = $true }
            @{ Name = 'Block legacy authentication'; Case = 'match'; Finding = $false }
        ) {
            $records = Get-Record -Parity $script:Parity -Name $Name

            $records | Should -HaveCount 1
            $records[0].case | Should -BeExactly $Case
            $records[0].finding | Should -Be $Finding
        }

        It 'Should leave only the finding the catalogs do not explain' {
            $script:Parity.findings | Should -Be 1
            $script:Parity.summary.'catalog-differs' | Should -Be 2
        }

        It 'Should refuse one manifest without the other' {
            $arguments = @{
                ModuleResultsPath         = Join-Path $script:Fixtures 'parity-module-core-create.json'
                WebAppResultsPath         = Join-Path $script:Fixtures 'parity-webapp-core-create.json'
                ExpectedOutcomesPath      = Join-Path $script:Fixtures 'expected-outcomes.json'
                ModuleCatalogManifestPath = Join-Path $script:Fixtures 'catalog-module.json'
                OutFile                   = Join-Path $TestDrive 'one-manifest.json'
            }

            { & $script:ScriptPath @arguments } | Should -Throw '*both*'
        }
    }

    Context 'Parity cannot be evaluated' {
        It 'Should not evaluate parity when <Case>' -ForEach @(
            @{ Case = 'the module file is missing'; Module = 'missing.json'; WebApp = 'parity-webapp-core-create.json'; Reason = '*module results file is missing*' }
            @{ Case = 'the web app run aborted'; Module = 'parity-module-core-create.json'; WebApp = 'webapp-core-create-aborted.json'; Reason = '*webapp run aborted*tenant guard failed*' }
        ) {
            $parity = Invoke-Compare -Module $Module -WebApp $WebApp

            $parity.evaluated | Should -BeFalse
            $parity.reason | Should -BeLike $Reason
            $parity.findings | Should -Be 0
            @($parity.items) | Should -HaveCount 0
            @($parity.notComparable) | Should -HaveCount 0
        }

        It 'Should leave pinDrift unknown when one catalog SHA is unknown' {
            $parity = Invoke-Compare -Module 'missing.json' -WebApp 'parity-webapp-core-create.json'

            $parity.pinDrift | Should -BeNullOrEmpty
            $parity.webappCatalogSha | Should -Be '3333333333333333333333333333333333333333'
        }
    }

    Context 'The inputs do not belong together' {
        It 'Should throw when <Case>' -ForEach @(
            @{ Case = 'the phases differ'; Module = 'parity-module-core-create.json'; WebApp = 'webapp-core-delete.json'; Message = '*not the same slice, phase and mode*' }
            @{ Case = 'a file holds the other tool'; Module = 'parity-webapp-core-create.json'; WebApp = 'parity-webapp-core-create.json'; Message = '*holds webapp results*' }
        ) {
            { Invoke-Compare -Module $Module -WebApp $WebApp } | Should -Throw $Message
        }

        It 'Should throw when the modes differ' {
            $results = Read-SmokeJson -Path (Join-Path $script:Fixtures 'parity-webapp-core-create.json')
            $results.mode = 'dry-run'
            $webAppPath = Join-Path $TestDrive 'webapp-dry-run.json'
            Write-SmokeJson -InputObject $results -Path $webAppPath
            $arguments = @{
                ModuleResultsPath    = Join-Path $script:Fixtures 'parity-module-core-create.json'
                WebAppResultsPath    = $webAppPath
                ExpectedOutcomesPath = Join-Path $script:Fixtures 'expected-outcomes.json'
                OutFile              = Join-Path $TestDrive 'mode-parity.json'
            }

            { & $script:ScriptPath @arguments } | Should -Throw '*same slice, phase and mode*'
        }
    }

    Context 'An entry is scoped to one template path' {
        It 'Should not let it cover the same name from another template file when one side has no path' {
            $item = [ordered]@{ category = 'cisBaselines'; templatePath = $null; name = 'Scoped policy'; rawName = 'Scoped policy'; objectType = 'x'; outcome = 'failed'; graphStatus = 400; graphCode = 'BadRequest'; subCode = $null; message = 'Bad'; id = $null }
            $paths = @{}
            foreach ($tool in 'module', 'webapp') {
                $results = Read-SmokeJson -Path (Join-Path $script:Fixtures "parity-$tool-core-create.json")
                $own = [ordered]@{} + $item
                if ($tool -eq 'webapp') {
                    $own.templatePath = 'CISBaselines/B/Scoped policy.json'
                    $own.outcome = 'skipped-gated'
                }
                $results.items = @($own)
                $paths[$tool] = Join-Path $TestDrive "$tool-scoped.json"
                Write-SmokeJson -InputObject $results -Path $paths[$tool]
            }
            $expected = Read-SmokeJson -Path (Join-Path $script:Fixtures 'expected-outcomes.json')
            $expected.entries = @([ordered]@{
                    category = 'cisBaselines'; name = 'Scoped policy'; templatePath = 'CISBaselines/A/Scoped policy.json'; phase = 'create'
                    expect = [ordered]@{ module = [ordered]@{ outcome = 'failed' }; webapp = [ordered]@{ outcome = 'skipped-gated' } }
                    reason = 'Only file A'; issue = 'x#1'; added = '2026-12-07'
                })
            $expectedPath = Join-Path $TestDrive 'scoped-expected.json'
            Write-SmokeJson -InputObject $expected -Path $expectedPath
            $outFile = Join-Path $TestDrive 'scoped-parity.json'

            & $script:ScriptPath -ModuleResultsPath $paths.module -WebAppResultsPath $paths.webapp -ExpectedOutcomesPath $expectedPath -OutFile $outFile
            $record = @((Read-SmokeJson -Path $outFile).items)[0]

            $record.case | Should -Not -Be 'known-difference'
            $record.entryIssue | Should -BeNullOrEmpty
        }
    }

    Context 'Both tools skip a Conditional Access policy for the retired agent users condition' {
        It 'Should give the module and web app skipped-gated 1342 items the same failure and no finding' {
            $report = Join-Path $TestDrive 'retired-report.json'
            Set-Content -LiteralPath $report -Value (@{
                    Results = @(@{
                            Name = '[smokeps] Retired condition policy'; Type = 'ConditionalAccessPolicy'; Action = 'Skipped'; HttpStatus = 400; ErrorCode = 'BadRequest'
                            Status = "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"
                            ImportKey = 'conditionalAccess'; TemplatePath = 'ConditionalAccess/Retired condition policy.json'
                        })
                } | ConvertTo-Json -Depth 5)
            $paths = @{ module = Join-Path $TestDrive 'retired-module.json'; webapp = Join-Path $TestDrive 'retired-webapp.json' }
            & (Join-Path $PSScriptRoot '../../scripts/smoke/ConvertTo-SmokeResult.ps1') -ReportPath $report -OutFile $paths.module -Prefix '[smokeps] ' -Slice 'core' -Phase 'create' -Mode 'live' -ToolSha ('2' * 40)
            $moduleItem = @((Read-SmokeJson -Path $paths.module).items)[0]
            $webApp = Read-SmokeJson -Path (Join-Path $script:Fixtures 'parity-webapp-core-create.json')
            $webApp.items = @([ordered]@{
                    category = 'conditionalAccess'; templatePath = 'ConditionalAccess/Retired condition policy.json'; name = 'Retired condition policy'
                    rawName = '[smokeweb] Retired condition policy'; objectType = 'conditionalAccess'; outcome = 'skipped-gated'
                    graphStatus = 400; graphCode = 'BadRequest'; subCode = '1342'; message = $moduleItem.message; id = $null
                })
            Write-SmokeJson -InputObject $webApp -Path $paths.webapp
            $outFile = Join-Path $TestDrive 'retired-parity.json'

            & $script:ScriptPath -ModuleResultsPath $paths.module -WebAppResultsPath $paths.webapp -ExpectedOutcomesPath (Join-Path $script:Fixtures 'expected-outcomes.json') -OutFile $outFile
            $record = (Get-Record -Parity (Read-SmokeJson -Path $outFile) -Name 'Retired condition policy')[0]

            $moduleItem.outcome | Should -BeExactly 'skipped-gated'
            $moduleItem.subCode | Should -BeExactly '1342'
            $record.case | Should -BeExactly 'same-failure'
            $record.finding | Should -BeFalse
        }
    }

    Context 'Items with different app attempts' {
        It 'Should give the same cases and findings as the same items without attempts' {
            $attempts = @{
                module = @{ 'Block legacy authentication' = 1; 'Linux compliance' = 2 }
                webapp = @{ 'Block legacy authentication' = 3 }
            }
            $paths = @{}
            foreach ($tool in 'module', 'webapp') {
                $results = Read-SmokeJson -Path (Join-Path $script:Fixtures "parity-$tool-core-create.json")
                foreach ($item in $results.items) {
                    if ($attempts[$tool].ContainsKey($item.name)) {
                        $item.attempts = $attempts[$tool][$item.name]
                    }
                }
                $paths[$tool] = Join-Path $TestDrive "$tool-attempts.json"
                Write-SmokeJson -InputObject $results -Path $paths[$tool]
            }
            $outFile = Join-Path $TestDrive 'attempts-parity.json'
            $plain = Invoke-Compare -Module 'parity-module-core-create.json' -WebApp 'parity-webapp-core-create.json'

            & $script:ScriptPath -ModuleResultsPath $paths.module -WebAppResultsPath $paths.webapp -ExpectedOutcomesPath (Join-Path $script:Fixtures 'expected-outcomes.json') -OutFile $outFile
            $withAttempts = Read-SmokeJson -Path $outFile

            $cases = { param($Parity) @($Parity.items | ForEach-Object { "$($_.category)|$($_.templatePath)|$($_.name)|$($_.case)|$($_.finding)" }) }
            & $cases $withAttempts | Should -Be (& $cases $plain)
            $withAttempts.findings | Should -Be $plain.findings
            $record = (Get-Record -Parity $withAttempts -Name 'Block legacy authentication')[0]
            $record.case | Should -BeExactly 'match'
            $record.finding | Should -BeFalse
            $record.module[0].attempts | Should -Be 1
            $record.webapp[0].attempts | Should -Be 3
        }
    }

    Context 'An item one tool reports in a delete phase' {
        It 'Is a finding only when that tool <Case>' -ForEach @(
            @{ Case = 'skipped it (not found)'; Outcome = 'skipped-other'; Message = 'Not found in tenant'; Finding = $false }
            @{ Case = 'deleted it'; Outcome = 'deleted'; Message = $null; Finding = $true }
            @{ Case = 'failed on it'; Outcome = 'failed'; Message = 'Delete failed'; Finding = $true }
            @{ Case = 'was refused because the object is in use'; Outcome = 'skipped-inuse'; Message = 'Not deleted: in use'; Finding = $true }
            @{ Case = 'skipped it for another reason'; Outcome = 'skipped-other'; Message = 'Not found in tenant: lookup failed'; Finding = $true }
        ) {
            $paths = @{}
            foreach ($tool in 'module', 'webapp') {
                $results = Read-SmokeJson -Path (Join-Path $script:Fixtures "parity-$tool-core-create.json")
                $results.phase = 'delete'
                $results.items = @(if ($tool -eq 'webapp') {
                        [ordered]@{ category = 'conditionalAccess'; templatePath = 'ConditionalAccess/Lone policy.json'; name = 'Lone policy'; rawName = '[smokeweb] Lone policy'; objectType = $null; outcome = $Outcome; graphStatus = $null; graphCode = $null; subCode = $null; message = $Message; id = $null }
                    })
                $paths[$tool] = Join-Path $TestDrive "$tool-lone-delete.json"
                Write-SmokeJson -InputObject $results -Path $paths[$tool]
            }
            $outFile = Join-Path $TestDrive 'lone-parity.json'

            & $script:ScriptPath -ModuleResultsPath $paths.module -WebAppResultsPath $paths.webapp -ExpectedOutcomesPath (Join-Path $script:Fixtures 'expected-outcomes.json') -OutFile $outFile
            $record = @((Read-SmokeJson -Path $outFile).items)[0]

            $record.case | Should -Be 'only-in-webapp'
            $record.finding | Should -Be $Finding
        }
    }
}

Describe 'Web app result fixtures' {
    # A blocked web app task reports its skip reason, not the Graph message, and the web app gives the
    # reason its sub code (knownSubCode in scripts/smoke/results.ts). A fixture with the Graph message
    # describes a web app that no longer exists.
    It "Should give '<Name>' in <File> the web app's skip reason for sub code <SubCode>" -ForEach @(
        Get-ChildItem -Path (Join-Path $PSScriptRoot 'Fixtures') -Filter '*webapp*.json' | ForEach-Object {
            $file = $_.Name
            $json = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json -AsHashtable
            @($json['items']) | Where-Object { $_ -and $_['outcome'] -eq 'skipped-gated' -and $_['subCode'] -in '1267', '1342', '1101' } |
                ForEach-Object { @{ File = $file; Name = $_['name']; SubCode = $_['subCode']; Message = $_['message'] } }
        }
    ) {
        $Message | Should -Not -Match '^\s*\d{3,5}\s*:'
        Get-SmokeSubCode -Message $Message | Should -BeExactly $SubCode
    }
}
