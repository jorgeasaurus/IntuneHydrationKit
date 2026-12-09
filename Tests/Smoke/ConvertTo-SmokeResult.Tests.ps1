#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    $script:ScriptPath = Join-Path $script:RepoRoot 'scripts/smoke/ConvertTo-SmokeResult.ps1'
    $script:Fixtures = Join-Path $PSScriptRoot 'Fixtures'
    $script:ModuleVersion = (Import-PowerShellDataFile -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1')).ModuleVersion
    Import-Module (Join-Path $script:RepoRoot 'scripts/smoke/SmokeCommon.psm1') -Force

    function Invoke-Converter {
        param(
            [string]$ReportPath,
            [string]$Slice = 'core',
            [string]$Phase = 'create',
            [string]$Mode = 'live',
            [string]$Prefix = '[smokeps] ',
            [string]$AbortMessage
        )

        $outFile = Join-Path $TestDrive "smoke-results-$([guid]::NewGuid()).json"
        $arguments = @{
            ReportPath = $ReportPath
            Slice      = $Slice
            Phase      = $Phase
            Mode       = $Mode
            Prefix     = $Prefix
            ToolSha    = '2222222222222222222222222222222222222222'
            OutFile    = $outFile
        }
        if ($AbortMessage) {
            $arguments.AbortMessage = $AbortMessage
        }
        & $script:ScriptPath @arguments
        return $outFile
    }

    function New-Report {
        param([hashtable[]]$Result)

        $path = Join-Path $TestDrive "report-$([guid]::NewGuid()).json"
        @{ Results = @($Result) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding utf8
        return $path
    }

    function Get-ResultItem {
        param($Results, [string]$RawName)

        $items = @($Results.items | Where-Object { $_.rawName -eq $RawName })
        $items | Should -HaveCount 1
        return $items[0]
    }
}

Describe 'ConvertTo-SmokeResult' {
    Context 'A create report with prefix-named results' {
        BeforeAll {
            $script:OutFile = Invoke-Converter -ReportPath (Join-Path $script:Fixtures 'module-report-core-create.json')
            $script:Results = Read-SmokeResult -Path $script:OutFile
        }

        It 'Should write a module smoke-results.v1 file for the slice, phase and mode' {
            $script:Results.schema | Should -BeExactly 'smoke-results.v1'
            $script:Results.tool | Should -BeExactly 'module'
            $script:Results.toolVersion | Should -BeExactly $script:ModuleVersion
            $script:Results.toolSha | Should -BeExactly '2222222222222222222222222222222222222222'
            $script:Results.catalogSha | Should -BeExactly '2222222222222222222222222222222222222222'
            $script:Results.slice | Should -BeExactly 'core'
            $script:Results.phase | Should -BeExactly 'create'
            $script:Results.mode | Should -BeExactly 'live'
            $script:Results.prefix | Should -BeExactly '[smokeps] '
            $script:Results.aborted | Should -BeFalse
            $script:Results.abortMessage | Should -BeNullOrEmpty
        }

        It 'Should write slice, phase and mode in lower case when they are given in another case' {
            $results = Read-SmokeResult -Path (Invoke-Converter -ReportPath (Join-Path $script:Fixtures 'module-report-core-create.json') -Slice 'Core' -Phase 'Create' -Mode 'Live')

            $results.slice | Should -BeExactly 'core'
            $results.phase | Should -BeExactly 'create'
            $results.mode | Should -BeExactly 'live'
        }

        It 'Should keep every result as one item, in order' {
            $script:Results.items.rawName | Should -Be @(
                '[smokeps] Windows Devices'
                '[smokeps] Windows 11'
                '[smokeps] Block legacy authentication'
                '[smokeps] Block all agent users from accessing resources'
                '[smokeps] Require multifactor authentication for risky sign-ins'
                '[smokeps] Secure account recovery with identity verification (Preview)'
                '[smokeps] Autopilot - User Driven'
            )
        }

        It "Should turn '<RawName>' into '<Name>' in <Category> with outcome <Outcome>" -ForEach @(
            @{ RawName = '[smokeps] Windows Devices'; Name = 'Windows Devices'; Category = 'dynamicGroups'; Outcome = 'created'; TemplatePath = 'DynamicGroups/OS-Groups.json' }
            @{ RawName = '[smokeps] Windows 11'; Name = 'Windows 11'; Category = 'deviceFilters'; Outcome = 'created'; TemplatePath = 'Filters/Windows-OSVersion-Filters.json' }
            @{ RawName = '[smokeps] Block legacy authentication'; Name = 'Block legacy authentication'; Category = 'conditionalAccess'; Outcome = 'created'; TemplatePath = 'ConditionalAccess/Block legacy authentication.json' }
            @{ RawName = '[smokeps] Require multifactor authentication for risky sign-ins'; Name = 'Require multifactor authentication for risky sign-ins'; Category = 'conditionalAccess'; Outcome = 'skipped-gated'; TemplatePath = 'ConditionalAccess/Require multifactor authentication for risky sign-ins.json' }
            @{ RawName = '[smokeps] Secure account recovery with identity verification (Preview)'; Name = 'Secure account recovery with identity verification (Preview)'; Category = 'conditionalAccess'; Outcome = 'skipped-gated'; TemplatePath = 'ConditionalAccess/Secure account recovery with identity verification (Preview).json' }
            @{ RawName = '[smokeps] Autopilot - User Driven'; Name = 'Autopilot - User Driven'; Category = 'enrollmentProfiles'; Outcome = 'failed'; TemplatePath = 'Enrollment/Windows-Autopilot-Profile.json' }
        ) {
            $item = Get-ResultItem -Results $script:Results -RawName $RawName

            $item.name | Should -BeExactly $Name
            $item.category | Should -BeExactly $Category
            $item.outcome | Should -BeExactly $Outcome
            $item.templatePath | Should -BeExactly $TemplatePath
        }

        It 'Should keep the Graph status, code, sub code and message of the agent license skip' {
            $item = Get-ResultItem -Results $script:Results -RawName '[smokeps] Block all agent users from accessing resources'

            $item.outcome | Should -BeExactly 'skipped-gated'
            $item.graphStatus | Should -Be 400
            $item.graphCode | Should -BeExactly 'BadRequest'
            $item.subCode | Should -BeExactly '1267'
            $item.message | Should -BeExactly 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
            $item.objectType | Should -BeExactly 'ConditionalAccessPolicy'
            $item.id | Should -BeNullOrEmpty
        }

        It 'Should give an item without a Graph error null status, code and sub code' {
            $item = Get-ResultItem -Results $script:Results -RawName '[smokeps] Block legacy authentication'

            $item.graphStatus | Should -BeNullOrEmpty
            $item.graphCode | Should -BeNullOrEmpty
            $item.subCode | Should -BeNullOrEmpty
            $item.id | Should -BeExactly 'ca-1'
            (Get-Content -LiteralPath $script:OutFile -Raw) | Should -Not -Match '"graphStatus":\s*0'
        }

        It 'Should give every item and the file each field smoke-results.schema.json requires' {
            $schema = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/smoke-results.schema.json')
            $file = Read-SmokeJson -Path $script:OutFile

            foreach ($field in $schema['required']) {
                $file.Contains($field) | Should -BeTrue -Because "the file needs '$field'"
            }
            foreach ($item in $file['items']) {
                foreach ($field in $schema['$defs']['item']['required']) {
                    $item.Contains($field) | Should -BeTrue -Because "item '$($item['rawName'])' needs '$field'"
                }
                $item['outcome'] | Should -BeIn $schema['$defs']['item']['properties']['outcome']['enum']
            }
        }
    }

    Context 'An apps report with suffix-named results' {
        BeforeAll {
            $script:Results = Read-SmokeResult -Path (Invoke-Converter -ReportPath (Join-Path $script:Fixtures 'module-report-apps-create.json') -Slice 'apps')
        }

        It "Should turn '<RawName>' into '<Name>'" -ForEach @(
            @{ RawName = '7-Zip - [smokeps]'; Name = '7-Zip'; Outcome = 'created'; TemplatePath = 'MobileApps/Windows/WinGet/Apps/7-zip.json' }
            @{ RawName = 'Microsoft Edge - [smokeps]'; Name = 'Microsoft Edge'; Outcome = 'created'; TemplatePath = 'MobileApps/macOS/MicrosoftEdge.json' }
            @{ RawName = 'Company Portal - [smokeps]'; Name = 'Company Portal'; Outcome = 'failed'; TemplatePath = 'MobileApps/Windows/Store/CompanyPortal.json' }
            @{ RawName = '[smokeps] WinGet App Updates (System)'; Name = 'WinGet App Updates (System)'; Outcome = 'created'; TemplatePath = $null }
        ) {
            $item = Get-ResultItem -Results $script:Results -RawName $RawName

            $item.name | Should -BeExactly $Name
            $item.category | Should -BeExactly 'mobileApps'
            $item.outcome | Should -BeExactly $Outcome
            $item.templatePath | Should -Be $TemplatePath
        }

        It 'Should keep the status and code of the failed app' {
            $item = Get-ResultItem -Results $script:Results -RawName 'Company Portal - [smokeps]'

            $item.graphStatus | Should -Be 400
            $item.graphCode | Should -BeExactly 'BadRequest'
            $item.subCode | Should -BeNullOrEmpty
        }
    }

    Context 'Actions' {
        It "Should turn Action <Action> into outcome <Outcome>" -ForEach @(
            @{ Action = 'Created'; Outcome = 'created' }
            @{ Action = 'Updated'; Outcome = 'updated' }
            @{ Action = 'Deleted'; Outcome = 'deleted' }
            @{ Action = 'WouldCreate'; Outcome = 'would-create' }
            @{ Action = 'WouldUpdate'; Outcome = 'would-create' }
            @{ Action = 'WouldDelete'; Outcome = 'would-delete' }
            @{ Action = 'Failed'; Outcome = 'failed' }
        ) {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = $Action; Status = 'Success'; ImportKey = 'deviceFilters' }

            $results = Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)

            $results.items[0].outcome | Should -BeExactly $Outcome
        }
    }

    # Every Status text the module gives a Skipped result (Public/ and Private/, -Action 'Skipped').
    Context 'Skipped results' {
        It "Should turn Skipped '<Status>' into <Outcome>" -ForEach @(
            @{ Status = 'Already exists'; Outcome = 'skipped-exists' }
            @{ Status = 'Already exists (race condition)'; Outcome = 'skipped-exists' }
            @{ Status = 'Already exists (legacy name)'; Outcome = 'skipped-exists' }
            @{ Status = 'Group already exists'; Outcome = 'skipped-exists' }
            @{ Status = 'Group already exists (race condition)'; Outcome = 'skipped-exists' }
            @{ Status = 'Group already exists with correct owner'; Outcome = 'skipped-exists' }
            @{ Status = 'Already current'; Outcome = 'skipped-exists' }
            @{ Status = 'Requires Premium P2 license'; Outcome = 'skipped-gated' }
            @{ Status = 'Requires private preview: identityVerification'; Outcome = 'skipped-gated' }
            @{ Status = 'Missing Windows Driver Update license (requires Windows E3/E5, M365 Business Premium, or equivalent)'; Outcome = 'skipped-gated' }
            @{ Status = 'No DEP token configured'; Outcome = 'skipped-gated' }
            @{ Status = 'FeatureUnavailable'; Outcome = 'skipped-gated' }
            @{ Status = 'InsufficientPermissions'; Outcome = 'skipped-gated' }
            @{ Status = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'; Outcome = 'skipped-gated' }
            @{ Status = "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"; Outcome = 'skipped-gated' }
            @{ Status = 'Requires tenant authorization for Microsoft Graph private preview feature: AccountRecovery'; Outcome = 'skipped-gated' }
            @{ Status = 'Not deleted: policy is enabled (must be disabled)'; Outcome = 'skipped-inuse' }
            @{ Status = 'Not deleted: policy is enabledForReportingButNotEnforced (must be disabled)'; Outcome = 'skipped-inuse' }
            @{ Status = 'Device filter is used by one or more assignments. Remove the filter from those assignments, then delete it again.'; Outcome = 'skipped-inuse' }
            @{ Status = 'Already deleted'; Outcome = 'skipped-other' }
            @{ Status = 'Group exists after indeterminate creation response'; Outcome = 'skipped-other' }
            @{ Status = 'No packages'; Outcome = 'skipped-other' }
            @{ Status = 'Unsupported @odata.type: #microsoft.graph.windowsKioskConfiguration'; Outcome = 'skipped-other' }
            @{ Status = 'Missing @odata.type'; Outcome = 'skipped-other' }
            @{ Status = 'Unknown @odata.type: #microsoft.graph.unknown'; Outcome = 'skipped-other' }
            @{ Status = 'No endpoint mapping for Scripts'; Outcome = 'skipped-other' }
            @{ Status = 'No Windows enrollment templates found; enrollment profile delete skipped to avoid unscoped cleanup'; Outcome = 'skipped-other' }
            @{ Status = 'No macOS enrollment templates found; DEP enrollment profile delete skipped to avoid unscoped cleanup'; Outcome = 'skipped-other' }
            @{ Status = 'Skipped for a reason nobody wrote down yet'; Outcome = 'skipped-other' }
        ) {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Skipped'; Status = $Status; ImportKey = 'conditionalAccess' }

            $results = Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)

            $results.items[0].outcome | Should -BeExactly $Outcome
            $results.items[0].message | Should -BeExactly $Status
        }

        It 'Should give the agent license skip the sub code 1267, as the web app does' {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Skipped'; Status = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'; HttpStatus = 400; ErrorCode = 'BadRequest'; ImportKey = 'conditionalAccess' }

            $item = (Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)).items[0]

            $item.outcome | Should -BeExactly 'skipped-gated'
            $item.subCode | Should -BeExactly '1267'
            $item.graphStatus | Should -Be 400
            $item.graphCode | Should -BeExactly 'BadRequest'
        }

        It 'Should read the sub code after the HTTP prefix and label of a single-request failure' {
            $status = 'HTTP 400 - Invalid request - 1267: Cannot create or update Conditional Access policies that target agents.'
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Failed'; Status = $status; HttpStatus = 400; ErrorCode = 'BadRequest'; ImportKey = 'conditionalAccess' }

            $item = (Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)).items[0]

            $item.outcome | Should -BeExactly 'failed'
            $item.subCode | Should -BeExactly '1267'
            $item.message | Should -BeExactly $status
            $item.graphStatus | Should -Be 400
        }

        It 'Should give the <Code> skip the sub code <Code>, as the web app does' -ForEach @(
            @{ Code = '1342'; Status = "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated" }
            @{ Code = '1101'; Status = 'Requires tenant authorization for Microsoft Graph private preview feature: AccountRecovery' }
        ) {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Skipped'; Status = $Status; HttpStatus = 400; ErrorCode = 'BadRequest'; ImportKey = 'conditionalAccess' }

            $item = (Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)).items[0]

            $item.outcome | Should -BeExactly 'skipped-gated'
            $item.subCode | Should -BeExactly $Code
            $item.message | Should -BeExactly $Status
            $item.graphStatus | Should -Be 400
            $item.graphCode | Should -BeExactly 'BadRequest'
        }

        It "Should not read 'in user' as in use" {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Skipped'; Status = 'Not supported in user scope'; ImportKey = 'mobileApps' }

            $results = Read-SmokeResult -Path (Invoke-Converter -ReportPath $report)

            $results.items[0].outcome | Should -BeExactly 'skipped-other'
        }
    }

    Context 'A missing report' {
        It 'Should write an aborted file with the given message and no items' {
            $outFile = Invoke-Converter -ReportPath (Join-Path $TestDrive 'missing/Hydration-Summary.json') -Phase 'delete' -AbortMessage 'Pre-flight failed: no Intune licence.'

            $results = Read-SmokeResult -Path $outFile

            $results.aborted | Should -BeTrue
            $results.abortMessage | Should -BeExactly 'Pre-flight failed: no Intune licence.'
            $results.phase | Should -BeExactly 'delete'
            @($results.items) | Should -HaveCount 0
            (Get-Content -LiteralPath $outFile -Raw) | Should -Match '"items":\s*\[\]'
        }

        It 'Should name the report path when no message is given' {
            $reportPath = Join-Path $TestDrive 'missing/Hydration-Summary.json'

            $results = Read-SmokeResult -Path (Invoke-Converter -ReportPath $reportPath)

            $results.aborted | Should -BeTrue
            $results.abortMessage | Should -Match ([regex]::Escape($reportPath))
        }
    }

    Context 'Report sizes' {
        It 'Should write an empty items array for a report with no results' {
            $report = Join-Path $TestDrive 'empty.json'
            '{ "Summary": {}, "Results": [] }' | Set-Content -LiteralPath $report -Encoding utf8

            $outFile = Invoke-Converter -ReportPath $report

            (Read-SmokeResult -Path $outFile).aborted | Should -BeFalse
            (Get-Content -LiteralPath $outFile -Raw) | Should -Match '"items":\s*\[\]'
        }

        It 'Should write an items array for a report with one result' {
            $report = New-Report -Result @{ Name = '[smokeps] Only'; Action = 'Created'; Status = 'Success'; ImportKey = 'deviceFilters' }

            $outFile = Invoke-Converter -ReportPath $report

            (Read-SmokeJson -Path $outFile)['items'] -is [array] | Should -BeTrue
            @((Read-SmokeResult -Path $outFile).items) | Should -HaveCount 1
        }
    }

    Context 'App attempts' {
        It 'Should write attempts as a JSON integer for a WinGet Win32 app result with Attempts' {
            $report = New-Report -Result @{ Name = '7-Zip - [smokeps]'; Action = 'Created'; Status = '24.09'; ImportKey = 'mobileApps'; Type = 'WinGetWin32App'; Attempts = 2 }

            $outFile = Invoke-Converter -ReportPath $report -Slice 'apps'

            (Get-Content -LiteralPath $outFile -Raw) | Should -MatchExactly '"attempts": 2[,\r\n]'
            $item = (Read-SmokeJson -Path $outFile)['items'][0]
            $item['attempts'] | Should -Be 2
        }

        It 'Should leave attempts out of an item whose result <Case>' -ForEach @(
            @{ Case = 'has no Attempts'; Result = @{ Name = '7-Zip - [smokeps]'; Action = 'Created'; Status = '24.09'; ImportKey = 'mobileApps'; Type = 'WinGetWin32App' } }
            @{ Case = 'has Attempts 0'; Result = @{ Name = '7-Zip - [smokeps]'; Action = 'Created'; Status = '24.09'; ImportKey = 'mobileApps'; Type = 'WinGetWin32App'; Attempts = 0 } }
        ) {
            $outFile = Invoke-Converter -ReportPath (New-Report -Result $Result) -Slice 'apps'

            (Get-Content -LiteralPath $outFile -Raw) | Should -Not -Match '"attempts"'
            (Read-SmokeJson -Path $outFile)['items'][0].Contains('attempts') | Should -BeFalse
        }

        It 'Should declare attempts in smoke-results.schema.json as an optional integer of at least 1' {
            $item = (Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/smoke-results.schema.json'))['$defs']['item']

            $item['properties']['attempts']['type'] | Should -BeExactly 'integer'
            $item['properties']['attempts']['minimum'] | Should -Be 1
            $item['required'] | Should -Not -Contain 'attempts'
        }

        It 'Should let smoke-results.schema.json accept attempts <Attempts> as <Valid>' -ForEach @(
            @{ Attempts = 1; Valid = $true }
            @{ Attempts = 3; Valid = $true }
            @{ Attempts = 0; Valid = $false }
        ) {
            $schema = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'smoke/smoke-results.schema.json') -Raw
            $report = New-Report -Result @{ Name = '7-Zip - [smokeps]'; Action = 'Created'; Status = '24.09'; ImportKey = 'mobileApps'; Type = 'WinGetWin32App' }
            $file = Read-SmokeJson -Path (Invoke-Converter -ReportPath $report -Slice 'apps')
            # Test-Json's JSON Schema draft support differs between PowerShell versions.
            if (-not (Test-Json -Json ($file | ConvertTo-Json -Depth 10) -Schema $schema -ErrorAction SilentlyContinue)) {
                Set-ItResult -Skipped -Because 'Test-Json cannot validate a converter file against this schema on this PowerShell version'
                return
            }
            $file['items'][0]['attempts'] = $Attempts

            Test-Json -Json ($file | ConvertTo-Json -Depth 10) -Schema $schema -ErrorAction SilentlyContinue | Should -Be $Valid
        }
    }

    Context 'Entries of Results that are not hydration results' {
        It 'Should skip them with a warning and keep the results around them' {
            $report = Join-Path $TestDrive 'stray.json'
            @{
                Results = @(
                    @{ Name = '[smokeps] Alert'; Action = 'Created'; Status = 'Success'; ImportKey = 'notificationTemplates' }
                    @{ '@odata.context' = 'https://graph.microsoft.com/beta/$metadata#localizedNotificationMessages'; id = 'loc-1'; locale = 'en-us' }
                    'text'
                    @{ Name = '[smokeps] Next'; Action = 'Created'; Status = 'Success'; ImportKey = 'notificationTemplates' }
                )
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $report -Encoding utf8

            $outFile = Join-Path $TestDrive 'stray-results.json'
            & $script:ScriptPath -ReportPath $report -Slice 'core' -Phase 'create' -Mode 'live' -Prefix '[smokeps] ' -OutFile $outFile -WarningVariable warnings -WarningAction SilentlyContinue

            (Read-SmokeResult -Path $outFile).items.name | Should -Be @('Alert', 'Next')
            $warnings | Should -HaveCount 1
            "$($warnings[0])" | Should -BeLike 'Skipped 2 entries*'
        }
    }

    Context 'Input it refuses' {
        It "Should throw for the prefix '<Prefix>', with or without a report" -ForEach @(
            @{ Prefix = '[IHD] ' }
            @{ Prefix = 'smokeps ' }
        ) {
            $report = New-Report -Result @{ Name = '[IHD] Item'; Action = 'Created'; Status = 'Success'; ImportKey = 'deviceFilters' }

            { Invoke-Converter -ReportPath $report -Prefix $Prefix } | Should -Throw '*not a smoke prefix*'
            { Invoke-Converter -ReportPath (Join-Path $TestDrive 'missing.json') -Prefix $Prefix } | Should -Throw '*not a smoke prefix*'
        }

        It 'Should throw for a result without an ImportKey' {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Created'; Status = 'Success' }

            { Invoke-Converter -ReportPath $report } | Should -Throw "*'[[]smokeps] Item'*no ImportKey*"
        }

        It 'Should throw for a result without a name' {
            $report = New-Report -Result @{ Name = '[smokeps] '; Action = 'Created'; Status = 'Success'; ImportKey = 'deviceFilters' }

            { Invoke-Converter -ReportPath $report } | Should -Throw '*no name*'
        }

        It 'Should throw for an Action it does not know' {
            $report = New-Report -Result @{ Name = '[smokeps] Item'; Action = 'Repaired'; Status = 'Success'; ImportKey = 'deviceFilters' }

            { Invoke-Converter -ReportPath $report } | Should -Throw "*Unknown result Action 'Repaired'*"
        }

        It 'Should throw for a report that is not JSON' {
            $report = Join-Path $TestDrive 'broken.json'
            'not json' | Set-Content -LiteralPath $report -Encoding utf8

            { Invoke-Converter -ReportPath $report } | Should -Throw '*Cannot read JSON*'
        }
    }
}

