#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../scripts/smoke/SmokeCommon.psm1') -Force
}

Describe 'Get-SmokeTag' {
    It 'Should trim <Prefix> to <Tag>' -ForEach @(
        @{ Prefix = '[smokeps] '; Tag = '[smokeps]' }
        @{ Prefix = '[smokeweb] '; Tag = '[smokeweb]' }
        @{ Prefix = '[smokeps]'; Tag = '[smokeps]' }
        @{ Prefix = '[smoke-ps] '; Tag = '[smoke-ps]' }
    ) {
        Get-SmokeTag -Prefix $Prefix | Should -BeExactly $Tag
    }

    It "Should refuse '<Prefix>' so that no smoke script can match other objects" -ForEach @(
        @{ Prefix = '[IHD] ' }
        @{ Prefix = '' }
        @{ Prefix = '   ' }
        @{ Prefix = 'smokeps' }
        @{ Prefix = '[smoke-] ' }
        @{ Prefix = '[smoke] ' }
        @{ Prefix = '[smokeps-] ' }
        @{ Prefix = '[smokeps] [IHD]' }
    ) {
        { Get-SmokeTag -Prefix $Prefix } | Should -Throw '*is not a smoke prefix*'
    }
}

Describe 'Test-SmokeName' {
    It "Should treat '<Name>' as smoke-named for [smokeps]" -ForEach @(
        @{ Name = '[smokeps] Block legacy authentication' }
        @{ Name = '7-Zip - [smokeps]' }
        @{ Name = '[SMOKEPS] Block legacy authentication' }
        @{ Name = '7-Zip - [SmokePS]' }
    ) {
        Test-SmokeName -Name $Name -Tag '[smokeps]' | Should -BeTrue
    }

    It "Should not treat '<Name>' as smoke-named for [smokeps]" -ForEach @(
        @{ Name = '[smokeps]Block legacy authentication' }
        @{ Name = 'Block legacy authentication [smokeps]' }
        @{ Name = '[IHD] [smokeps] Block legacy authentication' }
        @{ Name = '[IHD] Block legacy authentication' }
        @{ Name = '7-Zip - [IHD]' }
        @{ Name = '[smokepsx] Block legacy authentication' }
        @{ Name = '[smoke-ps] Block legacy authentication' }
        @{ Name = '[smokeweb] Block legacy authentication' }
        @{ Name = 'Block legacy authentication' }
        @{ Name = '' }
        @{ Name = $null }
    ) {
        Test-SmokeName -Name $Name -Tag '[smokeps]' | Should -BeFalse
    }

    It 'Should accept the prefix in place of the tag' {
        Test-SmokeName -Name '[smokeps] Block legacy authentication' -Tag '[smokeps] ' | Should -BeTrue
    }

    It 'Should refuse the production tag' {
        { Test-SmokeName -Name '[IHD] Block legacy authentication' -Tag '[IHD]' } | Should -Throw '*is not a smoke prefix*'
    }
}

Describe 'Remove-SmokeTag' {
    It "Should turn '<Name>' into '<Expected>'" -ForEach @(
        @{ Name = '[smokeps] Block legacy authentication'; Expected = 'Block legacy authentication' }
        @{ Name = '7-Zip - [smokeps]'; Expected = '7-Zip' }
        @{ Name = '[SMOKEPS] Block legacy authentication'; Expected = 'Block legacy authentication' }
        @{ Name = 'Block legacy authentication'; Expected = 'Block legacy authentication' }
        @{ Name = '[smokeweb] Block legacy authentication'; Expected = '[smokeweb] Block legacy authentication' }
        @{ Name = '[IHD] Block legacy authentication'; Expected = '[IHD] Block legacy authentication' }
    ) {
        Remove-SmokeTag -Name $Name -Tag '[smokeps] ' | Should -BeExactly $Expected
    }

    It 'Should refuse the production tag' {
        { Remove-SmokeTag -Name '[IHD] Block legacy authentication' -Tag '[IHD] ' } | Should -Throw '*is not a smoke prefix*'
    }
}

