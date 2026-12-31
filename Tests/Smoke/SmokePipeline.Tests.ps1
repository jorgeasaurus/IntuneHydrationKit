#Requires -Modules Pester

# The run configuration, the settings files, the two phase runners, and the module's offline mode end to end:
# Invoke-SmokeOffline.ps1 in its own process, then classification, the parity compare against a web app
# results fixture, the summary and the secret scan, as the compare and report jobs run them.

BeforeAll {
    $script:RepoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $script:ScriptDir = Join-Path $script:RepoRoot 'scripts/smoke'
    $script:Fixtures = Join-Path $PSScriptRoot 'Fixtures'
    $script:TenantId = '0e3028c5-ada7-4d5d-b767-eea5ff7417b5'
    Import-Module (Join-Path $script:ScriptDir 'SmokeCommon.psm1') -Force

    function Invoke-Config {
        param([hashtable]$Change = @{})

        $parameters = @{ EventName = 'workflow_dispatch'; Mode = 'dry-run'; Tools = 'both'; Slices = 'core'; Categories = ''; WebAppRef = 'dev'; KeepObjects = 'false' }
        foreach ($key in $Change.Keys) { $parameters[$key] = $Change[$key] }
        return & (Join-Path $script:ScriptDir 'Resolve-SmokeConfig.ps1') @parameters 6>$null
    }
}

Describe 'Resolve-SmokeConfig' {
    It 'Maps a scheduled run to live, both tools, all slices, webapp_ref dev, whatever the inputs say' {
        $config = Invoke-Config -Change @{ EventName = 'schedule'; Mode = ''; Tools = ''; Slices = ''; WebAppRef = ''; KeepObjects = '' }

        $config.mode | Should -Be 'live'
        $config.tools | Should -Be 'both'
        $config.slices | Should -Be 'core,apps,cis'
        $config.webapp_ref | Should -Be 'dev'
        $config.keep_objects | Should -Be 'false'
        $config.full_run | Should -Be 'true'
        foreach ($job in 'module_core', 'webapp_core', 'module_apps', 'webapp_apps', 'module_cis', 'webapp_cis') {
            $config[$job] | Should -Be 'true'
        }
    }

    It 'Copies checked dispatch inputs and runs only the selected tool jobs' {
        $config = Invoke-Config -Change @{ Mode = 'live'; Tools = 'webapp'; Slices = 'cis, core'; KeepObjects = 'true' }

        $config.slices | Should -Be 'core,cis'
        $config.keep_objects | Should -Be 'true'
        $config.full_run | Should -Be 'false'
        $config.tenant | Should -Be 'true'
        @('module_core', 'module_apps', 'module_cis', 'webapp_apps' | ForEach-Object { $config[$_] }) | Should -Be @('false', 'false', 'false', 'false')
        @('webapp_core', 'webapp_cis' | ForEach-Object { $config[$_] }) | Should -Be @('true', 'true')
    }

    It 'Runs no tenant job in <Mode> mode' -ForEach @(@{ Mode = 'offline'; Tenant = 'false' }, @{ Mode = 'inventory'; Tenant = 'true' }) {
        $config = Invoke-Config -Change @{ Mode = $Mode; KeepObjects = 'true' }

        $config.tenant | Should -Be $Tenant
        $config.keep_objects | Should -Be 'false'
        foreach ($job in 'module_core', 'webapp_core') {
            $config[$job] | Should -Be 'false'
        }
    }

    It 'Writes every value as an output' {
        $outputPath = Join-Path $TestDrive 'github-output.txt'

        $null = Invoke-Config -Change @{ OutputPath = $outputPath }

        Get-Content -LiteralPath $outputPath | Should -Contain 'mode=dry-run'
        Get-Content -LiteralPath $outputPath | Should -Contain 'module_core=true'
    }

    It 'Accepts categories for the module when each slice holds one' {
        $config = Invoke-Config -Change @{ Tools = 'module'; Mode = 'live'; Categories = 'deviceFilters' }

        $config.categories | Should -Be 'deviceFilters'
        $config.full_run | Should -Be 'false'
    }

    It 'Accepts categories that span the selected slices' {
        (Invoke-Config -Change @{ Tools = 'module'; Mode = 'live'; Slices = 'core,apps'; Categories = 'deviceFilters,mobileApps' }).categories | Should -Be 'deviceFilters,mobileApps'
    }

    It 'Throws when <Case>' -ForEach @(
        @{ Case = 'the event is a pull request'; Change = @{ EventName = 'pull_request' }; Message = '*schedule and workflow_dispatch only*' }
        @{ Case = 'the mode is unknown'; Change = @{ Mode = 'yolo' }; Message = '*mode*' }
        @{ Case = 'the web app ref is not dev or main'; Change = @{ WebAppRef = 'refs/pull/1/head' }; Message = '*webapp_ref*' }
        @{ Case = 'a slice is unknown'; Change = @{ Slices = 'core,cor' }; Message = '*slices*' }
        @{ Case = 'no slice is given'; Change = @{ Slices = ' , ' }; Message = '*names no slice*' }
        @{ Case = 'categories come with the web app'; Change = @{ Categories = 'deviceFilters' }; Message = '*needs tools: module*' }
        @{ Case = 'a category is unknown'; Change = @{ Tools = 'module'; Categories = 'deviceFilter' }; Message = '*categories*' }
        @{ Case = 'a selected slice has no category'; Change = @{ Tools = 'module'; Slices = 'core,apps'; Categories = 'deviceFilters' }; Message = '*no import of the apps slice*' }
    ) {
        { Invoke-Config -Change $Change } | Should -Throw $Message
    }
}

