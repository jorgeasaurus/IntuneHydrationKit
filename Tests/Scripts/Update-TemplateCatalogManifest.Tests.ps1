#Requires -Modules Pester

Describe 'Update-TemplateCatalogManifest' {
    BeforeAll {
        $script:RepoRoot = Join-Path $PSScriptRoot '../..'
        $script:ScriptPath = Join-Path $script:RepoRoot 'scripts/Update-TemplateCatalogManifest.ps1'

        function New-CatalogFixture {
            param([string]$Name)

            $root = Join-Path $TestDrive $Name
            foreach ($relativePath in @(
                    'IntuneHydrationKit.psd1'
                    'Private/Configuration/Get-HydrationWorkloadCatalog.ps1'
                    'Private/Auth/Get-HydrationGraphScopes.ps1'
                    'Private/WinGet/Get-IntuneWin32UploadPolicy.ps1'
                )) {
                $destination = Join-Path $root $relativePath
                New-Item -Path (Split-Path $destination -Parent) -ItemType Directory -Force | Out-Null
                Copy-Item -Path (Join-Path $script:RepoRoot $relativePath) -Destination $destination
            }

            New-Item -Path (Join-Path $root 'Templates/Compliance') -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText(
                (Join-Path $root 'Templates/Compliance/Policy.json'),
                "{`n  `"displayName`": `"Policy`"`n}`n",
                [System.Text.UTF8Encoding]::new($false)
            )

            return $root
        }

        function Invoke-CatalogScript {
            param([string]$Root, [switch]$CheckOnly)

            $arguments = @('-NoLogo', '-NoProfile', '-File', $script:ScriptPath, '-RepoRoot', $Root)
            if ($CheckOnly) { $arguments += '-CheckOnly' }
            $output = & pwsh @arguments 2>&1 | Out-String
            return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
        }
    }

    It 'Should keep Templates/catalog.manifest.json in sync with Templates/ and the module version' {
        $result = Invoke-CatalogScript -Root $script:RepoRoot -CheckOnly

        $result.Output | Should -Match 'already in sync'
        $result.ExitCode | Should -Be 0
    }

    It 'Should list the module version, import keys, Graph scopes, and every template file' {
        $manifest = Get-Content -Path (Join-Path $script:RepoRoot 'Templates/catalog.manifest.json') -Raw | ConvertFrom-Json -AsHashtable
        $moduleVersion = (Import-PowerShellDataFile -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1')).ModuleVersion
        $templateFiles = Get-ChildItem -Path (Join-Path $script:RepoRoot 'Templates') -File -Recurse |
            Where-Object { $_.Directory.FullName -ne (Resolve-Path (Join-Path $script:RepoRoot 'Templates')).Path }

        $manifest.moduleVersion | Should -Be $moduleVersion
        $manifest.importKeys | Should -Contain 'cisBaselines'
        $manifest.graphScopes | Should -Contain 'DeviceManagementConfiguration.ReadWrite.All'
        . (Join-Path $script:RepoRoot 'Private/WinGet/Get-IntuneWin32UploadPolicy.ps1')
        $manifest.win32Upload | ConvertTo-Json -Compress | Should -BeExactly (Get-IntuneWin32UploadPolicy | ConvertTo-Json -Compress)
        ($manifest.categories.Values | ForEach-Object { $_.count } | Measure-Object -Sum).Sum | Should -Be $templateFiles.Count
        foreach ($category in $manifest.categories.Values) {
            $category.files.Count | Should -Be $category.count
        }
    }

    It 'Should publish sameUrlAuthRetryDelaysMs and neither retired key in win32Upload' {
        $manifest = Get-Content -Path (Join-Path $script:RepoRoot 'Templates/catalog.manifest.json') -Raw | ConvertFrom-Json -AsHashtable

        $manifest.win32Upload.sameUrlAuthRetryDelaysMs | Should -Be @(2000, 4000, 8000, 16000, 16000)
        $manifest.win32Upload.Keys | Should -Not -Contain 'sameUrlAuthRetries'
        $manifest.win32Upload.Keys | Should -Not -Contain 'sameUrlAuthRetryDelayMs'
    }

    It 'Should report a stale manifest and name the fix when a template changes' {
        $root = New-CatalogFixture -Name 'Stale'
        (Invoke-CatalogScript -Root $root).ExitCode | Should -Be 0
        (Invoke-CatalogScript -Root $root -CheckOnly).ExitCode | Should -Be 0

        [System.IO.File]::WriteAllText(
            (Join-Path $root 'Templates/Compliance/Policy.json'),
            "{`n  `"displayName`": `"Changed`"`n}`n",
            [System.Text.UTF8Encoding]::new($false)
        )
        $result = Invoke-CatalogScript -Root $root -CheckOnly

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Run scripts/Update-TemplateCatalogManifest\.ps1'
    }

    It 'Should report a stale manifest when a template is added' {
        $root = New-CatalogFixture -Name 'Added'
        (Invoke-CatalogScript -Root $root).ExitCode | Should -Be 0

        Set-Content -Path (Join-Path $root 'Templates/Compliance/New.json') -Value '{}'

        (Invoke-CatalogScript -Root $root -CheckOnly).ExitCode | Should -Be 1
    }

    It 'Should list files whose paths differ only by case as separate entries' -Skip:(-not $IsLinux) {
        $root = New-CatalogFixture -Name 'Case'
        Set-Content -Path (Join-Path $root 'Templates/Compliance/policy.json') -Value '{}'
        (Invoke-CatalogScript -Root $root).ExitCode | Should -Be 0

        $manifest = Get-Content -Path (Join-Path $root 'Templates/catalog.manifest.json') -Raw | ConvertFrom-Json -AsHashtable
        $manifest.categories.Compliance.count | Should -Be 2
    }

    It 'Should give the same hash for UTF-16 and CRLF copies of a template' {
        $root = New-CatalogFixture -Name 'Encoding'
        (Invoke-CatalogScript -Root $root).ExitCode | Should -Be 0

        [System.IO.File]::WriteAllText(
            (Join-Path $root 'Templates/Compliance/Policy.json'),
            "{`r`n  `"displayName`": `"Policy`"`r`n}`r`n",
            [System.Text.UnicodeEncoding]::new($false, $true)
        )

        (Invoke-CatalogScript -Root $root -CheckOnly).ExitCode | Should -Be 0
    }

    It 'Should give the same hash for CRLF and LF copies of bundled PowerShell scripts' {
        $root = New-CatalogFixture -Name 'ScriptLineEndings'
        $remDir = Join-Path $root 'Templates/Remediations/Windows-Sample'
        New-Item -Path $remDir -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $remDir 'detect.ps1'), "Write-Output 'ok'`nexit 0`n", [System.Text.UTF8Encoding]::new($false))
        (Invoke-CatalogScript -Root $root).ExitCode | Should -Be 0

        [System.IO.File]::WriteAllText((Join-Path $remDir 'detect.ps1'), "Write-Output 'ok'`r`nexit 0`r`n", [System.Text.UTF8Encoding]::new($false))

        (Invoke-CatalogScript -Root $root -CheckOnly).ExitCode | Should -Be 0
    }
}
