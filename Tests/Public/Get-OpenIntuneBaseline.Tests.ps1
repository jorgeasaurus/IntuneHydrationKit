#Requires -Modules Pester

BeforeAll {
    # Import the module
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    # Get reference to the module
    $script:TestModule = Get-Module -Name IntuneHydrationKit

    if (-not $script:TestModule) {
        throw "Failed to import IntuneHydrationKit module"
    }

    function script:New-TestBaselineZip {
        param(
            [Parameter(Mandatory)]
            [string]$WorkRoot,

            [Parameter()]
            [string]$TopFolderName = 'OpenIntuneBaseline-main',

            [Parameter()]
            [string]$RelativeFilePath = 'WINDOWS/SettingsCatalog/sample-policy.json',

            [Parameter()]
            [string]$FileContent = '{"name":"Sample Policy"}'
        )

        $srcRoot = Join-Path -Path $WorkRoot -ChildPath ("zip-src-" + [guid]::NewGuid().ToString('N'))
        $targetFile = Join-Path -Path (Join-Path -Path $srcRoot -ChildPath $TopFolderName) -ChildPath $RelativeFilePath
        $targetDir = Split-Path -Path $targetFile -Parent
        [System.IO.Directory]::CreateDirectory($targetDir) | Out-Null
        [System.IO.File]::WriteAllText($targetFile, $FileContent)

        $zipFile = Join-Path -Path $WorkRoot -ChildPath ("fixture-" + [guid]::NewGuid().ToString('N') + '.zip')
        Compress-Archive -Path (Join-Path -Path $srcRoot -ChildPath $TopFolderName) -DestinationPath $zipFile -Force
        Remove-Item -LiteralPath $srcRoot -Recurse -Force

        return $zipFile
    }
}