Describe 'Get-SmokeClassification in the delete phases' {
    BeforeAll {
        function Get-Verdict {
            param([string]$Phase, [string]$Outcome, [string]$Message)

            $results = [ordered]@{
                schema = 'smoke-results.v1'; tool = 'webapp'; toolVersion = '2.6.106'; toolSha = $null; catalogSha = $null
                slice = 'core'; phase = $Phase; mode = 'live'; prefix = '[smokeweb] '; aborted = $false; abortMessage = $null
                items = @([ordered]@{
                        category = 'conditionalAccess'; templatePath = $null; name = 'Block legacy authentication'; rawName = $null; objectType = $null
                        outcome = $Outcome; graphStatus = $null; graphCode = $null; subCode = $null; message = $Message; id = $null
                    })
            }
            $name = [guid]::NewGuid().ToString('N')
            Write-SmokeJson -InputObject $results -Path (Join-Path $TestDrive "$name.json")
            & (Join-Path $script:ScriptDir 'Get-SmokeClassification.ps1') -ResultsPath (Join-Path $TestDrive "$name.json") -ExpectedOutcomesPath (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json') -OutFile (Join-Path $TestDrive "$name-classification.json")
            return (Read-SmokeJson -Path (Join-Path $TestDrive "$name-classification.json")).items[0].verdict
        }
    }

    It 'Gives <Verdict> to <Outcome> "<Message>" in the <Phase> phase' -ForEach @(
        @{ Phase = 'delete'; Outcome = 'skipped-other'; Message = 'Not found in tenant'; Verdict = 'ok' }
        @{ Phase = 'delete-plan'; Outcome = 'skipped-other'; Message = 'Not found in tenant'; Verdict = 'ok' }
        @{ Phase = 'delete'; Outcome = 'skipped-other'; Message = 'Already deleted'; Verdict = 'ok' }
        @{ Phase = 'create'; Outcome = 'skipped-other'; Message = 'Not found in tenant'; Verdict = 'regression' }
        @{ Phase = 'delete'; Outcome = 'skipped-other'; Message = 'Not found in tenant: lookup failed'; Verdict = 'regression' }
        @{ Phase = 'delete'; Outcome = 'failed'; Message = 'Not found in tenant'; Verdict = 'regression' }
    ) {
        Get-Verdict -Phase $Phase -Outcome $Outcome -Message $Message | Should -Be $Verdict
    }
}

Describe 'New-SmokeSettings' {
    It 'Writes the <Phase> settings of the core slice in <Mode> mode' -ForEach @(
        @{ Phase = 'create'; Mode = 'live'; Create = $true; Delete = $false; DryRun = $false }
        @{ Phase = 'delete-plan'; Mode = 'live'; Create = $false; Delete = $true; DryRun = $true }
        @{ Phase = 'delete'; Mode = 'live'; Create = $false; Delete = $true; DryRun = $false }
        @{ Phase = 'create'; Mode = 'dry-run'; Create = $true; Delete = $false; DryRun = $true }
    ) {
        $path = & (Join-Path $script:ScriptDir 'New-SmokeSettings.ps1') -Slice core -Phase $Phase -Mode $Mode -OutDir $TestDrive -TenantId $script:TenantId
        $settings = Read-SmokeJson -Path $path

        $path | Should -Be (Join-Path $TestDrive "settings/settings.core.$Phase.json")
        $settings.tenant.tenantId | Should -Be $script:TenantId
        $settings.authentication.mode | Should -Be 'accessToken'
        $settings.options.importPrefix | Should -BeExactly '[smokeps] '
        $settings.options.create | Should -Be $Create
        $settings.options.delete | Should -Be $Delete
        $settings.options.dryRun | Should -Be $DryRun
        $settings.options.force | Should -BeTrue
        $settings.reporting.outputPath | Should -Be (Join-Path ([System.IO.Path]::GetFullPath($TestDrive)) "module/core/$Phase")
        $settings.imports.cisBaselines | Should -BeFalse
        $settings.imports.mobileApps | Should -BeFalse
    }

    It 'Turns on only the import of the <Slice> slice' -ForEach @(@{ Slice = 'apps'; Import = 'mobileApps' }, @{ Slice = 'cis'; Import = 'cisBaselines' }) {
        $settings = Read-SmokeJson -Path (& (Join-Path $script:ScriptDir 'New-SmokeSettings.ps1') -Slice $Slice -Phase create -Mode live -OutDir $TestDrive -TenantId $script:TenantId)

        @($settings.imports.Keys | Where-Object { $settings.imports[$_] }) | Should -Be @($Import)
    }

    It 'Keeps only the given categories' {
        $settings = Read-SmokeJson -Path (& (Join-Path $script:ScriptDir 'New-SmokeSettings.ps1') -Slice core -Phase create -Mode live -OutDir $TestDrive -TenantId $script:TenantId -Category deviceFilters)

        @($settings.imports.Keys | Where-Object { $settings.imports[$_] }) | Should -Be @('deviceFilters')
    }

    It 'Keeps only the categories of the <Slice> slice from a list that spans slices' -ForEach @(@{ Slice = 'core'; Import = 'deviceFilters' }, @{ Slice = 'apps'; Import = 'mobileApps' }) {
        $settings = Read-SmokeJson -Path (& (Join-Path $script:ScriptDir 'New-SmokeSettings.ps1') -Slice $Slice -Phase create -Mode live -OutDir $TestDrive -TenantId $script:TenantId -Category deviceFilters, mobileApps)

        @($settings.imports.Keys | Where-Object { $settings.imports[$_] }) | Should -Be @($Import)
    }

    It 'Throws when <Case>' -ForEach @(
        @{ Case = 'no category is an import of the slice'; Slice = 'apps'; Category = @('deviceFilters'); Message = '*None of the categories deviceFilters is an import of the apps slice*' }
        @{ Case = 'a category is an import of no slice'; Slice = 'core'; Category = @('deviceFilters', 'deviceFilter'); Message = '*No slice has the import deviceFilter.*' }
    ) {
        { & (Join-Path $script:ScriptDir 'New-SmokeSettings.ps1') -Slice $Slice -Phase create -Mode live -OutDir $TestDrive -TenantId $script:TenantId -Category $Category } | Should -Throw $Message
    }
}

Describe 'Invoke-SmokeModulePhase when the module aborts' {
    BeforeAll {
        Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
        $script:Token = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
        Mock Start-Sleep {}
        Mock Invoke-IntuneHydration {
            $record = [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('Prerequisite checks failed: No active Intune license found.'), 'PrerequisiteCheckFailed', 'NotEnabled', $null)
            throw $record
        }
    }

    It 'Runs a pre-flight abort once more, then writes aborted results and exits 1' {
        $outDir = Join-Path $TestDrive 'abort'

        $global:LASTEXITCODE = 0
        & (Join-Path $script:ScriptDir 'Invoke-SmokeModulePhase.ps1') -Slice core -Phase create -Mode live -OutDir $outDir -AccessToken $script:Token -TenantId $script:TenantId -RetryDelaySeconds 1 6>$null 3>$null
        $results = Read-SmokeResult -Path (Join-Path $outDir 'results/smoke-results.module.core.create.json')

        $LASTEXITCODE | Should -Be 1
        Should -Invoke Invoke-IntuneHydration -Times 2 -Exactly
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 1 }
        $results.aborted | Should -BeTrue
        $results.abortMessage | Should -Match 'No active Intune license found'
        $results.abortMessage | Should -Match 'Last log lines'
        Read-SmokeJson -Path (Join-Path $outDir 'created-ids.module.core.json') | Should -BeNullOrEmpty
    }

    It 'Does not run a guard failure again' {
        Mock Invoke-IntuneHydration { throw [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('tenant mismatch'), 'AccessTokenTenantMismatch', 'SecurityError', $null) }

        $global:LASTEXITCODE = 0
        & (Join-Path $script:ScriptDir 'Invoke-SmokeModulePhase.ps1') -Slice core -Phase delete -Mode live -OutDir (Join-Path $TestDrive 'guard') -AccessToken $script:Token -TenantId $script:TenantId -RetryDelaySeconds 1 6>$null 3>$null

        $LASTEXITCODE | Should -Be 1
        Should -Invoke Invoke-IntuneHydration -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0
    }
}

