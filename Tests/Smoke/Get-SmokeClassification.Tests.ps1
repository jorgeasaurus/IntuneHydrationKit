#Requires -Modules Pester

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot '../../scripts/smoke/Get-SmokeClassification.ps1'
    $script:Fixtures = Join-Path $PSScriptRoot 'Fixtures'
    $script:ExpectedPath = Join-Path $script:Fixtures 'expected-outcomes.json'
    Import-Module (Join-Path $PSScriptRoot '../../scripts/smoke/SmokeCommon.psm1') -Force

    function Invoke-Classification {
        param([string[]]$Fixture)

        $outFile = Join-Path $TestDrive 'classification.json'
        $paths = foreach ($name in $Fixture) { Join-Path $script:Fixtures $name }
        & $script:ScriptPath -ResultsPath $paths -ExpectedOutcomesPath $script:ExpectedPath -OutFile $outFile
        return Read-SmokeJson -Path $outFile
    }

    function Get-Record {
        param($Classification, [string]$Name)

        $records = @($Classification.items | Where-Object { $_.name -eq $Name })
        $records | Should -HaveCount 1
        return $records[0]
    }
}

Describe 'Get-SmokeClassification' {
    Context 'A live create run of the module' {
        BeforeAll {
            $script:Result = Invoke-Classification -Fixture 'module-core-create.json'
        }

        It "Should give '<Name>' the verdict <Verdict>" -ForEach @(
            @{ Name = 'Block legacy authentication'; Verdict = 'ok'; Finding = $false }
            @{ Name = 'Block all agent users from accessing resources'; Verdict = 'expected'; Finding = $false }
            @{ Name = 'Require multifactor authentication for risky sign-ins'; Verdict = 'expected'; Finding = $false }
            @{ Name = 'Block all agent identities from accessing resources'; Verdict = 'regression-changed'; Finding = $true }
            @{ Name = 'Driver updates'; Verdict = 'regression-changed'; Finding = $true }
            @{ Name = 'Require multifactor authentication for all users'; Verdict = 'regression'; Finding = $true }
            @{ Name = 'Web app only gate'; Verdict = 'regression'; Finding = $true }
            @{ Name = 'Fixed filter'; Verdict = 'fixed'; Finding = $false }
            @{ Name = 'Block access for unknown or unsupported device platform'; Verdict = 'collision'; Finding = $true }
            @{ Name = 'Throttled policy'; Verdict = 'throttled'; Finding = $true }
            @{ Name = 'Throttled by message'; Verdict = 'throttled'; Finding = $true }
        ) {
            $record = Get-Record -Classification $script:Result -Name $Name

            $record.verdict | Should -BeExactly $Verdict
            $record.finding | Should -Be $Finding
            $record.tool | Should -Be 'module'
            $record.slice | Should -Be 'core'
            $record.phase | Should -Be 'create'
        }

        It 'Should give an expected item the reason and issue of its entry' {
            $record = Get-Record -Classification $script:Result -Name 'Block all agent users from accessing resources'

            $record.reason | Should -Be 'Needs an agent licence.'
            $record.entryIssue | Should -Be 'jorgeasaurus/IntuneHydrationKit#48'
            $record.message | Should -BeExactly 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        }

        It 'Should keep the Graph details of a regression' {
            $record = Get-Record -Classification $script:Result -Name 'Require multifactor authentication for all users'

            $record.graphStatus | Should -Be 400
            $record.graphCode | Should -Be 'BadRequest'
            $record.message | Should -Be 'Invalid request - check template format'
        }

        It 'Should count findings and verdicts' {
            $summary = @($script:Result.summary)

            $script:Result.findings | Should -Be 7
            $summary | Should -HaveCount 1
            $summary[0].mode | Should -Be 'live'
            $summary[0].total | Should -Be 11
            $summary[0].findings | Should -Be 7
            $summary[0].counts.ok | Should -Be 1
            $summary[0].counts.expected | Should -Be 2
            $summary[0].counts.fixed | Should -Be 1
            $summary[0].counts.regression | Should -Be 2
            $summary[0].counts.'regression-changed' | Should -Be 2
            $summary[0].counts.collision | Should -Be 1
            $summary[0].counts.throttled | Should -Be 2
            $summary[0].counts.aborted | Should -Be 0
        }

        It 'Should list only the entry that no item matched although its category ran' {
            $missing = @($script:Result.missingExpected)

            $missing | Should -HaveCount 1
            $missing[0].name | Should -Be 'Renamed template'
            $missing[0].tool | Should -Be 'module'
            $missing[0].expectedOutcome | Should -Be 'failed'
        }
    }

    Context 'A dry run' {
        It 'Should give would-create the verdict ok even where the entry expects a failure' {
            $result = Invoke-Classification -Fixture 'module-core-dry-run.json'

            (Get-Record -Classification $result -Name 'Fixed filter').verdict | Should -Be 'ok'
            (Get-Record -Classification $result -Name 'Block all agent users from accessing resources').verdict | Should -Be 'ok'
            $result.findings | Should -Be 0
        }
    }

    Context 'A delete run' {
        It 'Should give skipped-inuse the verdict regression even where an entry expects it' {
            $result = Invoke-Classification -Fixture 'webapp-core-delete.json'

            (Get-Record -Classification $result -Name 'Group in use').verdict | Should -Be 'regression'
            (Get-Record -Classification $result -Name 'Block legacy authentication').verdict | Should -Be 'ok'
            $result.findings | Should -Be 1
        }
    }

    Context 'An aborted run' {
        It 'Should add one aborted record with the abort message' {
            $result = Invoke-Classification -Fixture 'webapp-core-create-aborted.json'
            $records = @($result.items)

            $records | Should -HaveCount 1
            $records[0].verdict | Should -Be 'aborted'
            $records[0].finding | Should -BeTrue
            $records[0].tool | Should -Be 'webapp'
            $records[0].reason | Should -Match 'The tenant guard failed\.'
            $result.findings | Should -Be 1
            @($result.missingExpected) | Should -HaveCount 0
        }
    }

    Context 'Several results files' {
        It 'Should write one summary row per file and add up the findings' {
            $result = Invoke-Classification -Fixture 'module-core-create.json', 'webapp-core-delete.json', 'webapp-core-create-aborted.json'
            $rows = @($result.summary | ForEach-Object { "$($_.tool)/$($_.phase)/$($_.findings)" })

            $rows | Should -Be @('module/create/7', 'webapp/delete/1', 'webapp/create/1')
            $result.findings | Should -Be 9
        }
    }

    Context 'Unreadable input' {
        It 'Should throw for <Case>' -ForEach @(
            @{ Case = 'a missing results file'; Fixture = 'missing.json' }
            @{ Case = 'a file that is not smoke-results.v1'; Fixture = 'expected-outcomes.json' }
        ) {
            { Invoke-Classification -Fixture $Fixture } | Should -Throw
        }
    }
}
