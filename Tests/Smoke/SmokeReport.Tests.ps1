#Requires -Modules Pester

# The report side of the smoke run: the tracking issue logic (with a fake gh, -WhatIf and real), the run
# summary and verdict, the artifact secret scan, and the safety rules of .github/workflows/tenant-smoke.yml.

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    $script:ScriptDir = Join-Path $script:RepoRoot 'scripts/smoke'
    Import-Module (Join-Path $script:ScriptDir 'SmokeCommon.psm1') -Force
}

Describe 'Update-SmokeIssue' {
    BeforeAll {
        $script:Title = 'Weekly tenant smoke test failing'
        $script:RunUrl = 'https://github.com/jorgeasaurus/IntuneHydrationKit/actions/runs/42'
        $script:BodyPath = Join-Path $TestDrive 'summary.md'
        Set-Content -LiteralPath $script:BodyPath -Value '# Tenant smoke test: RED'

        # The fake gh runs in a child scope of the script under test, so it reads its state by unqualified names.
        function Invoke-FakeGh {
            $call = @{ Arguments = @($args); Body = $null }
            $fileIndex = [array]::IndexOf($args, '--body-file')
            if ($fileIndex -ge 0) { $call.Body = Get-Content -LiteralPath $args[$fileIndex + 1] -Raw }
            $field = @($args | Where-Object { $_ -like 'body=@*' })
            if ($field) { $call.Body = Get-Content -LiteralPath $field[0].Substring(6) -Raw }
            $IssueTestCalls.Add($call)

            $command = "$($args[0]) $($args[1])"
            switch -Wildcard ($command) {
                'issue list' { return (ConvertTo-Json -InputObject @($IssueTestOpen) -Depth 5) }
                'issue view' { return (@{ body = $IssueTestBody } | ConvertTo-Json) }
                'api repos/*' { return (ConvertTo-Json -InputObject @(, @($IssueTestComments)) -Depth 5) }
                'issue create' { return 'https://github.com/x/y/issues/9' }
                'issue comment' { return '' }
                'issue close' { return '' }
                'issue edit' { return '' }
                'api --method' { return '{}' }
                default { throw "The fake gh does not know '$command'." }
            }
        }

        function Invoke-Issue {
            param([string]$State = 'red', [string]$Fingerprint = 'aaa', [switch]$DryRun)

            $parameters = @{
                Repository = 'jorgeasaurus/IntuneHydrationKit'; Title = $script:Title; State = $State; BodyPath = $script:BodyPath
                Fingerprint = $Fingerprint; RunUrl = $script:RunUrl; GhCommand = 'Invoke-FakeGh'; WhatIf = [bool]$DryRun
            }
            return & (Join-Path $script:ScriptDir 'Update-SmokeIssue.ps1') @parameters
        }

        function Get-WriteCall {
            return @($IssueTestCalls | Where-Object { "$($_.Arguments[0]) $($_.Arguments[1])" -notin 'issue list', 'issue view' -and -not ($_.Arguments[0] -eq 'api' -and $_.Arguments[1] -like 'repos/*') })
        }
    }

    BeforeEach {
        $script:IssueTestCalls = [System.Collections.Generic.List[hashtable]]::new()
        $script:IssueTestOpen = @()
        $script:IssueTestComments = @()
        $script:IssueTestBody = ''
    }

    It 'Creates the issue on a red run when none is open: label, assignee, fingerprint, run link' {
        $script:IssueTestOpen = @(@{ number = 3; title = 'Weekly tenant smoke test failing (old)' }, @{ number = 4; title = 'weekly tenant smoke test failing' })

        Invoke-Issue -State red -Fingerprint 'f1' | Should -Be 'create'

        $writes = @(Get-WriteCall)
        $writes | Should -HaveCount 1
        $arguments = $writes[0].Arguments
        $arguments[0..1] | Should -Be @('issue', 'create')
        $arguments[[array]::IndexOf($arguments, '--title') + 1] | Should -BeExactly $script:Title
        $arguments[[array]::IndexOf($arguments, '--label') + 1] | Should -Be 'smoke-test'
        $arguments[[array]::IndexOf($arguments, '--assignee') + 1] | Should -Be 'jorgeasaurus'
        $writes[0].Body | Should -Match '<!-- smoke-fingerprint: f1 -->'
        $writes[0].Body | Should -Match ([regex]::Escape("Last seen: $script:RunUrl"))
        $IssueTestCalls[0].Arguments | Should -Contain '--label'
    }

    It 'Cuts a body that GitHub would refuse and points to the run' {
        $longBody = Join-Path $TestDrive 'long.md'
        Set-Content -LiteralPath $longBody -Value ('x' * 70000)

        & (Join-Path $script:ScriptDir 'Update-SmokeIssue.ps1') -Repository 'jorgeasaurus/IntuneHydrationKit' -Title $script:Title -State red -BodyPath $longBody -Fingerprint 'f1' -RunUrl $script:RunUrl -GhCommand 'Invoke-FakeGh' | Should -Be 'create'

        $body = @(Get-WriteCall)[0].Body
        $body.Length | Should -BeLessThan 65536
        $body | Should -Match ([regex]::Escape("Truncated. The full summary is on the run: $script:RunUrl"))
        $body | Should -Match 'smoke-fingerprint: f1'
    }

    It 'Comments on the open issue when the failure set changed' {
        $script:IssueTestOpen = @(@{ number = 7; title = $script:Title })
        $script:IssueTestComments = @(@{ id = 70; body = "old`n<!-- smoke-fingerprint: f1 -->`nLast seen: x" })

        Invoke-Issue -State red -Fingerprint 'f2' | Should -Be 'comment'

        $writes = @(Get-WriteCall)
        $writes | Should -HaveCount 1
        $writes[0].Arguments[0..2] | Should -Be @('issue', 'comment', '7')
        $writes[0].Body | Should -Match 'smoke-fingerprint: f2'
    }

    It 'Edits the last seen line of the newest comment when the failure set is the same' {
        $script:IssueTestOpen = @(@{ number = 7; title = $script:Title })
        $script:IssueTestComments = @(
            @{ id = 70; body = "first`n<!-- smoke-fingerprint: f1 -->`nLast seen: one" }
            @{ id = 71; body = 'a human comment' }
            @{ id = 72; body = "second`n<!-- smoke-fingerprint: f2 -->`nLast seen: two" }
        )

        Invoke-Issue -State red -Fingerprint 'f2' | Should -Be 'update-last-seen'

        $writes = @(Get-WriteCall)
        $writes | Should -HaveCount 1
        $writes[0].Arguments | Should -Contain 'repos/jorgeasaurus/IntuneHydrationKit/issues/comments/72'
        $writes[0].Arguments | Should -Contain 'PATCH'
        $writes[0].Body | Should -Match ([regex]::Escape("Last seen: $script:RunUrl"))
        $writes[0].Body | Should -Not -Match 'Last seen: two'
    }

    It 'Edits the issue body when it holds the same fingerprint and no comment does' {
        $script:IssueTestOpen = @(@{ number = 7; title = $script:Title })
        $script:IssueTestBody = "body`n<!-- smoke-fingerprint: f2 -->`nLast seen: first run"

        Invoke-Issue -State red -Fingerprint 'f2' | Should -Be 'update-last-seen'

        @(Get-WriteCall)[0].Arguments[0..2] | Should -Be @('issue', 'edit', '7')
    }

    It 'Comments green again and closes the issue on a green run' {
        $script:IssueTestOpen = @(@{ number = 7; title = $script:Title })

        Invoke-Issue -State green | Should -Be 'close'

        $writes = @(Get-WriteCall)
        $writes | Should -HaveCount 1
        $writes[0].Arguments[0..2] | Should -Be @('issue', 'close', '7')
        $writes[0].Arguments[[array]::IndexOf($writes[0].Arguments, '--comment') + 1] | Should -Be "Green again: $script:RunUrl"
    }

    It 'Does nothing on a green run without an open issue' {
        Invoke-Issue -State green | Should -Be 'none'

        Get-WriteCall | Should -HaveCount 0
    }

    It 'Decides <Expected> with -WhatIf and writes nothing' -ForEach @(
        @{ Expected = 'create'; State = 'red'; Open = @(); Comments = @() }
        @{ Expected = 'comment'; State = 'red'; Open = @(@{ number = 7; title = 'Weekly tenant smoke test failing' }); Comments = @() }
        @{ Expected = 'update-last-seen'; State = 'red'; Open = @(@{ number = 7; title = 'Weekly tenant smoke test failing' }); Comments = @(@{ id = 1; body = "<!-- smoke-fingerprint: aaa -->`nLast seen: x" }) }
        @{ Expected = 'close'; State = 'green'; Open = @(@{ number = 7; title = 'Weekly tenant smoke test failing' }); Comments = @() }
        @{ Expected = 'none'; State = 'green'; Open = @(); Comments = @() }
    ) {
        $script:IssueTestOpen = $Open
        $script:IssueTestComments = $Comments

        Invoke-Issue -State $State -DryRun 6>$null | Should -Be $Expected

        Get-WriteCall | Should -HaveCount 0
    }
}