Describe 'Invoke-SmokeModulePhase with a module report' {
    BeforeAll {
        Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
        $script:Token = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force

        # The module: writes the report with $ModulePhaseTestResults, then throws $ModulePhaseTestThrow if it is set.
        # The mock runs in a child scope of the script under test, so it reads its state by unqualified names.
        Mock Invoke-IntuneHydration {
            $reportDir = (Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json).reporting.outputPath
            $null = New-Item -Path $reportDir -ItemType Directory -Force
            ConvertTo-Json -InputObject @{ Results = $ModulePhaseTestResults } -Depth 5 | Set-Content -LiteralPath (Join-Path $reportDir 'Hydration-Summary.json')
            if ($ModulePhaseTestThrow) { throw $ModulePhaseTestThrow }
        }
        $script:ModulePhaseTestResults = @(
            @{ Name = '[smokeps] Windows - Physical Devices'; Action = 'Created'; Status = 'Success'; ImportKey = 'deviceFilters'; Type = 'DeviceFilter'; Id = 'filter-1' }
            @{ Name = '[smokeps] Windows - All Devices'; Action = 'Created'; Status = 'New group created'; ImportKey = 'dynamicGroups'; Type = 'DynamicGroup'; Id = 'group-1' }
            @{ Name = '7-Zip - [smokeps]'; Action = 'Created'; Status = '24.09'; ImportKey = 'mobileApps'; Type = 'WinGetWin32App'; Id = 'app-1' }
            @{ Name = '[smokeps] WinGet App Updates (System)'; Action = 'Created'; Status = 'Packages=1'; ImportKey = 'mobileApps'; Type = 'WinGetRemediation'; Id = 'script-1' }
            @{ Name = '[smokeps] Win - OIB - Defender'; Action = 'Created'; Status = 'Success'; ImportKey = 'openIntuneBaseline'; Type = 'WINDOWS/IntuneManagement'; Id = 'policy-1' }
            @{ Name = '[smokeps] Existing filter'; Action = 'Skipped'; Status = 'Already exists'; ImportKey = 'deviceFilters'; Type = 'DeviceFilter'; Id = 'filter-0' }
        )

        function Invoke-Phase {
            param([string]$OutDir)
            $global:LASTEXITCODE = 0
            & (Join-Path $script:ScriptDir 'Invoke-SmokeModulePhase.ps1') -Slice core -Phase create -Mode live -OutDir $OutDir -AccessToken $script:Token -TenantId $script:TenantId -RetryDelaySeconds 0 6>$null 3>$null
            return $LASTEXITCODE
        }
    }

    BeforeEach {
        $script:ModulePhaseTestThrow = $null
    }

    It 'Records the collection of each created object whose type lives in one collection' {
        $outDir = Join-Path $TestDrive 'mapped'

        Invoke-Phase -OutDir $outDir | Should -Be 0
        $objectTypes = @{}
        foreach ($entry in @(Read-SmokeJson -Path (Join-Path $outDir 'created-ids.module.core.json'))) { $objectTypes[$entry.id] = $entry.objectType }

        $objectTypes['filter-1'] | Should -Be 'deviceManagement/assignmentFilters'
        $objectTypes['group-1'] | Should -Be 'groups'
        $objectTypes['app-1'] | Should -Be 'deviceAppManagement/mobileApps'
        $objectTypes['script-1'] | Should -Be 'deviceManagement/deviceHealthScripts'
        $objectTypes.ContainsKey('policy-1') | Should -BeTrue
        $objectTypes['policy-1'] | Should -BeNullOrEmpty -Because 'a baseline policy goes to the collection of its template''s @odata.type'
        $objectTypes.ContainsKey('filter-0') | Should -BeFalse
    }

    It 'Marks the results aborted and exits 1 when the module throws after writing its report, and keeps the created ids' {
        $script:ModulePhaseTestThrow = 'The module failed after it wrote its report.'
        $outDir = Join-Path $TestDrive 'threw'

        Invoke-Phase -OutDir $outDir | Should -Be 1
        $results = Read-SmokeResult -Path (Join-Path $outDir 'results/smoke-results.module.core.create.json')

        $results.aborted | Should -BeTrue
        $results.abortMessage | Should -Match 'failed after it wrote its report'
        @($results.items) | Should -HaveCount 6
        @(Read-SmokeJson -Path (Join-Path $outDir 'created-ids.module.core.json')).id | Should -Contain 'filter-1'
        Should -Invoke Invoke-IntuneHydration -Times 1 -Exactly
    }
}