Describe 'Get-SmokeJoinKey' {
    It 'Should ignore case, extra whitespace and backslashes' {
        $key = Get-SmokeJoinKey -Category 'conditionalAccess' -TemplatePath 'ConditionalAccess/Block legacy authentication.json' -Name 'Block legacy authentication'
        $variant = Get-SmokeJoinKey -Category ' ConditionalAccess ' -TemplatePath 'conditionalaccess\Block  legacy authentication.json' -Name 'BLOCK legacy   authentication'

        $variant | Should -BeExactly $key
        $key | Should -BeExactly 'conditionalaccess|conditionalaccess/block legacy authentication.json|block legacy authentication'
    }

    It 'Should use the category and name form without a template path' {
        Get-SmokeJoinKey -Category 'deviceFilters' -TemplatePath $null -Name 'Windows 11' | Should -BeExactly 'devicefilters||windows 11'
        Get-SmokeJoinKey -Category 'deviceFilters' -Name 'Windows 11' | Should -BeExactly 'devicefilters||windows 11'
    }

    It 'Should keep items from different template files apart' {
        $first = Get-SmokeJoinKey -Category 'cisBaselines' -TemplatePath 'CISBaselines/A/Policy.json' -Name 'Policy'
        $second = Get-SmokeJoinKey -Category 'cisBaselines' -TemplatePath 'CISBaselines/B/Policy.json' -Name 'Policy'

        $first | Should -Not -Be $second
    }
}

Describe 'Get-SmokeSubCode' {
    It "Should return '<Expected>' for '<Message>'" -ForEach @(
        @{ Message = '1267: Cannot create or update Conditional Access policies that target agents.'; Expected = '1267' }
        @{ Message = ' 1101 : The tenant is not authorized.'; Expected = '1101' }
        # Single-request failures: Get-GraphErrorMessage writes 'HTTP <status> - <label> - <Graph message>'.
        @{ Message = 'HTTP 400 - Invalid request - 1267: Cannot create or update Conditional Access policies that target agents.'; Expected = '1267' }
        @{ Message = 'HTTP 400 - invalidRequest - 1342: retired.'; Expected = '1342' }
        @{ Message = 'HTTP 400 -  - 1267: Cannot create.'; Expected = '1267' }
        @{ Message = 'HTTP 400 - 1267: Cannot create.'; Expected = '1267' }
        # Without a status, Get-GraphErrorMessage leaves out the HTTP prefix and keeps the label.
        @{ Message = 'Invalid request - 1267: Cannot create'; Expected = '1267' }
        @{ Message = 'invalidRequest - 1342: retired.'; Expected = '1342' }
        @{ Message = ' - 1267: Cannot create.'; Expected = '1267' }
        # The code is read for any status; graphStatus holds the status.
        @{ Message = 'HTTP 500 - UnknownError - 1101: The tenant must be explicitly authorized to use the private preview feature: X.'; Expected = '1101' }
        @{ Message = 'HTTP 403 - Authorization_RequestDenied - 1267: Cannot create.'; Expected = '1267' }
        # A Forbidden error code replaces the Graph message, so the code is gone.
        @{ Message = 'HTTP 403 - Access denied - check permissions'; Expected = $null }
        @{ Message = 'HTTP 400 - Invalid request - check template format'; Expected = $null }
        @{ Message = 'HTTP 429'; Expected = $null }
        @{ Message = 'HTTP 400 - Invalid request - 112670: Cannot create'; Expected = $null }
        @{ Message = '112670: Cannot create'; Expected = $null }
        @{ Message = 'HTTP 400 - Invalid request - 1267 Cannot create'; Expected = $null }
        @{ Message = 'HTTP 400 - Invalid request - Policy 1267: Cannot create'; Expected = $null }
        @{ Message = 'Error 1267: Cannot create'; Expected = $null }
        @{ Message = 'http 400 - invalidRequest - 1267: Cannot create'; Expected = $null }
        @{ Message = '12: Too short'; Expected = $null }
        @{ Message = 'Invalid request'; Expected = $null }
        @{ Message = ''; Expected = $null }
        @{ Message = $null; Expected = $null }
        # Skip reasons that replace the Graph message keep its code, as in the web app (knownSubCode).
        @{ Message = 'Requires a Microsoft Agent 365 or Microsoft 365 E7 license'; Expected = '1267' }
        @{ Message = "Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"; Expected = '1342' }
        @{ Message = 'Requires tenant authorization for Microsoft Graph private preview feature: AccountRecovery'; Expected = '1101' }
        # The web app matches the private preview reason by its start, with any feature name.
        @{ Message = 'Requires tenant authorization for Microsoft Graph private preview feature: X'; Expected = '1101' }
        # The module's own pre-flight skip has no Graph code.
        @{ Message = 'Requires private preview: identityVerification'; Expected = $null }
        @{ Message = 'requires tenant authorization for microsoft graph private preview feature: X'; Expected = $null }
        @{ Message = 'Requires Premium P2 license'; Expected = $null }
    ) {
        Get-SmokeSubCode -Message $Message | Should -Be $Expected
    }
}

