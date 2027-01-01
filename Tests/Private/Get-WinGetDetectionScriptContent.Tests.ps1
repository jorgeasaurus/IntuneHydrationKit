#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-WinGetBootstrapScriptFragment.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-WinGetDetectionScriptContent.ps1
}

Describe 'Get-WinGetDetectionScriptContent' {
    It 'Should generate WinGet detection with exact ID matching and uninstall registry fallback' {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Adobe.Acrobat.Reader.64-bit' -DisplayName 'Adobe Acrobat Reader DC' -Publisher 'ADOBE INC.'

        $scriptContent | Should -Match ([regex]::Escape('$PackageIdentifier = ''Adobe.Acrobat.Reader.64-bit'''))
        $scriptContent | Should -Match ([regex]::Escape('$DisplayName = ''Adobe Acrobat Reader DC'''))
        $scriptContent | Should -Match ([regex]::Escape('$Publisher = ''ADOBE INC.'''))
        $scriptContent | Should -Match ([regex]::Escape('winget list --id "$PackageIdentifier" --exact --accept-source-agreements'))
        $scriptContent | Should -Not -Match ([regex]::Escape('--source winget'))
        $scriptContent | Should -Match 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\\*'
        $scriptContent | Should -Match 'HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\\*'
        $scriptContent | Should -Match 'Test-InstalledApplicationRegistry'
        $scriptContent | Should -Match ([regex]::Escape('Write-Output "$PackageIdentifier is installed"'))
        $scriptContent | Should -Match ([regex]::Escape('Write-Output "$PackageIdentifier is not installed"'))
        $scriptContent | Should -Not -Match 'Write-Host'

        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($scriptContent, [ref]$null, [ref]$parseErrors)
        $parseErrors | Should -BeNullOrEmpty
    }

    It 'Should keep bootstrap log messages out of the success stream' {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Contoso.App'
        $loggerDefinition = [regex]::Match($scriptContent, '(?ms)^function Write-WinGetDetectionLog \{.*?^\}')

        $loggerDefinition.Success | Should -BeTrue
        . ([scriptblock]::Create($loggerDefinition.Value))

        $successOutput = @(Write-WinGetDetectionLog -Message 'Bootstrapping WinGet for detection.')

        $successOutput | Should -BeNullOrEmpty
    }

    It 'Does not count WebView2 or other companion products as the target app in registry fallback' {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Microsoft.Edge' -DisplayName 'Microsoft Edge' -Publisher 'Microsoft Corporation'
        $helperDefinitions = [regex]::Match($scriptContent, '(?ms)^function Test-InstalledApplicationRegistry \{.*?^\}')
        $helperDefinitions.Success | Should -BeTrue

        $DisplayName = 'Microsoft Edge'
        $PackageIdentifier = 'Microsoft.Edge'
        $Publisher = 'Microsoft Corporation'
        $null = $DisplayName, $PackageIdentifier, $Publisher
        function Write-WinGetDetectionLog {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the generated detection log signature.')]
            param([string]$Message, [string]$Level = 'INFO')
        }
        . ([scriptblock]::Create($helperDefinitions.Value))

        # Only WebView2 Runtime and Edge Update present -> must NOT detect Edge
        Mock Get-ItemProperty {
            param($Path)
            if ($Path -like 'HKLM:\SOFTWARE\WOW6432Node\*') {
                return @(
                    [PSCustomObject]@{ DisplayName = 'Microsoft Edge WebView2 Runtime'; Publisher = 'Microsoft Corporation' }
                    [PSCustomObject]@{ DisplayName = 'Microsoft Edge Update'; Publisher = 'Microsoft Corporation' }
                    [PSCustomObject]@{ DisplayName = 'Microsoft Edge Beta'; Publisher = 'Microsoft Corporation' }
                )
            }
            return @()
        }

        Test-InstalledApplicationRegistry | Should -BeFalse

        # Actual Microsoft Edge present -> must detect Edge
        Mock Get-ItemProperty {
            param($Path)
            if ($Path -like 'HKLM:\SOFTWARE\WOW6432Node\*') {
                return @(
                    [PSCustomObject]@{ DisplayName = 'Microsoft Edge WebView2 Runtime'; Publisher = 'Microsoft Corporation' }
                    [PSCustomObject]@{ DisplayName = 'Microsoft Edge'; Publisher = 'Microsoft Corporation' }
                )
            }
            return @()
        }

        Test-InstalledApplicationRegistry | Should -BeTrue
    }

    It 'Rejects companion apps while accepting version, release, parenthetical, and architecture suffixes' -ForEach @(
        @{ DisplayName = 'GitHub Desktop'; Publisher = 'GitHub, Inc.'; Installed = 'GitHub Desktop Deployment Tool'; Expected = $false }
        @{ DisplayName = 'Microsoft Teams'; Publisher = 'Microsoft'; Installed = 'Microsoft Teams Meeting Add-in for Microsoft Office'; Expected = $false }
        @{ DisplayName = 'Claude'; Publisher = 'Anthropic'; Installed = 'Claude Code'; Expected = $false }
        @{ DisplayName = 'Visual Studio Code'; Publisher = 'Microsoft Corporation'; Installed = 'Visual Studio Code Insiders'; Expected = $false }
        @{ DisplayName = '7-Zip'; Publisher = 'Igor Pavlov'; Installed = '7-Zip 24.09 (x64)'; Expected = $true }
        @{ DisplayName = 'Everything'; Publisher = 'voidtools'; Installed = 'Everything (ARM64 portable)'; Expected = $true }
        @{ DisplayName = 'Mozilla Firefox'; Publisher = 'Mozilla'; Installed = 'Mozilla Firefox (AArch64 en-US)'; Expected = $true }
        @{ DisplayName = 'Notepad++'; Publisher = 'Notepad++'; Installed = 'Notepad++ (ARM 64-bit)'; Expected = $true }
        @{ DisplayName = 'PowerToys'; Publisher = 'Microsoft Corporation'; Installed = 'PowerToys (Preview) ARM64'; Expected = $true }
        @{ DisplayName = 'PuTTY'; Publisher = 'Simon Tatham'; Installed = 'PuTTY release 0.85 (64-bit Arm)'; Expected = $true }
        @{ DisplayName = 'TreeSize Free'; Publisher = 'JAM Software'; Installed = 'TreeSize Free V4.8.1'; Expected = $true }
        @{ DisplayName = 'Zoom Workplace'; Publisher = 'Zoom'; Installed = 'Zoom Workplace (ARM64)'; Expected = $true }
        @{ DisplayName = 'WinSCP'; Publisher = 'Martin Prikryl'; Installed = 'WinSCP 6.3.6'; Expected = $true }
        @{ DisplayName = 'Contoso App'; Publisher = 'Contoso'; Installed = 'Contoso App - x64'; Expected = $true }
        @{ DisplayName = 'Contoso App'; Publisher = 'Contoso'; Installed = 'Contoso App ARM64'; Expected = $true }
        @{ DisplayName = 'Microsoft Edge'; Publisher = 'Microsoft Corporation'; Installed = 'Microsoft Edge   '; Expected = $true }
    ) {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Test.Package' -DisplayName $DisplayName -Publisher $Publisher
        $helperDefinitions = [regex]::Match($scriptContent, '(?ms)^function Test-InstalledApplicationRegistry \{.*?^\}')
        $helperDefinitions.Success | Should -BeTrue

        $PackageIdentifier = 'Test.Package'
        $null = $PackageIdentifier
        function Write-WinGetDetectionLog {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the generated detection log signature.')]
            param([string]$Message, [string]$Level = 'INFO')
        }
        . ([scriptblock]::Create($helperDefinitions.Value))

        Mock Get-ItemProperty {
            param($Path)
            if ($Path -like 'HKLM:\SOFTWARE\Microsoft\*') {
                return @([PSCustomObject]@{ DisplayName = $Installed; Publisher = $Publisher })
            }
            return @()
        }

        Test-InstalledApplicationRegistry | Should -Be $Expected
    }

    It 'Matches <Installed> through the registry names of the bundled <Template> template: <Expected>' -ForEach @(
        @{ Template = 'git-for-windows'; Installed = 'Git'; Expected = $true }
        @{ Template = 'git-for-windows'; Installed = 'Git version 2.47.1'; Expected = $true }
        @{ Template = 'git-for-windows'; Installed = 'Git LFS version 3.5.1'; Expected = $false }
        @{ Template = 'visual-studio-code'; Installed = 'Microsoft Visual Studio Code'; Expected = $true }
        @{ Template = 'visual-studio-code'; Installed = 'Microsoft Visual Studio Code (User)'; Expected = $true }
        @{ Template = 'visual-studio-code'; Installed = 'Microsoft Visual Studio Code Insiders'; Expected = $false }
        @{ Template = 'power-bi-desktop'; Installed = 'Microsoft Power BI Desktop (x64)'; Expected = $true }
        @{ Template = 'power-bi-desktop'; Installed = 'Microsoft PowerBI Desktop (x64)'; Expected = $true }
    ) {
        $json = Get-Content -LiteralPath (Join-Path $PSScriptRoot "../../Templates/MobileApps/Windows/WinGet/Apps/$Template.json") -Raw -Encoding utf8 | ConvertFrom-Json
        $PackageIdentifier = $json.packageIdentifier
        $DisplayName = $json.displayName
        $Publisher = $json.publisher
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier $PackageIdentifier -DisplayName $DisplayName -Publisher $Publisher -RegistryDisplayNames $json.detection.registryDisplayNames
        . ([scriptblock]::Create([regex]::Match($scriptContent, '(?m)^\$RegistryDisplayNames = .*$').Value))
        function Write-WinGetDetectionLog {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the generated detection log signature.')]
            param([string]$Message, [string]$Level = 'INFO')
        }
        . ([scriptblock]::Create([regex]::Match($scriptContent, '(?ms)^function Test-InstalledApplicationRegistry \{.*?^\}').Value))
        Mock Get-ItemProperty {
            param($Path)
            if ($Path -like 'HKLM:\SOFTWARE\Microsoft\*') { return @([PSCustomObject]@{ DisplayName = $Installed; Publisher = $Publisher }) }
            return @()
        }

        Test-InstalledApplicationRegistry | Should -Be $Expected
    }

    It 'Requires whitespace token boundaries when matching winget list output' {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Microsoft.Edge' -DisplayName 'Microsoft Edge' -Publisher 'Microsoft Corporation'
        $scriptContent | Should -Match ([regex]::Escape('if ($LASTEXITCODE -eq 0 -and ($installed -match "(?:^|\s)$PackageIdentifierPattern(?:\s|$)"))'))

        $pattern = '(?:^|\s)' + [regex]::Escape('Microsoft.Edge') + '(?:\s|$)'
        ('Microsoft Edge WebView2 Runtime Microsoft.EdgeWebView2Runtime 130.0 winget' -match $pattern) | Should -BeFalse
        ('Microsoft Edge Microsoft.Edge 130.0 winget' -match $pattern) | Should -BeTrue
    }

    It 'Falls back to uninstall registry when Get-WinGetExecutablePath throws during bootstrap or lookup' {
        $scriptContent = Get-WinGetDetectionScriptContent -PackageIdentifier 'Microsoft.Edge' -DisplayName 'Microsoft Edge' -Publisher 'Microsoft Corporation'

        # Replace Get-WinGetExecutablePath with a failing stub and swap exit N for return N to execute in-process
        $stubbed = [regex]::Replace(
            $scriptContent,
            '(?ms)^function Get-WinGetExecutablePath \{.*?^\}',
            'function Get-WinGetExecutablePath { throw "Simulated offline bootstrap failure" }'
        )
        $stubbed = $stubbed -replace '\bexit 0\b', 'return 0' -replace '\bexit 1\b', 'return 1'

        # Registry HAS Microsoft Edge -> must detect cleanly (return 0) despite WinGet bootstrap failure
        Mock Get-ItemProperty {
            param($Path)
            if ($Path -like 'HKLM:\SOFTWARE\WOW6432Node\*') {
                return @([PSCustomObject]@{ DisplayName = 'Microsoft Edge'; Publisher = 'Microsoft Corporation' })
            }
            return @()
        }

        $presentOutput = @(& ([scriptblock]::Create($stubbed)))
        $presentOutput[-1] | Should -Be 0
        $presentOutput[0] | Should -Be 'Microsoft.Edge is installed'
        $presentOutput.Count | Should -Be 2

        # Registry does NOT have Microsoft Edge -> must report not installed (return 1) cleanly without throwing
        Mock Get-ItemProperty {
            return @()
        }

        $absentOutput = @(& ([scriptblock]::Create($stubbed)))
        $absentOutput[-1] | Should -Be 1
        $absentOutput[0] | Should -Be 'Microsoft.Edge is not installed'
        $absentOutput.Count | Should -Be 2
    }
}