Describe 'Invoke-SmokeWebAppPhase' {
    BeforeAll {
        $script:NpmTestFixture = Join-Path $script:Fixtures 'webapp-core-create-offline.json'
        $script:WebApp = Join-Path $TestDrive 'webapp'
        $null = New-Item -Path $script:WebApp -ItemType Directory -Force
        $script:WebToken = [guid]::NewGuid().ToString('N')
        $script:Token = ConvertTo-SecureString -String $script:WebToken -AsPlainText -Force

        # The web app runner: records its arguments and environment, writes its outputs, exits with $NpmTestExit.
        # It runs in a child scope of the script under test, so it reads its state by unqualified names.
        function npm {
            $NpmTestCalls.Add(@{
                    Arguments = @($args); Location = (Get-Location).Path
                    Token = $env:SMOKE_GRAPH_TOKEN; Tenant = $env:EXPECTED_TENANT_ID; Client = $env:SMOKE_CLIENT_ID; ToolSha = $env:SMOKE_TOOL_SHA
                })
            $out = $args[[array]::IndexOf($args, '--out') + 1]
            if ($NpmTestWritesResults) {
                $null = New-Item -Path $out -ItemType Directory -Force
                $phase = $args[[array]::IndexOf($args, '--phase') + 1]
                Copy-Item -LiteralPath $NpmTestFixture -Destination (Join-Path $out 'smoke-results.json')
                Set-Content -LiteralPath (Join-Path $out 'created-ids.json') -Value "[{`"category`":null,`"objectType`":`"groups`",`"id`":`"$phase-1`",`"rawName`":`"[smokeweb] G`",`"url`":`"x`"}]"
            }
            $global:LASTEXITCODE = $NpmTestExit
        }
    }

    BeforeEach {
        $script:NpmTestCalls = [System.Collections.Generic.List[hashtable]]::new()
        $script:NpmTestWritesResults = $true
        $script:NpmTestExit = 0
    }

    It 'Runs npm run smoke offline with the state file and collects the results and created ids' {
        $outDir = Join-Path $TestDrive 'offline'

        & (Join-Path $script:ScriptDir 'Invoke-SmokeWebAppPhase.ps1') -Slice core -Phase create -Mode offline -OutDir $outDir -WebAppPath $script:WebApp -StatePath (Join-Path $TestDrive 'state/fake-tenant.json') -ToolSha 'abc' 6>$null

        $LASTEXITCODE | Should -Be 0
        $call = $script:NpmTestCalls[0]
        $call.Arguments[0..2] | Should -Be @('run', 'smoke', '--')
        ($call.Arguments -join ' ') | Should -Match '--mode offline --slice core --phase create --out .+ --prefix \[smokeweb\]  --state .+fake-tenant\.json$'
        $call.Location | Should -Be (Get-Item -LiteralPath $script:WebApp).FullName
        $call.Token | Should -BeNullOrEmpty
        $call.ToolSha | Should -Be 'abc'
        Join-Path $outDir 'results/smoke-results.webapp.core.create.json' | Should -Exist
        @(Read-SmokeJson -Path (Join-Path $outDir 'created-ids.webapp.core.json'))[0].id | Should -Be 'create-1'
    }

    It 'Passes the token to the npm process only and removes it afterwards' {
        & (Join-Path $script:ScriptDir 'Invoke-SmokeWebAppPhase.ps1') -Slice core -Phase delete -Mode live -OutDir (Join-Path $TestDrive 'live') -WebAppPath $script:WebApp -AccessToken $script:Token -ExpectedTenantId $script:TenantId -ClientId '11111111-2222-3333-4444-555555555555' 6>$null

        $script:NpmTestCalls[0].Token | Should -Be $script:WebToken
        $script:NpmTestCalls[0].Tenant | Should -Be $script:TenantId
        $env:SMOKE_GRAPH_TOKEN | Should -BeNullOrEmpty
        $env:EXPECTED_TENANT_ID | Should -BeNullOrEmpty
        Join-Path $TestDrive 'live/created-ids.webapp.core.json' | Should -Not -Exist
    }

    It 'Writes aborted results when the runner wrote none, and keeps its exit code' {
        $script:NpmTestWritesResults = $false
        $script:NpmTestExit = 2
        $outDir = Join-Path $TestDrive 'guard-failed'

        & (Join-Path $script:ScriptDir 'Invoke-SmokeWebAppPhase.ps1') -Slice apps -Phase create -Mode live -OutDir $outDir -WebAppPath $script:WebApp -AccessToken $script:Token -ExpectedTenantId $script:TenantId -ClientId '11111111-2222-3333-4444-555555555555' 6>$null
        $results = Read-SmokeResult -Path (Join-Path $outDir 'results/smoke-results.webapp.apps.create.json')

        $LASTEXITCODE | Should -Be 2
        $results.aborted | Should -BeTrue
        $results.abortMessage | Should -Match 'exited 2'
    }

    It 'Refuses a tenant mode without a token' {
        { & (Join-Path $script:ScriptDir 'Invoke-SmokeWebAppPhase.ps1') -Slice core -Phase create -Mode live -OutDir $TestDrive -WebAppPath $script:WebApp } | Should -Throw '*needs -AccessToken*'
        $script:NpmTestCalls | Should -HaveCount 0
    }
}

