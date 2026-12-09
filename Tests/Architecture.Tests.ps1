#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:PublicFiles = @(Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -Recurse -File)
    $script:PrivateFiles = @(Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -Recurse -File)
    $script:AllModuleFiles = @($script:PublicFiles + $script:PrivateFiles)
    $script:ApprovedVerbs = [System.Collections.Generic.HashSet[string]]::new(
        [string[]](Get-Verb | ForEach-Object { $_.Verb }),
        [System.StringComparer]::OrdinalIgnoreCase
    )

    function Get-ParsedFileAst {
        param(
            [Parameter(Mandatory)]
            [string]$Path
        )

        $tokens = $null
        $errors = $null
        return [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }

    function Get-TopLevelFunctionAst {
        param(
            [Parameter(Mandatory)]
            [string]$Path
        )

        $ast = Get-ParsedFileAst -Path $Path
        return @(
            $ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                    $node.Parent -is [System.Management.Automation.Language.NamedBlockAst] -and
                    $node.Parent.Parent -is [System.Management.Automation.Language.ScriptBlockAst] -and
                    $null -eq $node.Parent.Parent.Parent
                }, $true)
        )
    }
}

Describe 'Architecture Contracts' {
    Context 'Function Naming and Verb Hygiene' {
        It 'Should define one top-level function matching the file basename in Public/ and Private/ files' {
            $multiFunctionAllowlist = @(
                'Get-HydrationMobileAppBaseName.ps1'
                'Get-WinGetWrapperScriptContent.ps1'
            )
            $mismatches = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $script:AllModuleFiles) {
                $expectedName = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                $topLevelNames = @(Get-TopLevelFunctionAst -Path $file.FullName | ForEach-Object { $_.Name })
                if ($topLevelNames -notcontains $expectedName) {
                    $mismatches.Add("$($file.Name): expected '$expectedName', found [$($topLevelNames -join ', ')]")
                } elseif ($topLevelNames.Count -ne 1 -and $file.Name -notin $multiFunctionAllowlist) {
                    $mismatches.Add("$($file.Name): expected 1 top-level function, found $($topLevelNames.Count) [$($topLevelNames -join ', ')]")
                }
            }

            $mismatches | Should -BeNullOrEmpty
        }

        It 'Should use only approved PowerShell verbs for all top-level Public/ and Private/ functions' {
            $unapproved = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $script:AllModuleFiles) {
                foreach ($fn in (Get-TopLevelFunctionAst -Path $file.FullName)) {
                    $verb = ($fn.Name -split '-', 2)[0]
                    if (-not $script:ApprovedVerbs.Contains($verb)) {
                        $unapproved.Add("$($fn.Name) ($($file.Name))")
                    }
                }
            }

            $unapproved | Should -BeNullOrEmpty
        }
    }

    Context 'Dead Code Prevention' {
        It 'Should have zero orphan Private/ functions with no AST production callers' {
            $searchFiles = @(
                $script:AllModuleFiles
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psm1')
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1')
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'scripts') -Filter '*.ps1' -Recurse -File
            )

            $fileIdentifiers = @{}
            foreach ($file in $searchFiles) {
                $ast = Get-ParsedFileAst -Path $file.FullName
                $ids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

                foreach ($cmd in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    $cmdName = $cmd.GetCommandName()
                    if ($cmdName) { [void]$ids.Add($cmdName) }
                }

                foreach ($str in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) {
                    if ($str.Value) { [void]$ids.Add($str.Value) }
                }

                foreach ($var in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)) {
                    if ($var.VariablePath.IsDriveQualified -and $var.VariablePath.DriveName -eq 'function') {
                        $fnRef = $var.VariablePath.UserPath -replace '^function:', ''
                        if ($fnRef) { [void]$ids.Add($fnRef) }
                    }
                }

                $fileIdentifiers[$file.FullName] = $ids
            }

            $orphans = [System.Collections.Generic.List[string]]::new()
            foreach ($privateFile in $script:PrivateFiles) {
                foreach ($fn in (Get-TopLevelFunctionAst -Path $privateFile.FullName)) {
                    $funcName = $fn.Name
                    $hasCaller = $false

                    foreach ($entry in $fileIdentifiers.GetEnumerator()) {
                        if ($entry.Key -eq $privateFile.FullName) {
                            continue
                        }
                        if ($entry.Value.Contains($funcName)) {
                            $hasCaller = $true
                            break
                        }
                    }

                    if (-not $hasCaller) {
                        $orphans.Add("$funcName ($($privateFile.Name))")
                    }
                }
            }

            $orphans | Should -BeNullOrEmpty
        }
    }

    Context 'Sovereign Cloud and Module Root Invariants' {
        It 'Should not hardcode https://graph.microsoft.com outside approved Graph host helpers' {
            $allowedPaths = @(
                (Resolve-Path (Join-Path $script:RepoRoot 'Private/Auth/Get-HydrationGraphEnvironmentInfo.ps1')).Path
                (Resolve-Path (Join-Path $script:RepoRoot 'Private/Utilities/Convert-HydrationODataBindHost.ps1')).Path
            )
            $violations = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $script:AllModuleFiles) {
                if ($file.FullName -in $allowedPaths) {
                    continue
                }

                $ast = Get-ParsedFileAst -Path $file.FullName
                $stringNodes = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                        $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                    }, $true)

                foreach ($node in $stringNodes) {
                    if ($node.Extent.Text -match 'https?://graph\.microsoft\.com') {
                        $violations.Add("$($file.Name):$($node.Extent.StartLineNumber)")
                    }
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should not compute module root via MyCommand.ScriptBlock.File outside Get-HydrationModuleRoot.ps1' {
            $violations = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $script:AllModuleFiles) {
                if ($file.Name -eq 'Get-HydrationModuleRoot.ps1') {
                    continue
                }

                $ast = Get-ParsedFileAst -Path $file.FullName
                $memberNodes = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.MemberExpressionAst] -and
                        $node.Extent.Text -match 'MyCommand\.ScriptBlock\.File'
                    }, $true)

                if ($memberNodes.Count -gt 0) {
                    $violations.Add($file.Name)
                }
            }

            $violations | Should -BeNullOrEmpty
        }
    }

    Context 'Static Analysis and Manifest Contracts' {
        It 'Should have zero critical PSScriptAnalyzer findings in Public/, Private/, and IntuneHydrationKit.build.ps1' {
            $criticalRules = @(
                'PSAvoidAssignmentToAutomaticVariable'
                'PSUseApprovedVerbs'
                'PSShouldProcess'
                'PSUseCmdletCorrectly'
                'PSAvoidShouldContinueWithoutForce'
                'PSReviewUnusedParameter'
            )
            $settingsPath = Join-Path $script:RepoRoot 'PSScriptAnalyzerSettings.psd1'
            $findings = [System.Collections.Generic.List[string]]::new()

            foreach ($target in @(
                    (Join-Path $script:RepoRoot 'Public')
                    (Join-Path $script:RepoRoot 'Private')
                    (Join-Path $script:RepoRoot 'IntuneHydrationKit.build.ps1')
                )) {
                $results = @(Invoke-ScriptAnalyzer -Path $target -Recurse -Settings $settingsPath -IncludeRule $criticalRules)
                foreach ($result in $results) {
                    $findings.Add("$($result.RuleName) in $($result.ScriptName):$($result.Line)")
                }
            }

            $findings | Should -BeNullOrEmpty
        }

        It 'Should keep Public/ function exports synchronized across IntuneHydrationKit.psd1 and IntuneHydrationKit.psm1' {
            $syncScript = Join-Path $script:RepoRoot 'scripts/Sync-PublicFunctionExports.ps1'
            & pwsh -NoLogo -NoProfile -File $syncScript -CheckOnly
            $LASTEXITCODE | Should -Be 0
        }

        It 'Should keep Templates/catalog.manifest.json synchronized with Templates/' {
            $manifestScript = Join-Path $script:RepoRoot 'scripts/Update-TemplateCatalogManifest.ps1'
            & pwsh -NoLogo -NoProfile -File $manifestScript -CheckOnly
            $LASTEXITCODE | Should -Be 0
        }
    }
}