Describe 'A Conditional Access run of the module, converted and classified: <Shape>' -ForEach @(
    @{
        # The shape of live run 47994498991: a generic error.message, the reason in innerError.message.
        Shape     = 'the reason in innerError.message'
        ErrorBody = @{ code = 'BadRequest'; message = 'The server could not process the request because it is malformed or incorrect.'; innerError = @{ message = '1267: Cannot create or update Conditional Access policies that target agents. Contact your administrator.' } }
        Outcome   = 'skipped-gated'
        Message   = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        SubCode   = '1267'
        Verdict   = 'expected'
    }
    @{
        Shape     = 'the reason in error.message'
        ErrorBody = @{ code = 'BadRequest'; message = '1267: Cannot create or update Conditional Access policies that target agents. Contact your administrator.' }
        Outcome   = 'skipped-gated'
        Message   = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'
        SubCode   = '1267'
        Verdict   = 'expected'
    }
    @{
        # The entries are not loosened: a 400 that does not carry 1267 is still a finding.
        Shape     = 'a generic 400 with no reason'
        ErrorBody = @{ code = 'BadRequest'; message = 'The server could not process the request because it is malformed or incorrect.'; innerError = @{ 'request-id' = 'r1' } }
        Outcome   = 'failed'
        Message   = 'The server could not process the request because it is malformed or incorrect.'
        SubCode   = $null
        Verdict   = 'regression-changed'
    }
) {
    BeforeAll {
        Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
        $script:AgentError = $ErrorBody

        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Write-Information {} -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest {
            if ($Uri -notlike '*$batch*') {
                return @{ value = @() }
            }
            $responses = foreach ($request in ($Body | ConvertFrom-Json).requests) {
                if ($request.body.displayName -like '*agent*') {
                    @{ id = $request.id; status = 400; body = @{ error = $script:AgentError } }
                } else {
                    @{ id = $request.id; status = 201; body = @{ id = "ca-$($request.id)" } }
                }
            }
            @{ responses = @($responses) }
        } -ModuleName IntuneHydrationKit

        $reportFolder = Join-Path $TestDrive 'module/core/create'
        InModuleScope IntuneHydrationKit -Parameters @{ ReportFolder = $reportFolder } {
            $script:ImportPrefix = '[smokeps] '
            try {
                $results = @(Import-IntuneConditionalAccessPolicy -WarningAction SilentlyContinue | Add-HydrationResultImportKey -ImportKey 'conditionalAccess')
                $settings = @{
                    tenant         = @{ tenantId = '00000000-0000-0000-0000-000000000000' }
                    authentication = @{ environment = 'Global' }
                    reporting      = @{ outputPath = $ReportFolder; formats = @('markdown', 'json') }
                }
                $null = Write-HydrationExecutionSummary -Settings $settings -Results $results -StartTime (Get-Date) -WhatIfEnabled $false
            } finally {
                $script:ImportPrefix = '[IHD] '
            }
        }

        $script:ResultsPath = Invoke-Converter -ReportPath (Join-Path $reportFolder 'Hydration-Summary.json')
        $script:Results = Read-SmokeResult -Path $script:ResultsPath
        $classificationPath = Join-Path $TestDrive 'classification.json'
        & (Join-Path $script:RepoRoot 'scripts/smoke/Get-SmokeClassification.ps1') -ResultsPath $script:ResultsPath -ExpectedOutcomesPath (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json') -OutFile $classificationPath
        $script:Classification = Read-SmokeJson -Path $classificationPath
    }

    It 'Should give the agent template result its outcome, status, code, sub code and template path' {
        $item = Get-ResultItem -Results $script:Results -RawName '[smokeps] Block all agent users from accessing resources'

        $item.name | Should -BeExactly 'Block all agent users from accessing resources'
        $item.category | Should -BeExactly 'conditionalAccess'
        $item.templatePath | Should -BeExactly 'ConditionalAccess/Block all agent users from accessing resources.json'
        $item.outcome | Should -BeExactly $Outcome
        $item.message | Should -BeExactly $Message
        $item.graphStatus | Should -Be 400
        $item.graphCode | Should -BeExactly 'BadRequest'
        $item.subCode | Should -BeExactly $SubCode
    }

    It "Should classify '<Name>' against smoke/expected-outcomes.json" -ForEach @(
        @{ Name = 'Block all agent users from accessing resources'; Agent = $true }
        @{ Name = 'Block all agent identities from accessing resources'; Agent = $true }
        @{ Name = 'Block legacy authentication'; Agent = $false }
    ) {
        $records = @($script:Classification['items'] | Where-Object { $_['name'] -eq $Name })

        $records | Should -HaveCount 1
        $records[0]['verdict'] | Should -BeExactly $(if ($Agent) { $Verdict } else { 'ok' })
        $records[0]['finding'] | Should -Be ($Agent -and $Verdict -ne 'expected')
    }

    It 'Should give every item a template path under ConditionalAccess' {
        $script:Results.items | ForEach-Object { $_.templatePath | Should -BeLike 'ConditionalAccess/*.json' }
    }
}

Describe 'A core create run of the module against a fake tenant, converted and classified' {
    BeforeAll {
        Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force

        # Every list and lookup is empty, every create succeeds except the agent Conditional Access
        # templates (Graph 1267). Any other request throws.
        function Invoke-FakeTenantGraph {
            param([string]$Method, [string]$Uri, [object]$Body)

            if ($Uri -like '*$batch*') {
                $requests = if ($Body -is [string]) { ($Body | ConvertFrom-Json).requests } else { $Body.requests }
                $responses = foreach ($request in $requests) {
                    if ($request.method -eq 'GET') {
                        @{ id = $request.id; status = 200; body = @{ value = @() } }
                    } elseif ($request.body.displayName -like '*agent*') {
                        @{ id = $request.id; status = 400; body = @{ error = @{ code = 'BadRequest'; message = '1267: Cannot create or update Conditional Access policies that target agents.' } } }
                    } else {
                        @{ id = $request.id; status = 201; body = @{ id = "new-$($request.id)" } }
                    }
                }
                return @{ responses = @($responses) }
            }
            if ($Method -eq 'GET') {
                return @{ value = @() }
            }
            if ($Method -eq 'POST') {
                return @{ id = [guid]::NewGuid().ToString() }
            }
            throw "The fake tenant does not handle $Method $Uri."
        }

        Mock Invoke-MgGraphRequest { Invoke-FakeTenantGraph -Method $Method -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
        Mock Get-MgContext { [pscustomobject]@{ Environment = 'Global'; TenantId = '00000000-0000-0000-0000-000000000000' } } -ModuleName IntuneHydrationKit
        Mock Connect-IntuneHydration {} -ModuleName IntuneHydrationKit
        Mock Test-IntunePrerequisites {} -ModuleName IntuneHydrationKit
        Mock Initialize-HydrationLogging {} -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Write-Information {} -ModuleName IntuneHydrationKit
        Mock Test-WindowsDriverUpdateLicense { $true } -ModuleName IntuneHydrationKit
        Mock Start-Sleep {} -ModuleName IntuneHydrationKit

        $reportFolder = Join-Path $TestDrive 'module/core/create'
        $settingsPath = Join-Path $TestDrive 'settings.core.create.json'
        @{
            tenant         = @{ tenantId = '00000000-0000-0000-0000-000000000000' }
            authentication = @{ mode = 'interactive'; environment = 'Global' }
            options        = @{ dryRun = $false; create = $true; delete = $false; force = $true; verbose = $false; importPrefix = '[smokeps] ' }
            imports        = @{
                dynamicGroups = $true; staticGroups = $true; deviceFilters = $true; openIntuneBaseline = $true
                complianceTemplates = $true; appProtection = $true; notificationTemplates = $true
                enrollmentProfiles = $true; conditionalAccess = $true; mobileApps = $false; cisBaselines = $false
            }
            platforms      = @('All')
            reporting      = @{ outputPath = $reportFolder; formats = @('markdown', 'json') }
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $settingsPath -Encoding utf8

        InModuleScope IntuneHydrationKit {
            $script:HydrationState.TenantId = '00000000-0000-0000-0000-000000000000'
        }
        try {
            $script:Run = Invoke-IntuneHydration -SettingsPath $settingsPath -WarningAction SilentlyContinue
        } finally {
            InModuleScope IntuneHydrationKit { $script:ImportPrefix = '[IHD] '; $script:StrictImportPrefix = $false }
        }

        $script:ResultsPath = Join-Path $TestDrive 'module.core.create.json'
        & $script:ScriptPath -ReportPath (Join-Path $reportFolder 'Hydration-Summary.json') -Slice 'core' -Phase 'create' -Mode 'offline' -Prefix '[smokeps] ' -OutFile $script:ResultsPath -WarningAction SilentlyContinue
        $script:Results = Read-SmokeResult -Path $script:ResultsPath
        $classificationPath = Join-Path $TestDrive 'core-classification.json'
        & (Join-Path $script:RepoRoot 'scripts/smoke/Get-SmokeClassification.ps1') -ResultsPath $script:ResultsPath -ExpectedOutcomesPath (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json') -OutFile $classificationPath
        $script:Classification = Read-SmokeJson -Path $classificationPath
    }

    It 'Should give every hydration result of the run one item' {
        $hydrationResults = @($script:Run.Results | Where-Object { $_.PSObject.Properties['Action'] })

        $script:Results.items | Should -HaveCount $hydrationResults.Count
    }

    It 'Should give every item an import key of a step that ran and a template path in the catalog' {
        $manifest = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'Templates/catalog.manifest.json')
        $catalog = foreach ($folder in $manifest['categories'].Keys) {
            foreach ($file in $manifest['categories'][$folder]['files'].Keys) { "$folder/$file" }
        }

        ($script:Results.items.category | Sort-Object -Unique) | Should -Be @(
            'appProtection', 'complianceTemplates', 'conditionalAccess', 'deviceFilters', 'dynamicGroups'
            'enrollmentProfiles', 'notificationTemplates', 'openIntuneBaseline', 'staticGroups'
        )
        $script:Results.items | ForEach-Object { $_.templatePath | Should -BeIn $catalog -Because "'$($_.rawName)' maps to a catalog file" }
    }

    It 'Should classify the agent Conditional Access license skips as expected' {
        $agentRecords = @($script:Classification['items'] | Where-Object { $_['name'] -like 'Block all agent*' })

        $agentRecords | Should -HaveCount 2
        $agentRecords | ForEach-Object {
            $_['outcome'] | Should -BeExactly 'skipped-gated'
            $_['subCode'] | Should -BeExactly '1267'
            $_['verdict'] | Should -BeExactly 'expected'
        }
    }
}