Describe 'Write-SmokeSummary' {
    BeforeAll {
        function New-InputDir {
            $path = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $path -ItemType Directory
            return $path
        }

        function Invoke-Summary {
            param([string]$InputDir, [string]$Jobs = '{}', [switch]$KeepObjects, $LastCommitDate)

            $outDir = Join-Path $InputDir 'report'
            $parameters = @{ InputDir = $InputDir; OutDir = $outDir; Mode = 'live'; JobResultsJson = $Jobs; KeepObjects = [bool]$KeepObjects; RunUrl = 'https://example.invalid/run/1' }
            if ($LastCommitDate) { $parameters.LastCommitDate = $LastCommitDate }
            & (Join-Path $script:ScriptDir 'Write-SmokeSummary.ps1') @parameters 6>$null
            return @{
                Summary   = Get-Content -LiteralPath (Join-Path $outDir 'summary.md') -Raw
                Leftovers = Get-Content -LiteralPath (Join-Path $outDir 'leftovers.md') -Raw
                Verdict   = Read-SmokeJson -Path (Join-Path $outDir 'verdict.json')
            }
        }

        function Write-Diff {
            param([string]$Dir, [string]$Job, [string]$At = '2026-12-07T10:00:00Z', [string[]]$Left = @(), [object[]]$Unreadable = @(), [switch]$AllowLeftover)

            Write-SmokeJson -Path (Join-Path $Dir "inventory-diff.$Job.json") -InputObject ([ordered]@{
                    schema = 'smoke-inventory-diff.v1'; tags = @('[smokeps]', '[smokeweb]'); beforeTakenAt = $At; afterTakenAt = $At; allowLeftover = [bool]$AllowLeftover
                    leftovers = @($Left | ForEach-Object { [ordered]@{ collection = 'groups'; id = "id-$_"; name = $_ } })
                    added = @(); missing = @(); changed = @(); unreadable = @($Unreadable); collections = @(); skus = @('SPE_E3'); kitObjects = @(); unchanged = $true
                    findings = if ($AllowLeftover) { 0 } else { $Left.Count }
                })
        }

        function New-Sweep {
            param([string]$Id, [string]$Name)
            return [ordered]@{
                schema = 'smoke-sweep.v1'; tags = @('[smokeps]'); whatIf = $false; expectEmpty = $true
                deleted = @([ordered]@{ collection = 'groups'; id = $Id; name = $Name }); wouldDelete = @(); refused = @(); failed = @(); notSmokeNamed = @(); unreadable = @(); findings = 1
            }
        }
    }

    It 'Is green with no findings' {
        $result = Invoke-Summary -InputDir (New-InputDir) -Jobs '{"config":{"result":"success"},"preflight":{"result":"skipped"}}'

        $result.Verdict.red | Should -BeFalse
        $result.Verdict.fingerprint | Should -BeNullOrEmpty
        $result.Verdict.inventoryTaken | Should -BeFalse -Because 'without an inventory the leftover issue must not be closed'
        $result.Summary | Should -Match '# Tenant smoke test: GREEN'
    }

    It 'Is red when a job failed or was cancelled' {
        $result = Invoke-Summary -InputDir (New-InputDir) -Jobs '{"module-core":{"result":"failure"},"webapp-core":{"result":"cancelled"},"module-apps":{"result":"skipped"}}'

        $result.Verdict.red | Should -BeTrue
        $result.Verdict.reasons | Should -Contain 'job module-core failure'
        $result.Verdict.reasons | Should -Contain 'job webapp-core cancelled'
        $result.Summary | Should -Match '- module-core: failure'
        $result.Summary | Should -Not -Match 'module-apps'
    }

    It 'Gives the same fingerprint for the same findings with other object ids' {
        $first = New-InputDir
        $second = New-InputDir
        Write-SmokeJson -InputObject (New-Sweep -Id 'id-1' -Name '[smokeps] Missed') -Path (Join-Path $first 'sweep.module-core.json')
        Write-SmokeJson -InputObject (New-Sweep -Id 'id-2' -Name '[smokeps] Missed') -Path (Join-Path $second 'sweep.module-core.json')

        $a = Invoke-Summary -InputDir $first
        $b = Invoke-Summary -InputDir $second

        $a.Verdict.red | Should -BeTrue
        $a.Verdict.fingerprint | Should -Be $b.Verdict.fingerprint
        $a.Summary | Should -Match 'the tool delete left groups'
    }

    It 'Prints mobile apps as not comparable item-for-item, with counts per tool' {
        $dir = New-InputDir
        Write-SmokeJson -Path (Join-Path $dir 'parity.apps.create.json') -InputObject ([ordered]@{
                schema = 'smoke-parity.v1'; evaluated = $true; reason = $null; slice = 'apps'; phase = 'create'
                moduleCatalogSha = 'a'; webappCatalogSha = 'a'; pinDrift = $false; findings = 0
                summary = [ordered]@{ match = 0 }
                notComparable = @([ordered]@{
                        category = 'mobileApps'; reason = 'The web app has its own Win32 app list.'
                        module = [ordered]@{ total = 39; outcomes = [ordered]@{ created = 39 } }
                        webapp = [ordered]@{ total = 20; outcomes = [ordered]@{ created = 19; failed = 1 } }
                    })
                items = @()
            })

        $result = Invoke-Summary -InputDir $dir

        $result.Summary | Should -Match 'mobile apps: not comparable item-for-item'
        $result.Summary | Should -Match '- module: 39 items \(created 39\)'
        $result.Summary | Should -Match '- webapp: 20 items \(created 19, failed 1\)'
        $result.Verdict.red | Should -BeFalse
    }

    It 'Lists the smoke objects of the last inventory for the leftover issue' {
        $dir = New-InputDir
        Write-Diff -Dir $dir -Job 'module-core' -At '2026-12-07T10:00:00Z' -Left '[smokeps] Early' -AllowLeftover
        Write-Diff -Dir $dir -Job 'webapp-core' -At '2026-12-07T11:00:00Z' -Left '[smokeps] Early', 'App - [smokeweb]' -AllowLeftover

        $result = Invoke-Summary -InputDir $dir -KeepObjects -Jobs '{"preflight":{"result":"success"},"module-core":{"result":"success"},"webapp-core":{"result":"success"},"final-sweep":{"result":"skipped"}}'

        $result.Verdict.red | Should -BeFalse
        $result.Verdict.inventoryTaken | Should -BeTrue
        @($result.Verdict.leftovers.name) | Should -Be @('[smokeps] Early', 'App - [smokeweb]')
        $result.Verdict.leftoverFingerprint | Should -Match '^[0-9a-f]{64}$'
        $result.Leftovers | Should -Match '\| groups \| App - \[smokeweb\] \| id-App - \[smokeweb\] \|'
        $result.Leftovers | Should -Match 'keep_objects'
        $result.Summary | Should -Match 'Licence SKUs: SPE_E3'
    }

    It 'Does not take the final state from an earlier inventory when the last tenant job took none' {
        $dir = New-InputDir
        Write-Diff -Dir $dir -Job 'module-core'

        $result = Invoke-Summary -InputDir $dir -Jobs '{"preflight":{"result":"success"},"module-core":{"result":"success"},"final-sweep":{"result":"success"}}'

        $result.Verdict.inventoryTaken | Should -BeFalse -Because 'the final sweep ran after the module-core inventory'
        $result.Verdict.leftovers | Should -BeNullOrEmpty
        $result.Verdict.red | Should -BeTrue
        $result.Verdict.reasons | Should -Contain 'no inventory after final-sweep, the last job that ran against the tenant, so the final state is unknown'
    }

    It 'Takes the final state from the final sweep''s inventory' {
        $dir = New-InputDir
        Write-Diff -Dir $dir -Job 'module-core' -Left '[smokeps] Kept' -AllowLeftover
        Write-Diff -Dir $dir -Job 'final' -At '2026-12-07T12:00:00Z'

        $result = Invoke-Summary -InputDir $dir -Jobs '{"preflight":{"result":"success"},"module-core":{"result":"success"},"final-sweep":{"result":"success"}}'

        $result.Verdict.inventoryTaken | Should -BeTrue
        $result.Verdict.leftovers | Should -BeNullOrEmpty
        $result.Verdict.red | Should -BeFalse
    }

    It 'Names the collections no inventory could read beside the verdict' {
        $dir = New-InputDir
        Write-Diff -Dir $dir -Job 'module-core' -Unreadable ([ordered]@{ collection = 'deviceManagement/deviceHealthScripts'; before = 403; after = 403; finding = $false })

        $result = Invoke-Summary -InputDir $dir -Jobs '{"module-core":{"result":"success"}}'

        $result.Verdict.red | Should -BeFalse
        $result.Verdict.notInventoried | Should -Be @('deviceManagement/deviceHealthScripts')
        ($result.Summary -split "`n")[0..6] -join "`n" | Should -Match 'Not inventoried, so the run proves nothing about them: deviceManagement/deviceHealthScripts \(HTTP 403\)'
    }

    It 'Warns when the last commit is <Days> days old' -ForEach @(@{ Days = 45; Warns = $true }, @{ Days = 10; Warns = $false }) {
        $result = Invoke-Summary -InputDir (New-InputDir) -LastCommitDate (Get-Date).AddDays(-$Days)

        ($result.Summary -match 'turns a scheduled workflow off after 60 days') | Should -Be $Warns
    }
}

