#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    Import-Module (Join-Path $script:RepoRoot 'scripts/smoke/SmokeCommon.psm1') -Force
    $script:Manifest = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'Templates/catalog.manifest.json')
    $script:ResultsSchema = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/smoke-results.schema.json')
    $script:ExpectedSchema = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/expected-outcomes.schema.json')
    $script:Outcomes = @($script:ResultsSchema['$defs'].item.properties.outcome.enum)
    $script:Phases = @($script:ResultsSchema.properties.phase.enum)

    # Returns one line per problem in an expected-outcomes document. Test-Json is not used because
    # its JSON Schema draft support differs between PowerShell versions.
    function Get-ExpectedOutcomeProblem {
        param([System.Collections.IDictionary]$Document)

        function Test-Key {
            param($Object, [string]$Where, [string[]]$Required, [string[]]$Optional)

            if ($Object -isnot [System.Collections.IDictionary]) {
                return "${Where}: not an object"
            }
            foreach ($key in $Required) {
                $value = $Object[$key]
                if ($null -eq $value -or ($value -is [string] -and [string]::IsNullOrWhiteSpace($value))) { "${Where}: '$key' is missing or empty" }
            }
            foreach ($key in $Object.Keys) {
                if ($key -cnotin @($Required) + @($Optional)) { "${Where}: unknown key '$key'" }
            }
        }

        function Test-TemplatePath {
            param($Object, [string]$Where)

            $path = $Object['templatePath']
            if (-not $path) { return }
            $folder, $file = $path -split '/', 2
            if (-not $script:Manifest.categories.Contains($folder) -or -not $script:Manifest.categories[$folder].files.Contains("$file")) {
                "${Where}: templatePath '$path' is not in Templates/catalog.manifest.json"
            } elseif ($Object['category'] -ceq 'conditionalAccess' -and $Object['name'] -cne [System.IO.Path]::GetFileNameWithoutExtension($file)) {
                "${Where}: a Conditional Access name must be its template file name without .json"
            }
        }

        function Test-Overlap {
            # Two references overlap when one item could match both: same category and name, and not two different template paths.
            param([object[]]$Reference, [string]$Where, [scriptblock]$Scope)

            for ($i = 0; $i -lt $Reference.Count; $i++) {
                for ($j = $i + 1; $j -lt $Reference.Count; $j++) {
                    $first = $Reference[$i]
                    $second = $Reference[$j]
                    if ((& $Scope $first) -eq (& $Scope $second) -and (Find-SmokeEntry -Entry @($first) -Item $second)) {
                        "${Where}: items $i and $j name the same object"
                    }
                }
            }
        }

        Test-Key -Object $Document -Where 'document' -Required 'schemaVersion', 'tenantId', 'assumes', 'notComparable', 'onlyIn', 'entries' -Optional '$schema'
        if ($Document['schemaVersion'] -ne 1) { 'document: schemaVersion must be 1' }
        if ("$($Document['tenantId'])" -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') { 'document: tenantId is not a GUID' }
        foreach ($list in 'notComparable', 'onlyIn', 'entries') {
            if ($Document[$list] -isnot [array]) { "document: '$list' is not an array" }
        }

        $index = 0
        foreach ($category in @($Document['notComparable'])) {
            Test-Key -Object $category -Where "notComparable[$index]" -Required 'category', 'reason'
            if ($category['category'] -cnotin $script:Manifest.importKeys) { "notComparable[$index]: '$($category['category'])' is not an import key" }
            $index++
        }

        $index = 0
        foreach ($onlyIn in @($Document['onlyIn'])) {
            Test-Key -Object $onlyIn -Where "onlyIn[$index]" -Required 'tool', 'category', 'name', 'reason' -Optional 'templatePath'
            if ($onlyIn['tool'] -cnotin 'module', 'webapp') { "onlyIn[$index]: unknown tool '$($onlyIn['tool'])'" }
            if ($onlyIn['category'] -cnotin $script:Manifest.importKeys) { "onlyIn[$index]: '$($onlyIn['category'])' is not an import key" }
            Test-TemplatePath -Object $onlyIn -Where "onlyIn[$index]"
            $index++
        }
        Test-Overlap -Reference @($Document['onlyIn']) -Where 'onlyIn' -Scope { param($Reference) $Reference['tool'] }

        $index = 0
        foreach ($entry in @($Document['entries'])) {
            $where = "entries[$index]"
            Test-Key -Object $entry -Where $where -Required 'category', 'name', 'phase', 'expect', 'reason', 'added' -Optional 'templatePath', 'issue'
            if ($entry['category'] -cnotin $script:Manifest.importKeys) { "${where}: '$($entry['category'])' is not an import key" }
            if ($entry['phase'] -cnotin $script:Phases) { "${where}: unknown phase '$($entry['phase'])'" }
            if ($entry['issue'] -and $entry['issue'] -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+$') { "${where}: issue must look like owner/repo#123" }
            $added = [datetime]::MinValue
            if (-not [datetime]::TryParseExact("$($entry['added'])", 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, 'None', [ref]$added)) { "${where}: added must be a yyyy-MM-dd date" }
            Test-TemplatePath -Object $entry -Where $where

            $expect = $entry['expect']
            Test-Key -Object $expect -Where "$where.expect" -Optional 'module', 'webapp'
            if ($expect -is [System.Collections.IDictionary] -and $expect.Count -eq 0) { "${where}: expect names no tool" }
            foreach ($tool in @($expect.Keys)) {
                $expectation = $expect[$tool]
                Test-Key -Object $expectation -Where "$where.expect.$tool" -Required 'outcome' -Optional 'subCode', 'graphCode', 'messagePattern'
                if ($expectation['outcome'] -cnotin $script:Outcomes) { "$where.expect.${tool}: unknown outcome '$($expectation['outcome'])'" }
                if ($expectation.Contains('subCode') -and "$($expectation['subCode'])" -notmatch '^[0-9]{3,5}$') { "$where.expect.${tool}: subCode must be 3 to 5 digits" }
                if ($expectation.Contains('messagePattern')) {
                    try { [void][regex]::new($expectation['messagePattern']) } catch { "$where.expect.${tool}: messagePattern does not compile" }
                }
            }
            $index++
        }
        Test-Overlap -Reference @($Document['entries']) -Where 'entries' -Scope { param($Reference) $Reference['phase'] }
    }
}

Describe 'smoke/expected-outcomes.json' {
    It 'Should follow the expected-outcomes format' {
        $document = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json')

        Get-ExpectedOutcomeProblem -Document $document | Should -BeNullOrEmpty
    }

    It 'Should expect both tools to skip exactly the CIS templates with unfilled placeholders' {
        . (Join-Path $script:RepoRoot 'Private/Baselines/Get-HydrationTemplatePlaceholder.ps1')
        $templatesRoot = (Resolve-Path (Join-Path $script:RepoRoot 'Templates')).Path
        $withPlaceholder = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $templatesRoot 'CISBaselines') -Filter '*.json' -File -Recurse) {
            # Both tools fill in %OrganizationId% before they look for placeholders.
            $json = (Get-Content -LiteralPath $file.FullName -Raw -Encoding utf8).Replace('%OrganizationId%', 'tenant', [System.StringComparison]::OrdinalIgnoreCase)
            if (@(Get-HydrationTemplatePlaceholder -PolicyContent ($json | ConvertFrom-Json)).Count -gt 0) {
                [System.IO.Path]::GetRelativePath($templatesRoot, $file.FullName).Replace('\', '/')
            }
        }
        $document = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json')

        $withPlaceholder | Should -Not -BeNullOrEmpty
        foreach ($tool in 'module', 'webapp') {
            $expectedSkips = @($document.entries | Where-Object {
                    $_.category -ceq 'cisBaselines' -and $_.phase -ceq 'create' -and $_.expect[$tool] -and
                    $_.expect[$tool].outcome -ceq 'skipped-other' -and $_.expect[$tool].messagePattern -ceq '^Requires customization: unfilled placeholder'
                } | ForEach-Object { $_.templatePath })

            Compare-Object -ReferenceObject @($withPlaceholder) -DifferenceObject $expectedSkips -CaseSensitive | Should -BeNullOrEmpty -Because "the $tool skips these templates"
        }
    }

    It 'Should accept empty lists' {
        $document = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json')
        $document.notComparable = @()
        $document.onlyIn = @()
        $document.entries = @()

        Get-ExpectedOutcomeProblem -Document $document | Should -BeNullOrEmpty
    }

    It 'Should report <Case>' -ForEach @(
        @{ Case = 'an unknown outcome'; Change = { param($d) $d.entries[0].expect.module.outcome = 'skipped' }; Problem = '*unknown outcome*' }
        @{ Case = 'a messagePattern that does not compile'; Change = { param($d) $d.entries[0].expect.module.messagePattern = '([' }; Problem = '*does not compile*' }
        @{ Case = 'an unknown matcher'; Change = { param($d) $d.entries[0].expect.module.code = '1267' }; Problem = "*unknown key 'code'*" }
        @{ Case = 'two entries for the same object'; Change = { param($d) $d.entries[1].name = $d.entries[0].name; $d.entries[1].Remove('templatePath') }; Problem = '*name the same object*' }
        @{ Case = 'a template path that does not exist'; Change = { param($d) $d.entries[0].templatePath = 'ConditionalAccess/Renamed.json' }; Problem = '*not in Templates/catalog.manifest.json*' }
        @{ Case = 'a template path in another case'; Change = { param($d) $d.onlyIn[0].templatePath = $d.onlyIn[0].templatePath.ToLowerInvariant() }; Problem = '*not in Templates/catalog.manifest.json*' }
        @{ Case = 'a Conditional Access name that is not the file name'; Change = { param($d) $d.entries[0].name = 'Block agents' }; Problem = '*template file name*' }
        @{ Case = 'a category that is not an import key'; Change = { param($d) $d.notComparable[0].category = 'MobileApps' }; Problem = '*not an import key*' }
        @{ Case = 'an entry without a phase'; Change = { param($d) $d.entries[0].Remove('phase') }; Problem = "*'phase' is missing*" }
        @{ Case = 'an expect that names no tool'; Change = { param($d) $d.entries[0].expect.Clear() }; Problem = '*names no tool*' }
    ) {
        $document = Read-SmokeJson -Path (Join-Path $script:RepoRoot 'smoke/expected-outcomes.json')
        & $Change $document

        (Get-ExpectedOutcomeProblem -Document $document) -join "`n" | Should -BeLike $Problem
    }
}

Describe 'Smoke outcome vocabulary' {
    It 'Should be the same in both schemas and in SmokeCommon.psm1' {
        $expectedSchemaOutcomes = @($script:ExpectedSchema['$defs'].expectation.properties.outcome.enum)
        $moduleOutcomes = InModuleScope SmokeCommon { @($script:SmokeOutcomes.Keys) }

        $expectedSchemaOutcomes | Should -Be $script:Outcomes
        $moduleOutcomes | Should -Be $script:Outcomes
    }
}