Describe 'Get-OpenIntuneBaseline' {
    Context 'Parameter Validation' {
        It 'Should have RepoUrl parameter with default value' {
            $command = Get-Command Get-OpenIntuneBaseline
            $repoUrlParam = $command.Parameters['RepoUrl']

            $repoUrlParam | Should -Not -BeNullOrEmpty
            $repoUrlParam.ParameterType | Should -Be ([string])
        }

        It 'Should have Branch parameter with default value' {
            $command = Get-Command Get-OpenIntuneBaseline
            $branchParam = $command.Parameters['Branch']

            $branchParam | Should -Not -BeNullOrEmpty
            $branchParam.ParameterType | Should -Be ([string])
        }

        It 'Should have DestinationPath parameter' {
            $command = Get-Command Get-OpenIntuneBaseline
            $destParam = $command.Parameters['DestinationPath']

            $destParam | Should -Not -BeNullOrEmpty
            $destParam.ParameterType | Should -Be ([string])
        }

        It 'Should have Force switch parameter' {
            $command = Get-Command Get-OpenIntuneBaseline
            $forceParam = $command.Parameters['Force']

            $forceParam | Should -Not -BeNullOrEmpty
            $forceParam.ParameterType | Should -Be ([switch])
        }

        It 'Should not require any mandatory parameters' {
            $command = Get-Command Get-OpenIntuneBaseline
            $mandatoryParams = $command.Parameters.Values | Where-Object {
                $_.Attributes | Where-Object {
                    $_ -is [System.Management.Automation.ParameterAttribute] -and $_.Mandatory
                }
            }

            $mandatoryParams | Should -BeNullOrEmpty
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Get-OpenIntuneBaseline
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }
    }

    Context 'Default Values' {
        It 'Should default RepoUrl to OpenIntuneBaseline GitHub repo' {
            $functionDef = (Get-Command Get-OpenIntuneBaseline).ScriptBlock.ToString()
            $functionDef | Should -Match 'https://github.com/jorgeasaurus/OpenIntuneBaseline'
        }

        It 'Should default Branch to main' {
            $functionDef = (Get-Command Get-OpenIntuneBaseline).ScriptBlock.ToString()
            $functionDef | Should -Match '\$Branch\s*=\s*[''"]main[''"]'
        }
    }

    Context 'URL Construction' {
        BeforeAll {
            Mock Invoke-WebRequest { } -ModuleName IntuneHydrationKit
            Mock Expand-Archive { } -ModuleName IntuneHydrationKit
            Mock Get-ChildItem { } -ModuleName IntuneHydrationKit
            Mock Remove-Item { } -ModuleName IntuneHydrationKit
            Mock Move-Item { } -ModuleName IntuneHydrationKit
            Mock Test-Path { $false } -ModuleName IntuneHydrationKit
        }

        It 'Should construct correct zip URL for default repo and branch' {
            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-UrlDefault-$(Get-Random)"

            Get-OpenIntuneBaseline -DestinationPath $testPath

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Uri -eq 'https://github.com/jorgeasaurus/OpenIntuneBaseline/archive/refs/heads/main.zip'
            }
        }

        It 'Should construct correct zip URL for custom branch' {
            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-UrlBranch-$(Get-Random)"

            Get-OpenIntuneBaseline -DestinationPath $testPath -Branch 'develop'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Uri -eq 'https://github.com/jorgeasaurus/OpenIntuneBaseline/archive/refs/heads/develop.zip'
            }
        }

        It 'Should sanitize slash-containing branch names when naming the temp zip file' {
            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-UrlSlashBranch-$(Get-Random)"

            Get-OpenIntuneBaseline -DestinationPath $testPath -Branch 'feature/my-branch'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Uri -eq 'https://github.com/jorgeasaurus/OpenIntuneBaseline/archive/refs/heads/feature/my-branch.zip' -and
                [System.IO.Path]::GetFileName($OutFile) -like 'OpenIntuneBaseline-feature_my-branch-*.zip'
            }
        }

        It 'Should construct correct zip URL for custom repo' {
            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-UrlRepo-$(Get-Random)"

            Get-OpenIntuneBaseline -DestinationPath $testPath -RepoUrl 'https://github.com/custom/repo'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Uri -eq 'https://github.com/custom/repo/archive/refs/heads/main.zip'
            }
        }
    }

    Context 'Existing Destination Protection' {
        BeforeEach {
            $script:FixtureZip = New-TestBaselineZip -WorkRoot $TestDrive
            Mock Invoke-WebRequest {
                Copy-Item -LiteralPath $script:FixtureZip -Destination $OutFile -Force
            } -ModuleName IntuneHydrationKit
        }

        It 'Should refuse to wipe an existing non-empty directory without -Force' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'existing-nonempty'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'important user data')

            { Get-OpenIntuneBaseline -DestinationPath $destPath } |
                Should -Throw -ExpectedMessage '*already exists and is not empty*Specify -Force*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            [System.IO.File]::Exists($existingFile) | Should -BeTrue
            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'important user data'
        }

        It 'Should treat a directory with only hidden files as non-empty and refuse without -Force' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'existing-hidden'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $hiddenFile = Join-Path -Path $destPath -ChildPath '.env'
            [System.IO.File]::WriteAllText($hiddenFile, 'SECRET=1')
            if ($IsWindows) {
                [System.IO.File]::SetAttributes($hiddenFile, [System.IO.FileAttributes]::Hidden)
            }

            { Get-OpenIntuneBaseline -DestinationPath $destPath } |
                Should -Throw -ExpectedMessage '*already exists and is not empty*Specify -Force*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            [System.IO.File]::Exists($hiddenFile) | Should -BeTrue
        }

        It 'Should refuse to overwrite an existing file without -Force' {
            $destFile = Join-Path -Path $TestDrive -ChildPath 'existing-file.txt'
            [System.IO.File]::WriteAllText($destFile, 'do not delete')

            { Get-OpenIntuneBaseline -DestinationPath $destFile } |
                Should -Throw -ExpectedMessage '*already exists as a file*Specify -Force*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            [System.IO.File]::ReadAllText($destFile) | Should -Be 'do not delete'
        }

        It 'Should populate an existing empty directory without requiring -Force' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'existing-empty'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null

            $result = Get-OpenIntuneBaseline -DestinationPath $destPath

            $result | Should -Be $destPath
            $extractedPolicy = Join-Path -Path $destPath -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json'
            [System.IO.File]::Exists($extractedPolicy) | Should -BeTrue
        }

        It 'Should clean up a partially placed child when populating an existing empty directory fails' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'existing-empty-rollback'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null

            Mock Move-HydrationDirectory {
                # Create a partial child directory before failing to mimic a mid-copy failure
                [System.IO.Directory]::CreateDirectory($DestinationPath) | Out-Null
                [System.IO.File]::WriteAllText((Join-Path -Path $DestinationPath -ChildPath 'partial.json'), '{}')
                throw [System.IO.IOException]::new('Simulated failure while placing child')
            } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath } |
                Should -Throw -ExpectedMessage '*Simulated failure while placing child*'

            @(Get-ChildItem -LiteralPath $destPath -Force) | Should -BeNullOrEmpty
        }

        It 'Should overwrite an existing non-empty directory when -Force is specified' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'overwrite-nonempty'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $oldFile = Join-Path -Path $destPath -ChildPath 'stale.txt'
            [System.IO.File]::WriteAllText($oldFile, 'old content')

            $result = Get-OpenIntuneBaseline -DestinationPath $destPath -Force

            $result | Should -Be $destPath
            [System.IO.File]::Exists($oldFile) | Should -BeFalse
            $extractedPolicy = Join-Path -Path $destPath -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json'
            [System.IO.File]::Exists($extractedPolicy) | Should -BeTrue
        }

        It 'Should overwrite an existing file when -Force is specified' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'overwrite-file'
            [System.IO.File]::WriteAllText($destPath, 'old file')

            $result = Get-OpenIntuneBaseline -DestinationPath $destPath -Force

            $result | Should -Be $destPath
            Test-Path -LiteralPath $destPath -PathType Container | Should -BeTrue
            $extractedPolicy = Join-Path -Path $destPath -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json'
            [System.IO.File]::Exists($extractedPolicy) | Should -BeTrue
        }

        It 'Should preserve an existing directory when -Force is specified but download fails' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'preserve-on-download-fail'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'survives download failure')

            Mock Invoke-WebRequest { throw 'Network timeout' } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath -Force } |
                Should -Throw -ExpectedMessage '*Network timeout*'

            [System.IO.File]::Exists($existingFile) | Should -BeTrue
            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'survives download failure'
        }

        It 'Should preserve an existing directory when -Force is specified but extraction fails' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'preserve-on-extract-fail'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'survives extract failure')

            Mock Expand-Archive { throw 'Corrupt archive' } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath -Force } |
                Should -Throw -ExpectedMessage '*Corrupt archive*'

            [System.IO.File]::Exists($existingFile) | Should -BeTrue
            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'survives extract failure'
        }

        It 'Should preserve an existing directory when -Force is specified but the archive has no files' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'preserve-on-empty-archive'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'survives empty archive')
            Mock Expand-Archive { [System.IO.Directory]::CreateDirectory((Join-Path $DestinationPath 'OpenIntuneBaseline-main')) | Out-Null } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath -Force } | Should -Throw -ExpectedMessage '*contains no files*'

            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'survives empty archive'
        }

        It 'Should put the previous content back when the run is stopped during placement' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'restore-on-stop'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'survives stop')
            # PowerShell.Stop() ends the pipeline as Ctrl+C does: catch blocks are skipped, finally blocks run.
            $marker = Join-Path -Path $TestDrive -ChildPath 'placement-started'
            $shell = [powershell]::Create()
            try {
                $null = $shell.AddScript({
                        param($Manifest, $Zip, $Destination, $Marker)
                        Import-Module $Manifest -Force
                        & (Get-Module IntuneHydrationKit) {
                            param($Zip, $Marker)
                            $script:StopTestZip = $Zip
                            $script:StopTestMarker = $Marker
                            function script:Invoke-WebRequest {
                                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the Invoke-WebRequest signature.')]
                                param($Uri, $OutFile)
                                Copy-Item -LiteralPath $script:StopTestZip -Destination $OutFile
                            }
                            function script:Move-HydrationDirectory {
                                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the Move-HydrationDirectory signature.')]
                                param($SourcePath, $DestinationPath)
                                $null = New-Item -Path $DestinationPath -ItemType Directory
                                Set-Content -LiteralPath $script:StopTestMarker -Value 'started'
                                Start-Sleep -Seconds 60
                            }
                        } $Zip $Marker
                        Get-OpenIntuneBaseline -DestinationPath $Destination -Force
                    }).AddArgument((Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1')).AddArgument($script:FixtureZip).AddArgument($destPath).AddArgument($marker)
                $run = $shell.BeginInvoke()
                $deadline = [datetime]::UtcNow.AddSeconds(30)
                while (-not (Test-Path -LiteralPath $marker) -and -not $run.IsCompleted -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
                Test-Path -LiteralPath $marker | Should -BeTrue
                Test-Path -LiteralPath $existingFile | Should -BeFalse
                $shell.Stop()
            } finally {
                $shell.Dispose()
            }

            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'survives stop'
            @(Get-ChildItem -LiteralPath $TestDrive -Filter '.oib-backup-*' -Force) | Should -BeNullOrEmpty
        }

        It 'Should restore the previous destination when placement fails during -Force overwrite' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'rollback-on-placement-fail'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'keep-me.txt'
            [System.IO.File]::WriteAllText($existingFile, 'survives placement failure')

            Mock Move-HydrationDirectory {
                # Simulate a partial placement before failing
                [System.IO.Directory]::CreateDirectory($DestinationPath) | Out-Null
                [System.IO.File]::WriteAllText((Join-Path -Path $DestinationPath -ChildPath 'partial.tmp'), 'half-written')
                throw [System.IO.IOException]::new('Simulated disk full during placement')
            } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath -Force } |
                Should -Throw -ExpectedMessage '*Simulated disk full during placement*'

            [System.IO.File]::Exists($existingFile) | Should -BeTrue
            [System.IO.File]::ReadAllText($existingFile) | Should -Be 'survives placement failure'
            [System.IO.File]::Exists((Join-Path -Path $destPath -ChildPath 'partial.tmp')) | Should -BeFalse
            @(Get-ChildItem -LiteralPath $TestDrive -Filter '.oib-backup-*' -Force) | Should -BeNullOrEmpty
        }

        It 'Should refuse overwrite when content appears in DestinationPath while downloading without -Force' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'toctou-race'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $racedFile = Join-Path -Path $destPath -ChildPath 'created-during-download.txt'

            $script:ToctouTarget = $racedFile
            Mock Invoke-WebRequest {
                [System.IO.File]::WriteAllText($script:ToctouTarget, 'created concurrently')
                Copy-Item -LiteralPath $script:FixtureZip -Destination $OutFile -Force
            } -ModuleName IntuneHydrationKit

            { Get-OpenIntuneBaseline -DestinationPath $destPath } |
                Should -Throw -ExpectedMessage '*already exists and is not empty*Specify -Force*'

            [System.IO.File]::Exists($racedFile) | Should -BeTrue
            [System.IO.File]::ReadAllText($racedFile) | Should -Be 'created concurrently'
        }

        It 'Should handle literal bracketed destination paths without matching sibling folders' {
            $siblingDir = Join-Path -Path $TestDrive -ChildPath 'I CustomOIB'
            [System.IO.Directory]::CreateDirectory($siblingDir) | Out-Null
            $siblingFile = Join-Path -Path $siblingDir -ChildPath 'sibling.txt'
            [System.IO.File]::WriteAllText($siblingFile, 'untouched')

            $bracketedDest = Join-Path -Path $TestDrive -ChildPath '[IHD] CustomOIB'
            $result = Get-OpenIntuneBaseline -DestinationPath $bracketedDest

            $result | Should -Be $bracketedDest
            [System.IO.File]::Exists((Join-Path -Path $bracketedDest -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json')) | Should -BeTrue
            [System.IO.File]::Exists($siblingFile) | Should -BeTrue
            [System.IO.Directory]::Exists((Join-Path -Path $siblingDir -ChildPath 'WINDOWS')) | Should -BeFalse
        }
    }

    Context 'Dangerous and Invalid Destination Paths' {
        BeforeAll {
            Mock Invoke-WebRequest { } -ModuleName IntuneHydrationKit
        }

        It 'Should reject whitespace-only explicit DestinationPath' {
            { Get-OpenIntuneBaseline -DestinationPath '   ' } |
                Should -Throw -ExpectedMessage '*DestinationPath cannot be empty or whitespace*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
        }

        It 'Should reject a filesystem root path even with -Force' {
            $rootPath = [System.IO.Path]::GetPathRoot($TestDrive)

            { Get-OpenIntuneBaseline -DestinationPath $rootPath -Force } |
                Should -Throw -ExpectedMessage '*filesystem root*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
        }

        It 'Should reject the system temporary directory even with -Force' {
            $tempRoot = [System.IO.Path]::GetTempPath()

            { Get-OpenIntuneBaseline -DestinationPath $tempRoot -Force } |
                Should -Throw -ExpectedMessage '*temporary directory*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
        }

        It 'Should reject a symlink or junction pointing to the system temporary directory even with -Force' {
            $linkPath = Join-Path -Path $TestDrive -ChildPath 'alias-to-temp'
            $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            New-Item -ItemType $linkType -Path $linkPath -Target ([System.IO.Path]::GetTempPath()) | Out-Null

            try {
                { Get-OpenIntuneBaseline -DestinationPath $linkPath -Force } |
                    Should -Throw -ExpectedMessage '*temporary directory*'

                Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            } finally {
                if (Test-Path -LiteralPath $linkPath) {
                    if ($IsWindows) {
                        [System.IO.Directory]::Delete($linkPath)
                    } else {
                        Remove-Item -LiteralPath $linkPath -Force
                    }
                }
            }
        }

        It 'Should reject a symlink or junction pointing to a filesystem root even with -Force' {
            $rootPath = [System.IO.Path]::GetPathRoot($TestDrive)
            $linkPath = Join-Path -Path $TestDrive -ChildPath 'alias-to-root'
            $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
            New-Item -ItemType $linkType -Path $linkPath -Target $rootPath | Out-Null

            try {
                { Get-OpenIntuneBaseline -DestinationPath $linkPath -Force } |
                    Should -Throw -ExpectedMessage '*filesystem root*'

                Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            } finally {
                if (Test-Path -LiteralPath $linkPath) {
                    if ($IsWindows) {
                        [System.IO.Directory]::Delete($linkPath)
                    } else {
                        Remove-Item -LiteralPath $linkPath -Force
                    }
                }
            }
        }
        It 'Should reject a relative chained symlink pointing to a filesystem root even with -Force' {
            if ($IsWindows) {
                Set-ItResult -Skipped -Because 'Relative chained symlinks require Developer Mode or elevation on Windows'
                return
            }

            $rootPath = [System.IO.Path]::GetPathRoot($TestDrive)
            $subDir = Join-Path -Path $TestDrive -ChildPath 'chain-sub'
            [System.IO.Directory]::CreateDirectory($subDir) | Out-Null
            $absLink = Join-Path -Path $TestDrive -ChildPath 'chain-abs-root'
            $relLink = Join-Path -Path $subDir -ChildPath 'chain-rel-root'
            New-Item -ItemType SymbolicLink -Path $absLink -Target $rootPath | Out-Null
            New-Item -ItemType SymbolicLink -Path $relLink -Target '../chain-abs-root' | Out-Null

            try {
                { Get-OpenIntuneBaseline -DestinationPath $relLink -Force } |
                    Should -Throw -ExpectedMessage '*filesystem root*'

                Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            } finally {
                Remove-Item -LiteralPath $relLink -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $absLink -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Context 'Default Temp Destination Handling' {
        It 'Should use a unique per-run temp directory without reusing a pre-existing shared OpenIntuneBaseline directory' {
            $sharedDefault = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'OpenIntuneBaseline'
            $createdShared = $false
            $result = $null

            try {
                if (-not (Test-Path -LiteralPath $sharedDefault)) {
                    [System.IO.Directory]::CreateDirectory($sharedDefault) | Out-Null
                    $createdShared = $true
                }

                $script:DefaultFixtureZip = New-TestBaselineZip -WorkRoot $TestDrive
                Mock Invoke-WebRequest {
                    Copy-Item -LiteralPath $script:DefaultFixtureZip -Destination $OutFile -Force
                } -ModuleName IntuneHydrationKit

                $result = Get-OpenIntuneBaseline

                $result | Should -Not -Be $sharedDefault
                $result | Should -BeLike "$(Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'OpenIntuneBaseline-*')"
                [System.IO.File]::Exists((Join-Path -Path $result -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json')) | Should -BeTrue
            } finally {
                if ($result -and (Test-Path -LiteralPath $result)) {
                    Remove-Item -LiteralPath $result -Recurse -Force -ErrorAction SilentlyContinue
                }
                if ($createdShared -and (Test-Path -LiteralPath $sharedDefault)) {
                    Remove-Item -LiteralPath $sharedDefault -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    Context 'Archive Extraction, Subfolder Unwrapping, and Cleanup' {
        BeforeEach {
            $script:FixtureZip = New-TestBaselineZip -WorkRoot $TestDrive
            $script:CapturedZipPath = $null
            Mock Invoke-WebRequest {
                $script:CapturedZipPath = $OutFile
                Copy-Item -LiteralPath $script:FixtureZip -Destination $OutFile -Force
            } -ModuleName IntuneHydrationKit
        }

        It 'Should extract, unwrap the single archive subfolder, and remove the downloaded zip' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'nested/path/OIB-Extracted'

            $result = Get-OpenIntuneBaseline -DestinationPath $destPath

            $result | Should -Be $destPath
            $extractedPolicy = Join-Path -Path $destPath -ChildPath 'WINDOWS/SettingsCatalog/sample-policy.json'
            [System.IO.File]::Exists($extractedPolicy) | Should -BeTrue
            Test-Path -LiteralPath (Join-Path -Path $destPath -ChildPath 'OpenIntuneBaseline-main') | Should -BeFalse
            Test-Path -LiteralPath $script:CapturedZipPath | Should -BeFalse
        }

        It 'Should clean up the downloaded zip when extraction fails' {
            Mock Expand-Archive { throw 'Extraction failed' } -ModuleName IntuneHydrationKit
            $destPath = Join-Path -Path $TestDrive -ChildPath 'OIB-CleanupOnFail'

            { Get-OpenIntuneBaseline -DestinationPath $destPath } | Should -Throw -ExpectedMessage '*Extraction failed*'

            $script:CapturedZipPath | Should -Not -BeNullOrEmpty
            Test-Path -LiteralPath $script:CapturedZipPath | Should -BeFalse
        }
    }

    Context 'Error Handling' {
        It 'Should throw when download fails' {
            Mock Invoke-WebRequest { throw 'Download failed' } -ModuleName IntuneHydrationKit

            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-ErrDownload-$(Get-Random)"

            { Get-OpenIntuneBaseline -DestinationPath $testPath } | Should -Throw
        }

        It 'Should include error details in thrown exception' {
            Mock Invoke-WebRequest { throw 'Network timeout' } -ModuleName IntuneHydrationKit

            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-ErrTimeout-$(Get-Random)"

            { Get-OpenIntuneBaseline -DestinationPath $testPath } | Should -Throw -ExpectedMessage '*Network timeout*'
        }
    }

    Context 'WhatIf Behavior' {
        BeforeEach {
            Mock Invoke-WebRequest { } -ModuleName IntuneHydrationKit
            Mock Expand-Archive { } -ModuleName IntuneHydrationKit
            Mock Move-Item { } -ModuleName IntuneHydrationKit
            Mock Remove-Item { } -ModuleName IntuneHydrationKit
        }

        It 'Should return destination path in WhatIf mode for a new destination' {
            $testPath = Join-Path -Path $TestDrive -ChildPath "OIB-WhatIfNew-$(Get-Random)"

            $result = Get-OpenIntuneBaseline -DestinationPath $testPath -WhatIf

            $result | Should -Be $testPath
            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            Should -Invoke Expand-Archive -ModuleName IntuneHydrationKit -Exactly 0
            Should -Invoke Move-Item -ModuleName IntuneHydrationKit -Exactly 0
            Should -Invoke Remove-Item -ModuleName IntuneHydrationKit -Exactly 0
        }

        It 'Should still reject an existing non-empty directory in WhatIf mode when -Force is omitted' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'OIB-WhatIfExistingNoForce'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path -Path $destPath -ChildPath 'file.txt'), 'keep')

            { Get-OpenIntuneBaseline -DestinationPath $destPath -WhatIf } |
                Should -Throw -ExpectedMessage '*already exists and is not empty*Specify -Force*'

            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            Should -Invoke Remove-Item -ModuleName IntuneHydrationKit -Exactly 0
        }

        It 'Should return destination path without mutating an existing directory in WhatIf mode when -Force is specified' {
            $destPath = Join-Path -Path $TestDrive -ChildPath 'OIB-WhatIfExistingForce'
            [System.IO.Directory]::CreateDirectory($destPath) | Out-Null
            $existingFile = Join-Path -Path $destPath -ChildPath 'file.txt'
            [System.IO.File]::WriteAllText($existingFile, 'keep')

            $result = Get-OpenIntuneBaseline -DestinationPath $destPath -Force -WhatIf

            $result | Should -Be $destPath
            Should -Invoke Invoke-WebRequest -ModuleName IntuneHydrationKit -Exactly 0
            Should -Invoke Remove-Item -ModuleName IntuneHydrationKit -Exactly 0
            [System.IO.File]::Exists($existingFile) | Should -BeTrue
        }
    }
}