Describe 'Test-SmokeArtifactSecret' {
    BeforeAll {
        function Invoke-Scan {
            param([string]$Content)

            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path (Join-Path $dir 'nested') -ItemType Directory -Force
            Set-Content -LiteralPath (Join-Path $dir 'nested/file.json') -Value $Content
            $global:LASTEXITCODE = 0
            $output = & (Join-Path $script:ScriptDir 'Test-SmokeArtifactSecret.ps1') -Path $dir 6>&1 | Out-String
            return @{ ExitCode = $LASTEXITCODE; Output = $output }
        }

        function ConvertTo-TestBase64Url {
            param([string]$Text)
            return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        }

        # Built at run time, so the repository holds nothing shaped like a token.
        $script:Jwt = @('{"typ":"JWT","alg":"RS256"}', '{"tid":"0e3028c5","roles":[]}', 'signature-signature' | ForEach-Object { ConvertTo-TestBase64Url -Text $_ }) -join '.'
        $script:BearerHeader = 'Authorization: Bearer ' + ('abcdefghijklm' * 3)
    }

    It 'Fails on a JWT and names the file and rule but not the token' {
        $result = Invoke-Scan -Content "{ `"token`": `"$script:Jwt`" }"

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match "file\.json,line=1,title=Possible secret::The line matches the 'jwt' rule"
        $result.Output | Should -Not -Match ([regex]::Escape($script:Jwt.Substring(0, 30)))
    }

    It 'Fails on a Bearer header' {
        (Invoke-Scan -Content $script:BearerHeader).ExitCode | Should -Be 1
    }

    It 'Passes base64 JSON template content, which has no dot after its first run' {
        $base64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"settings":[{"id":"a","value":"b"}],"more":"padding padding padding"}'))

        $base64 | Should -BeLike 'eyJ*'
        (Invoke-Scan -Content "{ `"payload`": `"$base64`" }").ExitCode | Should -Be 0
    }

    It 'Finds nothing shaped like a token in any file of the repository' {
        $files = @(git -C $script:RepoRoot ls-files | ForEach-Object { Join-Path $script:RepoRoot $_ })
        $files.Count | Should -BeGreaterThan 100

        $global:LASTEXITCODE = 0
        $output = & (Join-Path $script:ScriptDir 'Test-SmokeArtifactSecret.ps1') -Path $files 3>$null 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $output
    }

    It 'Passes clean results and a missing folder' {
        (Invoke-Scan -Content '{ "schema": "smoke-results.v1", "message": "Bearer token missing" }').ExitCode | Should -Be 0
        & (Join-Path $script:ScriptDir 'Test-SmokeArtifactSecret.ps1') -Path (Join-Path $TestDrive 'nothing') 3>$null 6>$null
        $LASTEXITCODE | Should -Be 0
    }
}