Describe 'Write-SmokeJson and Read-SmokeJson' {
    It 'Should write UTF-8 without BOM and LF line endings, create the folder, and read back the same data' {
        $path = Join-Path $TestDrive 'new-folder/out.json'
        $data = [ordered]@{
            name   = 'Caf' + [char]0xE9
            single = @([ordered]@{ id = 1 })
            empty  = @()
            none   = $null
        }

        Write-SmokeJson -InputObject $data -Path $path
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $text = [System.IO.File]::ReadAllText($path)
        $read = Read-SmokeJson -Path $path

        $bytes[0] | Should -Be ([byte][char]'{')
        $text | Should -Not -Match "`r"
        $text | Should -Match '\}\n$'
        $read.name | Should -BeExactly $data.name
        , $read.single | Should -BeOfType [array]
        $read.single[0].id | Should -Be 1
        $read.empty.Count | Should -Be 0
        $read.none | Should -BeNullOrEmpty
    }

    It 'Should name the file when it is missing or not JSON' {
        $broken = Join-Path $TestDrive 'broken.json'
        Set-Content -Path $broken -Value '{ not json'

        { Read-SmokeJson -Path (Join-Path $TestDrive 'missing.json') } | Should -Throw '*missing.json*'
        { Read-SmokeJson -Path $broken } | Should -Throw '*broken.json*'
    }
}

Describe 'Read-SmokeResult' {
    BeforeAll {
        $script:SchemaPath = Join-Path $PSScriptRoot '../../smoke/smoke-results.schema.json'
        $script:Outcomes = (Read-SmokeJson -Path $script:SchemaPath)['$defs'].item.properties.outcome.enum

        function New-ResultFile {
            param([string]$Name, [hashtable]$Change = @{}, [object[]]$Items)

            $data = [ordered]@{
                schema = 'smoke-results.v1'; tool = 'module'; toolVersion = '1.4.3'; toolSha = $null; catalogSha = $null
                slice = 'core'; phase = 'create'; mode = 'offline'; prefix = '[smokeps] '; aborted = $false; abortMessage = $null
                items = @($Items)
            }
            foreach ($key in $Change.Keys) { $data[$key] = $Change[$key] }
            $path = Join-Path $TestDrive "$Name.json"
            Write-SmokeJson -InputObject $data -Path $path
            return $path
        }
    }

    It 'Should accept every outcome of smoke-results.schema.json' {
        $items = foreach ($outcome in $script:Outcomes) {
            [ordered]@{ category = 'conditionalAccess'; templatePath = $null; name = "Policy $outcome"; outcome = $outcome }
        }

        $results = Read-SmokeResult -Path (New-ResultFile -Name 'all-outcomes' -Items $items)

        @($results.items).Count | Should -Be $script:Outcomes.Count
    }

    It 'Should accept a file with no items' {
        $results = Read-SmokeResult -Path (New-ResultFile -Name 'no-items' -Items @())

        @($results.items).Count | Should -Be 0
    }

    It 'Should refuse <Case>' -ForEach @(
        @{ Case = 'an unknown outcome'; Change = @{}; Outcome = 'skipped' }
        @{ Case = 'another schema'; Change = @{ schema = 'smoke-results.v2' }; Outcome = 'created' }
        @{ Case = 'an unknown tool'; Change = @{ tool = 'cli' }; Outcome = 'created' }
        @{ Case = 'a tool in the wrong case'; Change = @{ tool = 'Module' }; Outcome = 'created' }
        @{ Case = 'an unknown phase'; Change = @{ phase = 'cleanup' }; Outcome = 'created' }
        @{ Case = 'a missing aborted flag'; Change = @{ aborted = $null }; Outcome = 'created' }
    ) {
        $item = [ordered]@{ category = 'conditionalAccess'; templatePath = $null; name = 'Policy'; outcome = $Outcome }
        $path = New-ResultFile -Name 'invalid' -Change $Change -Items @($item)

        { Read-SmokeResult -Path $path } | Should -Throw '*invalid.json*'
    }
}