Describe 'The module offline mode end to end' {
    BeforeAll {
        $script:RunDir = Join-Path $TestDrive 'e2e'
        $script:OutDir = Join-Path $script:RunDir 'offline'
        $script:Log = & pwsh -NoProfile -NonInteractive -File (Join-Path $script:ScriptDir 'Invoke-SmokeOffline.ps1') -OutDir $script:OutDir -ToolSha '1111111111111111111111111111111111111111' 2>&1 | Out-String
        $script:ExitCode = $LASTEXITCODE

        # The compare job: the module's offline results next to a web app results file of the same slice, phase and mode.
        Copy-Item -LiteralPath (Join-Path $script:Fixtures 'webapp-core-create-offline.json') -Destination (Join-Path $script:OutDir 'results/smoke-results.webapp.core.create.json')
        $script:CompareDir = Join-Path $script:RunDir 'compare'
        & (Join-Path $script:ScriptDir 'Invoke-SmokeCompare.ps1') -ResultsDir $script:OutDir -OutDir $script:CompareDir -Tools both
        $script:Classification = Read-SmokeJson -Path (Join-Path $script:CompareDir 'classification.json')
        $script:Parity = Read-SmokeJson -Path (Join-Path $script:CompareDir 'parity.core.create.json')

        $script:ReportDir = Join-Path $TestDrive 'report'
        & (Join-Path $script:ScriptDir 'Write-SmokeSummary.ps1') -InputDir $script:RunDir -OutDir $script:ReportDir -Mode offline -JobResultsJson '{"offline":{"result":"success"}}' -ModuleSha '1111111111111111111111111111111111111111' 6>$null
        $script:Summary = Get-Content -LiteralPath (Join-Path $script:ReportDir 'summary.md') -Raw
        $script:Verdict = Read-SmokeJson -Path (Join-Path $script:ReportDir 'verdict.json')

        function Get-ClassificationRecord {
            param([string]$Slice, [string]$Phase, [string]$Name)
            return @($script:Classification.items | Where-Object { $_.tool -eq 'module' -and $_.slice -eq $Slice -and $_.phase -eq $Phase -and $_.name -eq $Name })
        }
    }

    It 'Passes every step: guard, inventory, sweeps, all phases of all slices, verify' {
        $script:ExitCode | Should -Be 0 -Because $script:Log
    }

    It 'Writes the results of every slice and phase, none aborted' {
        foreach ($slice in 'core', 'apps', 'cis') {
            foreach ($phase in 'create', 'delete-plan', 'delete') {
                $results = Read-SmokeResult -Path (Join-Path $script:OutDir "results/smoke-results.module.$slice.$phase.json")
                $results.aborted | Should -BeFalse
                $results.mode | Should -Be 'offline'
                $results.toolSha | Should -Be '1111111111111111111111111111111111111111'
                @($results.items | Where-Object outcome -In 'created', 'would-delete', 'deleted').Count | Should -BeGreaterThan 0 -Because "$slice $phase"
            }
            Join-Path $script:OutDir "module/$slice/create/Hydration-Summary.json" | Should -Exist
        }
    }

    It 'Creates only smoke-named objects, and records their ids' {
        foreach ($slice in 'core', 'apps', 'cis') {
            $created = @((Read-SmokeResult -Path (Join-Path $script:OutDir "results/smoke-results.module.$slice.create.json")).items | Where-Object outcome -EQ 'created')
            foreach ($item in $created) {
                Test-SmokeName -Name $item.rawName -Tag '[smokeps]' -CaseSensitive | Should -BeTrue -Because $item.rawName
            }
            @(Read-SmokeJson -Path (Join-Path $script:OutDir "created-ids.module.$slice.json")).Count | Should -Be @($created | Where-Object id).Count
        }
    }

    It 'Records the collection of created objects, so the sweeper can read each one by id' {
        foreach ($slice in 'core', 'apps') {
            @(Read-SmokeJson -Path (Join-Path $script:OutDir "created-ids.module.$slice.json") | Where-Object { $_.objectType }).Count | Should -BeGreaterThan 0 -Because $slice
        }
    }

    It 'Deletes in the tool delete what the create made, so the sweep after it found nothing' {
        foreach ($slice in 'core', 'apps', 'cis') {
            $sweep = Read-SmokeJson -Path (Join-Path $script:OutDir "sweep.offline-$slice.json")
            $sweep.expectEmpty | Should -BeTrue
            @($sweep.deleted) | Should -HaveCount 0
        }
    }

    It 'Swept the leftovers of earlier runs, of both tags' {
        $sweep = Read-SmokeJson -Path (Join-Path $script:OutDir 'sweep.offline-pre.json')

        @($sweep.deleted.name | Sort-Object) | Should -Be @('[smokeps] Leftover policy of an earlier run', 'Leftover app of an earlier run - [smokeweb]')
        $sweep.findings | Should -Be 0
    }

    It 'Left no smoke object and changed no pre-existing one' {
        $diff = Read-SmokeJson -Path (Join-Path $script:OutDir 'inventory-diff.offline.json')

        $diff.unchanged | Should -BeTrue
        $diff.leftovers | Should -HaveCount 0
        $diff.findings | Should -Be 0
    }

    It 'Classifies the agent templates as expected: skipped for the agent license that Graph refused with 1267' {
        foreach ($name in 'Block all agent users from accessing resources', 'Block all agent identities from accessing resources') {
            $record = @(Get-ClassificationRecord -Slice core -Phase create -Name $name)
            $record | Should -HaveCount 1
            $record[0].verdict | Should -Be 'expected'
            $record[0].outcome | Should -Be 'skipped-gated'
            $record[0].subCode | Should -Be '1267'
        }
    }

    It 'Classifies every module success as ok and every gated skip as expected, with no finding' {
        $module = @($script:Classification.items | Where-Object tool -EQ 'module')

        @($module | Where-Object { $_.outcome -in 'created', 'deleted', 'would-delete' -and $_.verdict -ne 'ok' }) | Should -HaveCount 0
        @($module | Where-Object outcome -EQ 'skipped-gated' | Where-Object verdict -NE 'expected') | Should -HaveCount 0
        @($module | Where-Object finding) | Should -HaveCount 0
    }

    It 'Classifies the Apple ADE create skips as expected when no DEP token is configured' {
        foreach ($name in 'iOS and iPadOS ADE Enrollment Profile', 'macOS ADE Enrollment Profile') {
            $record = @(Get-ClassificationRecord -Slice core -Phase create -Name $name)
            $record | Should -HaveCount 1
            $record[0].outcome | Should -Be 'skipped-gated'
            $record[0].verdict | Should -Be 'expected'
        }
        foreach ($phase in 'delete-plan', 'delete') {
            @(Get-ClassificationRecord -Slice core -Phase $phase -Name 'macOS DEP enrollment profiles') | Should -HaveCount 0
        }
    }

    It 'Compares the module with the web app: match, known difference, regression and only-in cases' {
        $byName = @{}
        foreach ($item in $script:Parity.items) { $byName[$item.name] = $item }

        $script:Parity.evaluated | Should -BeTrue
        $script:Parity.slice | Should -Be 'core'
        $byName['Block legacy authentication'].case | Should -Be 'match'
        $byName['First Alert'].case | Should -Be 'match'
        $byName['Block all agent users from accessing resources'].case | Should -Be 'known-difference'
        $byName['Block all agent users from accessing resources'].finding | Should -BeFalse
        $byName['Require multifactor authentication for all users'].case | Should -Be 'parity-regression'
        $byName['Only in the web app'].case | Should -Be 'only-in-webapp'
        $byName['Block legacy authentication'].module[0].id | Should -BeLike 'new-*'
    }

    It 'Writes a red summary with the parity table and the inventory verdict' {
        $script:Verdict.red | Should -BeTrue
        $script:Verdict.fingerprint | Should -Match '^[0-9a-f]{64}$'
        $script:Summary | Should -Match '\| module \| core \| \d+ \| 0 \| \d+ \| 0 \| 0 \| \d+ \| 0 \|'
        $script:Summary | Should -Match '### core create'
        $script:Summary | Should -Match 'parity-regression'
        $script:Summary | Should -Match 'no pre-existing object changed'
    }

    It 'Holds nothing shaped like a token in the files to upload' {
        $global:LASTEXITCODE = 0
        & (Join-Path $script:ScriptDir 'Test-SmokeArtifactSecret.ps1') -Path $script:OutDir, $script:CompareDir, $script:ReportDir 6>$null

        $LASTEXITCODE | Should -Be 0
    }

}