Describe 'The tenant-smoke workflow' {
    BeforeAll {
        $script:Workflow = Get-Content -LiteralPath (Join-Path $script:RepoRoot '.github/workflows/tenant-smoke.yml')

        # The top-level block of a key: its lines up to the next line indented at most as far as the key.
        function Get-YamlBlock {
            param([string[]]$Lines, [string]$Key, [int]$Indent)

            $prefix = (' ' * $Indent) + "${Key}:"
            $start = [array]::FindIndex($Lines, [Predicate[string]] { param($line) $line -ceq $prefix -or $line.StartsWith("$prefix ") })
            if ($start -lt 0) { return $null }
            $block = [System.Collections.Generic.List[string]]::new()
            $block.Add($Lines[$start])
            for ($i = $start + 1; $i -lt $Lines.Count; $i++) {
                $line = $Lines[$i]
                if ($line.Trim() -and ($line.Length - $line.TrimStart().Length) -le $Indent -and -not $line.TrimStart().StartsWith('#')) { break }
                $block.Add($line)
            }
            return , $block.ToArray()
        }

        function Get-ChildKey {
            param([string[]]$Block, [int]$Indent)
            return @($Block | Select-Object -Skip 1 | Where-Object { $_ -match "^ {$Indent}([A-Za-z0-9_-]+):" } | ForEach-Object { $Matches[1] })
        }

        $jobsBlock = Get-YamlBlock -Lines $script:Workflow -Key 'jobs' -Indent 0
        $script:Jobs = [ordered]@{}
        foreach ($name in (Get-ChildKey -Block $jobsBlock -Indent 2)) {
            $script:Jobs[$name] = Get-YamlBlock -Lines $jobsBlock -Key $name -Indent 2
        }

        function Get-JobValue {
            param([string]$Job, [string]$Key)
            $line = @($script:Jobs[$Job] | Where-Object { $_ -match "^    ${Key}: (.+)$" }) | Select-Object -First 1
            if ($line -match "^    ${Key}: (.+)$") { return $Matches[1] }
            return $null
        }

        function Get-JobPermission {
            param([string]$Job)
            $block = Get-YamlBlock -Lines $script:Jobs[$Job] -Key 'permissions' -Indent 4
            if (-not $block) { return $null }
            return (@($block | Select-Object -Skip 1 | ForEach-Object { $_.Trim() } | Where-Object { $_ }) | Sort-Object) -join ', '
        }

        $script:ToolJobs = foreach ($tool in 'module', 'webapp') { foreach ($slice in 'core', 'apps', 'cis') { "$tool-$slice" } }
    }

    It 'Runs on the Monday schedule and workflow_dispatch only: no pull request, no push' {
        $on = Get-YamlBlock -Lines $script:Workflow -Key 'on' -Indent 0

        Get-ChildKey -Block $on -Indent 2 | Should -Be @('schedule', 'workflow_dispatch')
        $on | Should -Contain "    - cron: '23 11 * * 1'"
    }

    It 'Offers webapp_ref as a choice of dev or main only' {
        $inputs = Get-YamlBlock -Lines $script:Workflow -Key 'inputs' -Indent 4
        $webAppRef = Get-YamlBlock -Lines $inputs -Key 'webapp_ref' -Indent 6

        $webAppRef | Should -Contain '        type: choice'
        $webAppRef | Should -Contain '        options: [dev, main]'
        Get-ChildKey -Block $inputs -Indent 6 | Should -Be @('mode', 'tools', 'slices', 'categories', 'webapp_ref', 'keep_objects')
    }

    It 'Ends every step that runs under the -NonInteractive shell with an exit code check' {
        # That shell, unlike the built-in pwsh shell, does not fail a step whose last script ran 'exit 1'.
        $text = $script:Workflow -join "`n"
        $steps = @([regex]::Matches($text, '(?s)shell: pwsh -NonInteractive[^\n]*\n\s+run: \|\n(.*?)(?=\n\s+- (name|uses):|\n  [a-z-]+:\n|\z)') | ForEach-Object { $_.Groups[1].Value.TrimEnd() })

        $steps | Should -HaveCount 10
        foreach ($step in $steps) {
            ($step -split "`n")[-1].Trim() | Should -BeExactly 'if ($LASTEXITCODE) { exit $LASTEXITCODE }'
        }
    }

    It 'Checks every delete plan, module and web app, against the inventory before any tool delete' {
        $text = $script:Workflow -join "`n"
        $planSteps = @([regex]::Matches($text, '(?s)- name: Delete plan check\n.*?(?=\n      - name: )') | ForEach-Object Value)

        $planSteps | Should -HaveCount 6
        foreach ($step in $planSteps) {
            $tag = if ($step -match 'Invoke-SmokeWebAppPhase') { '[smokeweb]' } else { '[smokeps]' }
            $step | Should -Match ([regex]::Escape("if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }") + '\s+\./scripts/smoke/Assert-SmokeDeletePlan\.ps1')
            $step | Should -Match ([regex]::Escape("-Tag '$tag' -InventoryPath `"`$env:RUNNER_TEMP/inventory-before.json`""))
        }
    }

    It 'Has the top-level permission contents: read only, the static tenant literal and one concurrency group' {
        (Get-YamlBlock -Lines $script:Workflow -Key 'permissions' -Indent 0)[1..10].Where({ $_.Trim() }) | Should -Be @('  contents: read')
        $script:Workflow | Should -Contain '  EXPECTED_TENANT_ID: 0e3028c5-ada7-4d5d-b767-eea5ff7417b5'
        $script:Workflow | Should -Contain '  group: dev-tenant-smoke'
        $script:Workflow | Should -Contain '  cancel-in-progress: false'
    }

    It 'Has the jobs of the plan' {
        @($script:Jobs.Keys) | Should -Be (@('config', 'offline', 'preflight') + $script:ToolJobs[0], $script:ToolJobs[3], $script:ToolJobs[1], $script:ToolJobs[4], $script:ToolJobs[2], $script:ToolJobs[5] + @('final-sweep', 'compare', 'report'))
    }

    It 'Runs the offline job without an environment and without id-token' {
        Get-JobValue -Job 'offline' -Key 'environment' | Should -BeNullOrEmpty
        Get-JobPermission -Job 'offline' | Should -BeNullOrEmpty
        ($script:Jobs['offline'] -join "`n") | Should -Not -Match 'id-token|secrets\.'
        Get-JobValue -Job 'offline' -Key 'if' | Should -Be "needs.config.outputs.mode == 'offline'"
    }

    It 'Gives exactly the tenant jobs the static environment and id-token: write' {
        $tenantJobs = @('preflight') + $script:ToolJobs + 'final-sweep'

        foreach ($job in $script:Jobs.Keys) {
            if ($job -in $tenantJobs) {
                Get-JobValue -Job $job -Key 'environment' | Should -BeExactly 'dev-tenant-smoke' -Because $job
                Get-JobPermission -Job $job | Should -Be 'contents: read, id-token: write' -Because $job
            } else {
                Get-JobValue -Job $job -Key 'environment' | Should -BeNullOrEmpty -Because $job
                ($script:Jobs[$job] -join "`n") | Should -Not -Match 'id-token' -Because $job
            }
        }
    }

    It 'Runs a tool job only when preflight succeeded and the run was not cancelled' {
        foreach ($job in $script:ToolJobs) {
            $condition = Get-JobValue -Job $job -Key 'if'
            $condition | Should -BeLike "*!cancelled() && needs.preflight.result == 'success'*" -Because $job
            $condition | Should -Not -Match 'always\(\)' -Because $job
            Get-JobValue -Job $job -Key 'needs' | Should -BeLike '`[config, preflight*' -Because $job
        }
    }

    It 'Gates preflight on a tenant mode and runs the final sweep always in live mode only' {
        Get-JobValue -Job 'preflight' -Key 'if' | Should -Be "needs.config.outputs.tenant == 'true'"
        Get-JobValue -Job 'final-sweep' -Key 'if' | Should -BeLike "*always() && needs.config.outputs.mode == 'live'*"
    }

    It 'Gives issues: write to the report job only, which has no environment' {
        Get-JobPermission -Job 'report' | Should -Be 'contents: read, issues: write'
        foreach ($job in $script:Jobs.Keys | Where-Object { $_ -ne 'report' }) {
            ($script:Jobs[$job] -join "`n") | Should -Not -Match 'issues:' -Because $job
        }
    }

    It 'Reads inputs only in the config job, through environment variables' {
        foreach ($job in $script:Jobs.Keys | Where-Object { $_ -ne 'config' }) {
            ($script:Jobs[$job] -join "`n") | Should -Not -Match '\binputs\.' -Because $job
        }
        @($script:Jobs['config'] | Where-Object { $_ -match 'inputs\.' }) | ForEach-Object { $_ | Should -Match '^          INPUT_[A-Z_]+: \$\{\{ inputs\.[a-z_]+ \}\}$' }
    }

    It 'Pins every action to a commit SHA and never persists checkout credentials' {
        $uses = @($script:Workflow | Where-Object { $_ -match '^\s+(- )?uses: ' })

        $uses.Count | Should -BeGreaterThan 10
        foreach ($line in $uses) {
            $line | Should -Match 'uses: [a-z-]+/[a-z-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$'
        }
        $checkouts = @($uses | Where-Object { $_ -match 'actions/checkout@' }).Count
        @($script:Workflow | Where-Object { $_ -match '^\s+persist-credentials: false$' }).Count | Should -Be $checkouts
    }

    It 'Sweeps and compares only the [smokeps] and [smokeweb] tags' {
        $bothTags = "-Tag '[smokeps]', '[smokeweb]' "
        foreach ($job in $script:Jobs.Keys) {
            foreach ($line in @($script:Jobs[$job] | Where-Object { $_ -match 'Remove-SmokeObject\.ps1|Compare-SmokeInventory\.ps1' })) {
                $expected = if ($line -match 'Remove-SmokeObject\.ps1' -and $job -in $script:ToolJobs) {
                    if ($job -like 'module-*') { "-Tag '[smokeps]' " } else { "-Tag '[smokeweb]' " }
                } else { $bothTags }
                ([regex]::Match($line, "-Tag ('[^']*'(, )?)+ ").Value) | Should -Be $expected -Because "${job}: $line"
            }
        }
        foreach ($job in 'preflight', 'final-sweep') {
            @($script:Jobs[$job] | Where-Object { $_.Contains($bothTags) }) | Should -HaveCount 2 -Because $job
        }
        $script:Workflow | Should -Not -Match '\[smoke-(ps|web)\]'
    }

    It 'Uses no secret and installs the web app without its scripts' {
        $script:Workflow | Should -Not -Match 'secrets\.'
        @($script:Workflow | Where-Object { $_ -match '\bnpm (ci|install)\b' }) | ForEach-Object { $_ | Should -Match 'npm ci --ignore-scripts$' }
    }

    It 'Gets every tenant token through the guarded token script' {
        $tokenLines = @($script:Workflow | Where-Object { $_ -match '\$token = ' })

        $tokenLines.Count | Should -BeGreaterThan 20
        $tokenLines | ForEach-Object { $_.Trim() | Should -Be '$token = ./scripts/smoke/Get-SmokeGuardedToken.ps1' }
        $script:Workflow | Should -Not -Match 'GITHUB_ENV|SMOKE_GRAPH_TOKEN'
    }

    It 'Prints a single failure reason whole in the verdict step, written as <Form>' -ForEach @(
        @{ Form = 'an array'; Reasons = @('job module-core failure') }
        @{ Form = 'a string'; Reasons = 'job module-core failure' }
    ) {
        $report = $script:Jobs['report']
        $start = [array]::IndexOf($report, '      - name: Verdict')
        $run = [array]::IndexOf($report, '        run: |', $start)
        $step = [System.Collections.Generic.List[string]]::new()
        foreach ($line in $report[($run + 1)..($report.Count - 1)]) {
            if ($line.Trim() -and $line -notmatch '^ {10}') { break }
            $step.Add(($line -replace '^ {10}', ''))
        }
        $runnerTemp = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Write-SmokeJson -Path (Join-Path $runnerTemp 'report/verdict.json') -InputObject ([ordered]@{ red = $true; reasons = $Reasons })
        $scriptPath = Join-Path $runnerTemp 'verdict.ps1'
        Set-Content -LiteralPath $scriptPath -Value ($step -join "`n")

        $savedRunnerTemp = $env:RUNNER_TEMP
        $env:RUNNER_TEMP = $runnerTemp
        try {
            $global:LASTEXITCODE = 0
            $output = & $scriptPath 6>&1 | Out-String
        } finally {
            $env:RUNNER_TEMP = $savedRunnerTemp
        }

        $LASTEXITCODE | Should -Be 1
        $output.Trim() | Should -BeExactly '::error title=Tenant smoke test::job module-core failure'
    }
}