Describe 'Find-SmokeEntry' {
    BeforeAll {
        $script:Entries = @(
            [ordered]@{ category = 'cisBaselines'; name = 'Policy'; templatePath = 'CISBaselines/A/Policy.json'; reason = 'A' }
            [ordered]@{ category = 'cisBaselines'; name = 'Policy'; templatePath = 'CISBaselines/B/Policy.json'; reason = 'B' }
            [ordered]@{ category = 'conditionalAccess'; name = 'Block legacy authentication'; reason = 'no path' }
        )
    }

    It 'Should use the template path when both sides have one' {
        $item = @{ category = 'cisBaselines'; name = 'policy'; templatePath = 'cisbaselines\B\Policy.json' }

        (Find-SmokeEntry -Entry $script:Entries -Item $item).reason | Should -Be 'B'
    }

    It 'Should match on category and name when either side has no template path' {
        $withPath = @{ category = 'conditionalAccess'; name = 'Block legacy authentication'; templatePath = 'ConditionalAccess/Block legacy authentication.json' }
        $withoutPath = @{ category = 'cisBaselines'; name = 'Policy'; templatePath = $null }

        (Find-SmokeEntry -Entry $script:Entries -Item $withPath).reason | Should -Be 'no path'
        (Find-SmokeEntry -Entry $script:Entries -Item $withoutPath).reason | Should -Be 'A'
    }

    It 'Should return nothing for another template file, category or name' {
        Find-SmokeEntry -Entry $script:Entries -Item @{ category = 'cisBaselines'; name = 'Policy'; templatePath = 'CISBaselines/C/Policy.json' } | Should -BeNullOrEmpty
        Find-SmokeEntry -Entry $script:Entries -Item @{ category = 'deviceFilters'; name = 'Policy'; templatePath = $null } | Should -BeNullOrEmpty
        Find-SmokeEntry -Entry @() -Item @{ category = 'deviceFilters'; name = 'Policy'; templatePath = $null } | Should -BeNullOrEmpty
    }
}

Describe 'Test-SmokeExpectation' {
    It 'Should return <Expected> for <Case>' -ForEach @(
        @{ Case = 'the same outcome'; Expectation = @{ outcome = 'failed' }; Item = @{ outcome = 'failed' }; Expected = $true }
        @{ Case = 'another outcome'; Expectation = @{ outcome = 'failed' }; Item = @{ outcome = 'skipped-gated' }; Expected = $false }
        @{ Case = 'the same subCode'; Expectation = @{ outcome = 'failed'; subCode = '1267' }; Item = @{ outcome = 'failed'; subCode = '1267'; message = 'other text' }; Expected = $true }
        @{ Case = 'another subCode'; Expectation = @{ outcome = 'failed'; subCode = '1267' }; Item = @{ outcome = 'failed'; subCode = '1101'; message = '1267 in the text' }; Expected = $false }
        @{ Case = 'no subCode and the code in the message'; Expectation = @{ outcome = 'failed'; subCode = '1267' }; Item = @{ outcome = 'failed'; message = 'Invalid request - 1267: Cannot create' }; Expected = $true }
        @{ Case = 'no subCode and the code inside a longer number'; Expectation = @{ outcome = 'failed'; subCode = '1267' }; Item = @{ outcome = 'failed'; message = 'Error 112670' }; Expected = $false }
        @{ Case = 'a graphCode in another case'; Expectation = @{ outcome = 'failed'; graphCode = 'BadRequest' }; Item = @{ outcome = 'failed'; graphCode = 'badrequest' }; Expected = $true }
        @{ Case = 'no graphCode'; Expectation = @{ outcome = 'failed'; graphCode = 'BadRequest' }; Item = @{ outcome = 'failed' }; Expected = $false }
        @{ Case = 'a matching messagePattern'; Expectation = @{ outcome = 'skipped-gated'; messagePattern = 'premium\s+p2' }; Item = @{ outcome = 'skipped-gated'; message = 'Requires Premium P2 license' }; Expected = $true }
        @{ Case = 'one matcher of three failing'; Expectation = @{ outcome = 'failed'; subCode = '1267'; graphCode = 'BadRequest'; messagePattern = 'agents' }; Item = @{ outcome = 'failed'; subCode = '1267'; graphCode = 'Forbidden'; message = 'target agents' }; Expected = $false }
    ) {
        Test-SmokeExpectation -Expectation $Expectation -Item $Item | Should -Be $Expected
    }
}
