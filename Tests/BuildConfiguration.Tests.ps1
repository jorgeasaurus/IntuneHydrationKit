#Requires -Modules Pester

Describe 'Build configuration' {
    BeforeAll {
        $script:RepoRoot = Join-Path $PSScriptRoot '..'
    }

    It 'Should package settings.schema.json with the built module' {
        $buildScript = Get-Content -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.build.ps1') -Raw

        $buildScript | Should -Match "'settings\.schema\.json'"
    }

    It 'Should package only the runtime logo from media/ so PSGallery uploads stay under the size limit' {
        $buildScript = Get-Content -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.build.ps1') -Raw

        $buildScript | Should -Match "'media/IHTLogoClearLight\.png'"
        $buildScript | Should -Not -Match "(?m)^\s*'media'\s*$"
    }

    It 'Should run the default build task when Task is omitted' {
        $bootstrapScript = Get-Content -Path (Join-Path $script:RepoRoot 'build.ps1') -Raw

        $bootstrapScript | Should -Match 'if \(-not \$Task\)'
        $bootstrapScript | Should -Match '\$Task = @\(''\.''\)'
    }

    It 'Should bootstrap CI without running the default build twice' {
        $workflow = Get-Content -Path (Join-Path $script:RepoRoot '.github/workflows/ci.yml') -Raw

        $workflow | Should -Match '\./build\.ps1 -NoBuild'
    }

    It 'Should fail Analyze on PSScriptAnalyzer errors and warnings outside the singular-noun allowlist' {
        $buildScript = Get-Content -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.build.ps1') -Raw

        $buildScript | Should -Match "allowedWarningRules"
        $buildScript | Should -Match "PSUseSingularNouns"
        $buildScript | Should -Match '\$blockingWarnings\.Count -gt 0'
        $buildScript | Should -Not -Match '%0A'
        $buildScript | Should -Match 'release_notes<<\$delimiter'
    }

    It 'Should keep CI contents write on the release job and pass tag values through env' {
        $workflow = Get-Content -Path (Join-Path $script:RepoRoot '.github/workflows/ci.yml') -Raw

        $workflow | Should -Match '(?ms)^permissions:\s+contents: read'
        $workflow | Should -Match '(?ms)release:.*?permissions:\s+contents: write'
        $workflow | Should -Match 'GITHUB_REF_NAME: \$\{\{ github\.ref_name \}\}'
        $workflow | Should -Match '\$env:GITHUB_REF_NAME'
        $workflow | Should -Match 'MODULE_VERSION: \$\{\{ steps\.module_info\.outputs\.version \}\}'
        $workflow | Should -Match '\$env:MODULE_VERSION'
        $workflow | Should -Not -Match "\`$tagVersion = '\$\{\{ github\.ref_name \}\}'"
        $workflow | Should -Not -Match "\`$version = '\$\{\{ steps\.module_info\.outputs\.version \}\}'"
    }

    It 'Should point module LicenseUri and IconUri at jorgeasaurus/IntuneHydrationKit' {
        $manifest = Import-PowerShellDataFile -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1')

        $manifest.PrivateData.PSData.LicenseUri | Should -Be 'https://github.com/jorgeasaurus/IntuneHydrationKit/blob/main/LICENSE'
        $manifest.PrivateData.PSData.ProjectUri | Should -Be 'https://intunehydrationkit.com'
        $manifest.PrivateData.PSData.IconUri | Should -Be 'https://raw.githubusercontent.com/jorgeasaurus/IntuneHydrationKit/main/media/IHTLogoClearLight.png'
    }

    It 'Should overlay every pinned OpenIntuneBaseline beta from releases.json' {
        $workflow = Get-Content -Path (Join-Path $script:RepoRoot '.github/workflows/openintunebaseline-parity.yml') -Raw

        $workflow | Should -Match 'openintunebaseline-releases\.committed\.json'
        $workflow | Should -Match 'jq -r --arg defaultBranch'
        $workflow | Should -Match 'Overlaying \$folder from pinned branch \$branch'
        $workflow | Should -Match 'beta_upstream_path/\$folder/PolicyManifest\.json'
        $workflow | Should -Match 'git checkout HEAD -- "\$manifest"'
        $workflow | Should -Not -Match 'sed -i'
        $workflow | Should -Not -Match 'UPSTREAM_MACOS_BRANCH'
        $workflow | Should -Not -Match 'UPSTREAM_MACOS_COMMIT'
    }

    It 'Should notify the web app when Templates/ changes on main' {
        $workflow = Get-Content -Path (Join-Path $script:RepoRoot '.github/workflows/notify-webapp.yml') -Raw

        $workflow | Should -Match "branches: \[main\]"
        $workflow | Should -Match "- 'Templates/\*\*'"
        # The web app workflow sync-templates.yml listens for this event type.
        $workflow | Should -Match 'module-templates-changed'
        $workflow | Should -Match 'jorgeasaurus/IntuneHydrationKit-WebApp'
    }

    It 'Should keep public function exports in sync' {
        $syncScript = Join-Path $script:RepoRoot 'scripts/Sync-PublicFunctionExports.ps1'

        $output = & pwsh -NoLogo -NoProfile -File $syncScript -CheckOnly 2>&1

        $output | Out-String | Should -Match 'already in sync'
        $LASTEXITCODE | Should -Be 0
    }

    It 'Should treat CRLF-normalized public function exports as in sync' {
        $fixtureRoot = Join-Path $TestDrive 'ExportSyncCrlf'
        $scriptDirectory = Join-Path $fixtureRoot 'scripts'
        $publicDirectory = Join-Path $fixtureRoot 'Public'
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

        New-Item -Path $scriptDirectory -ItemType Directory -Force | Out-Null
        New-Item -Path $publicDirectory -ItemType Directory -Force | Out-Null
        Copy-Item -Path (Join-Path $script:RepoRoot 'scripts/Sync-PublicFunctionExports.ps1') -Destination (Join-Path $scriptDirectory 'Sync-PublicFunctionExports.ps1')

        [System.IO.File]::WriteAllText(
            (Join-Path $publicDirectory 'Invoke-Example.ps1'),
            "function Invoke-Example {}`r`n",
            $utf8NoBom
        )

        $expectedExports = @(
            'Get-GraphErrorMessage'
            'Get-ObfuscatedTenantId'
            'Get-ResultSummary'
            'Invoke-Example'
            'New-HydrationResult'
            'Test-HydrationKitObject'
        ) | Sort-Object -Unique

        $newLine = "`r`n"
        $functionListText = ($expectedExports | ForEach-Object { "        '$_'" }) -join ",$newLine"
        $moduleFunctionListText = ($expectedExports | ForEach-Object { "    '$_'" }) -join ",$newLine"
        $manifestContent = @(
            '@{'
            '    FunctionsToExport = @('
            $functionListText
            '    )'
            ''
            '    # Cmdlets to export from this module'
            '    CmdletsToExport = @()'
            '}'
            ''
        ) -join $newLine
        $moduleContent = @(
            '$publicFunctions = @('
            $moduleFunctionListText
            ')'
            ''
            '# Export functions'
            ''
        ) -join $newLine

        [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'IntuneHydrationKit.psd1'), $manifestContent, $utf8NoBom)
        [System.IO.File]::WriteAllText((Join-Path $fixtureRoot 'IntuneHydrationKit.psm1'), $moduleContent, $utf8NoBom)

        $output = & pwsh -NoLogo -NoProfile -File (Join-Path $scriptDirectory 'Sync-PublicFunctionExports.ps1') -CheckOnly 2>&1

        $output | Out-String | Should -Match 'already in sync'
        $LASTEXITCODE | Should -Be 0
    }

    It 'Should preserve intentional helper exports in the sync script' {
        $syncScript = Get-Content -Path (Join-Path $script:RepoRoot 'scripts/Sync-PublicFunctionExports.ps1') -Raw

        $syncScript | Should -Match "'New-HydrationResult'"
        $syncScript | Should -Match "'Get-ResultSummary'"
        $syncScript | Should -Match "'Get-GraphErrorMessage'"
        $syncScript | Should -Match "'Test-HydrationKitObject'"
        $syncScript | Should -Match "'Get-ObfuscatedTenantId'"
    }
}
