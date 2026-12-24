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

        It 'Should not implement inline Graph 404 or ResourceNotFound checks outside Test-GraphResourceNotFound.ps1' {
            $notFoundHelperPath = (Join-Path $script:RepoRoot 'Private/Graph/Test-GraphResourceNotFound.ps1')
            $resolvedHelperPath = if (Test-Path -LiteralPath $notFoundHelperPath) { (Resolve-Path -LiteralPath $notFoundHelperPath).Path } else { $null }

            $excludedScriptPaths = @(
                (Resolve-Path (Join-Path $script:RepoRoot 'scripts/smoke/SmokeFakeTenant.ps1')).Path
                (Resolve-Path (Join-Path $script:RepoRoot 'scripts/smoke/SmokeOffline.Pester.ps1')).Path
            )

            # Narrowly scoped non-object-gone checks:
            # - Get-GraphErrorMessage.ps1 maps 'ResourceNotFound' in a switch to display text.
            # - Get-IntuneProactiveRemediationAvailability.ps1 probes collection availability (tenant license/feature gate).
            # - Invoke-GroupBatchImport.ps1 treats 400/403/404 as definitive POST-with-owner refusal before fallback create.
            # - SmokeTenant.psm1 (Test-SmokeCollectionUnavailable) treats 400/403/404 as licensed collection read gate.
            $allowed404FunctionsByPath = @{
                (Resolve-Path (Join-Path $script:RepoRoot 'Private/WinGet/Get-IntuneProactiveRemediationAvailability.ps1')).Path = @('Get-IntuneProactiveRemediationAvailability')
                (Resolve-Path (Join-Path $script:RepoRoot 'Private/Groups/Invoke-GroupBatchImport.ps1')).Path                     = @('Invoke-GroupBatchImport')
                (Resolve-Path (Join-Path $script:RepoRoot 'scripts/smoke/SmokeTenant.psm1')).Path                                 = @('Test-SmokeCollectionUnavailable')
            }
            $allowResourceNotFoundSwitchPaths = @(
                (Resolve-Path (Join-Path $script:RepoRoot 'Private/Graph/Get-GraphErrorMessage.ps1')).Path
            )

            $comparisonOperators = @(
                [System.Management.Automation.Language.TokenKind]::Ieq
                [System.Management.Automation.Language.TokenKind]::Ceq
                [System.Management.Automation.Language.TokenKind]::Ine
                [System.Management.Automation.Language.TokenKind]::Cne
                [System.Management.Automation.Language.TokenKind]::Imatch
                [System.Management.Automation.Language.TokenKind]::Cmatch
                [System.Management.Automation.Language.TokenKind]::Inotmatch
                [System.Management.Automation.Language.TokenKind]::Cnotmatch
                [System.Management.Automation.Language.TokenKind]::Ilike
                [System.Management.Automation.Language.TokenKind]::Clike
                [System.Management.Automation.Language.TokenKind]::Inotlike
                [System.Management.Automation.Language.TokenKind]::Cnotlike
                [System.Management.Automation.Language.TokenKind]::In
                [System.Management.Automation.Language.TokenKind]::Cin
                [System.Management.Automation.Language.TokenKind]::NotIn
                [System.Management.Automation.Language.TokenKind]::CnotIn
                [System.Management.Automation.Language.TokenKind]::Icontains
                [System.Management.Automation.Language.TokenKind]::Ccontains
                [System.Management.Automation.Language.TokenKind]::Inotcontains
                [System.Management.Automation.Language.TokenKind]::Cnotcontains
            )

            function Get-EnclosingFunctionName {
                param([System.Management.Automation.Language.Ast]$Node)

                $cursor = $Node.Parent
                while ($null -ne $cursor) {
                    if ($cursor -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        return $cursor.Name
                    }
                    $cursor = $cursor.Parent
                }
                return $null
            }

            function Test-OperandContains404 {
                param([System.Management.Automation.Language.Ast]$Operand)

                $const404 = $Operand.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                        $n.Value -is [int] -and
                        $n.Value -eq 404
                    }, $true)
                if ($const404.Count -gt 0) {
                    return $true
                }

                $enumNotFound = $Operand.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.MemberExpressionAst] -and
                        $n.Static -and
                        $n.Extent.Text -match 'HttpStatusCode\]::NotFound$'
                    }, $true)
                return $enumNotFound.Count -gt 0
            }

            function Test-OperandContainsNotFoundPattern {
                param([System.Management.Automation.Language.Ast]$Operand)

                $stringNodes = $Operand.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                        $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                    }, $true)

                foreach ($strNode in $stringNodes) {
                    $value = if ($strNode -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                        $strNode.Value
                    } else {
                        $strNode.Extent.Text
                    }
                    if ($value -match '(?i)(ResourceNotFound|Request_ResourceNotFound|\b404\b|\bNotFound\b)') {
                        return $true
                    }
                }
                return $false
            }

            $scriptFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'scripts') -Recurse -File |
                    Where-Object { $_.Extension -in '.ps1', '.psm1' -and $_.FullName -notin $excludedScriptPaths }
            )
            $filesToScan = @($script:AllModuleFiles + $scriptFiles)
            $violations = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $filesToScan) {
                if ($resolvedHelperPath -and $file.FullName -eq $resolvedHelperPath) {
                    continue
                }

                $allowed404Functions = if ($allowed404FunctionsByPath.ContainsKey($file.FullName)) {
                    $allowed404FunctionsByPath[$file.FullName]
                } else {
                    @()
                }
                $allowSwitchLabel = $file.FullName -in $allowResourceNotFoundSwitchPaths

                $ast = Get-ParsedFileAst -Path $file.FullName
                $binaryNodes = $ast.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                        $n.Operator -in $comparisonOperators
                    }, $true)

                foreach ($node in $binaryNodes) {
                    $has404 = (Test-OperandContains404 -Operand $node.Left) -or (Test-OperandContains404 -Operand $node.Right)
                    $hasNotFoundPattern = (Test-OperandContainsNotFoundPattern -Operand $node.Left) -or (Test-OperandContainsNotFoundPattern -Operand $node.Right)

                    if ($hasNotFoundPattern) {
                        $violations.Add("$($file.Name):$($node.Extent.StartLineNumber): $($node.Extent.Text)")
                        continue
                    }

                    if ($has404) {
                        $enclosingFn = Get-EnclosingFunctionName -Node $node
                        if ($enclosingFn -and $enclosingFn -in $allowed404Functions) {
                            continue
                        }
                        $violations.Add("$($file.Name):$($node.Extent.StartLineNumber): $($node.Extent.Text)")
                    }
                }

                $switchNodes = $ast.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.SwitchStatementAst]
                    }, $true)

                foreach ($switchNode in $switchNodes) {
                    foreach ($clause in $switchNode.Clauses) {
                        $cond = $clause.Item1
                        $has404 = Test-OperandContains404 -Operand $cond
                        $hasNotFoundPattern = Test-OperandContainsNotFoundPattern -Operand $cond

                        if ($has404) {
                            $enclosingFn = Get-EnclosingFunctionName -Node $cond
                            if (-not ($enclosingFn -and $enclosingFn -in $allowed404Functions)) {
                                $violations.Add("$($file.Name):$($cond.Extent.StartLineNumber): switch clause $($cond.Extent.Text)")
                            }
                        } elseif ($hasNotFoundPattern -and -not $allowSwitchLabel) {
                            $violations.Add("$($file.Name):$($cond.Extent.StartLineNumber): switch clause $($cond.Extent.Text)")
                        }
                    }
                }

                $stringCheckMethods = @('Equals', 'Contains', 'IndexOf', 'StartsWith', 'EndsWith', 'IsMatch')
                $invokeNodes = $ast.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        $n.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                        $n.Member.Value -in $stringCheckMethods
                    }, $true)

                foreach ($invokeNode in $invokeNodes) {
                    if ($null -eq $invokeNode.Arguments) {
                        continue
                    }
                    foreach ($arg in $invokeNode.Arguments) {
                        if (Test-OperandContainsNotFoundPattern -Operand $arg) {
                            $violations.Add("$($file.Name):$($invokeNode.Extent.StartLineNumber): $($invokeNode.Extent.Text)")
                            break
                        }
                    }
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

        It 'Should not call .NET 5+ APIs in module source files to preserve PowerShell 7.0 compatibility' {
            $sourceFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -File -Recurse
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psm1')
                Get-Item -Path (Join-Path $script:RepoRoot 'Invoke-IntuneHydration.ps1')
            )

            $bannedStaticMembers = @('HashData', 'ThrowIfNull', 'ToHexString', 'FromHexString', 'Chunk', 'DistinctBy')
            $bannedInstanceMethods = @('ReplaceLineEndings', 'WaitAsync', 'Chunk', 'DistinctBy')

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $sourceFiles) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $calls = $ast.FindAll({
                        param($node)
                        if ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
                            if ($node.Static -and $node.Expression.Extent.Text -match '[\[\.]OperatingSystem\]$') {
                                return $true
                            }
                            if ($node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                                if ($node.Static -and $node.Member.Value -in $bannedStaticMembers) { return $true }
                                if (-not $node.Static -and $node.Member.Value -in $bannedInstanceMethods) { return $true }
                                if ($node.Static -and $node.Member.Value -eq 'GetBytes' -and $node.Expression.Extent.Text -match '[\[\.]RandomNumberGenerator\]$') {
                                    return $true
                                }
                            }
                        }
                        if ($node -is [System.Management.Automation.Language.MemberExpressionAst] -and
                            $node.Static -and
                            $node.Extent.Text -match '[\[\.](?:Random\]::Shared|Environment\]::ProcessId|Encoding\]::Latin1)$') {
                            return $true
                        }
                        return $false
                    }, $true)
                foreach ($call in $calls) {
                    $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName)
                    $violations.Add("$($relPath):$($call.Extent.StartLineNumber) uses .NET 5+ API '$($call.Extent.Text)'")
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should not leak uncaptured Graph request responses to pipeline output in Public/ or Private/' {
            $sourceFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -File -Recurse
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse
            )

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $sourceFiles) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $calls = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -in @('Invoke-MgGraphRequest', 'Invoke-HydrationGraphRequest')
                    }, $true)

                foreach ($call in $calls) {
                    $pipe = $call.Parent
                    if ($pipe -isnot [System.Management.Automation.Language.PipelineAst]) {
                        continue
                    }

                    $owner = $pipe.Parent
                    if ($owner -isnot [System.Management.Automation.Language.StatementBlockAst] -and
                        $owner -isnot [System.Management.Automation.Language.NamedBlockAst]) {
                        continue
                    }

                    $last = $pipe.PipelineElements[-1]
                    $silenced = ($last -is [System.Management.Automation.Language.CommandAst] -and $last.GetCommandName() -eq 'Out-Null')
                    if (-not $silenced) {
                        $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName)
                        $violations.Add("$($relPath):$($call.Extent.StartLineNumber) calls $($call.GetCommandName()) without capturing or discarding output")
                    }
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should check interactive token refresh in every function that calls Invoke-MgGraphRequest' {
            $sourceFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -File -Recurse
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse
            )

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $sourceFiles) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $graphCalls = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -eq 'Invoke-MgGraphRequest'
                    }, $true)

                foreach ($graphCall in $graphCalls) {
                    $enclosingFn = $graphCall.Parent
                    while ($null -ne $enclosingFn -and $enclosingFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                        $enclosingFn = $enclosingFn.Parent
                    }

                    $scopeAst = if ($null -ne $enclosingFn) { $enclosingFn.Body } else { $ast }
                    $scopeName = if ($null -ne $enclosingFn) { $enclosingFn.Name } else { '<top-level>' }
                    $refreshCalls = $scopeAst.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst] -and
                            $node.GetCommandName() -eq 'Update-HydrationGraphTokenIfNeeded'
                        }, $false)

                    # Also search nested control blocks inside this function (but not nested inner function definitions)
                    $refreshCallsInScope = $scopeAst.FindAll({
                            param($node)
                            if ($node -isnot [System.Management.Automation.Language.CommandAst] -or
                                $node.GetCommandName() -ne 'Update-HydrationGraphTokenIfNeeded') {
                                return $false
                            }
                            $cursor = $node.Parent
                            while ($null -ne $cursor -and $cursor -ne $scopeAst) {
                                if ($cursor -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                                    return $false
                                }
                                $cursor = $cursor.Parent
                            }
                            return $true
                        }, $true)

                    if ($refreshCalls.Count -eq 0 -and $refreshCallsInScope.Count -eq 0) {
                        $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName)
                        $violations.Add("$($relPath):$($graphCall.Extent.StartLineNumber) ($scopeName) invokes Invoke-MgGraphRequest without calling Update-HydrationGraphTokenIfNeeded in the same function")
                    }
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should generate Windows PowerShell 5.1 compatible device-side scripts for IME execution' {
            Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
            $module = Get-Module -Name IntuneHydrationKit
            $scriptsToValidate = [ordered]@{}

            $scriptsToValidate['WinGet-Install-System'] = & $module {
                Get-WinGetWrapperScriptContent `
                    -WingetCommand 'winget install --id Microsoft.Edge --exact --silent --scope machine --accept-package-agreements --accept-source-agreements' `
                    -PackageIdentifier 'Microsoft.Edge' `
                    -Operation Install
            }
            $scriptsToValidate['WinGet-Uninstall-System'] = & $module {
                Get-WinGetWrapperScriptContent `
                    -WingetCommand 'winget uninstall --id Microsoft.Edge --exact --silent --scope machine --accept-source-agreements' `
                    -PackageIdentifier 'Microsoft.Edge' `
                    -Operation Uninstall
            }
            $scriptsToValidate['WinGet-Detection'] = & $module {
                Get-WinGetDetectionScriptContent `
                    -PackageIdentifier 'Microsoft.Edge' `
                    -DisplayName 'Microsoft Edge' `
                    -Publisher 'Microsoft'
            }
            foreach ($scope in @('system', 'user')) {
                foreach ($scriptType in @('Detection', 'Remediation')) {
                    $scriptsToValidate["WinGet-Remediation-$scope-$scriptType"] = & $module {
                        param($s, $st) New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge', 'Anthropic.Claude') -Scope $s -ScriptType $st
                    } $scope $scriptType
                }
            }

            $customCompliance = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'Templates/Compliance/Windows-Custom-Compliance.json') -Raw | ConvertFrom-Json -Depth 100
            $scriptsToValidate['Windows-Custom-Compliance'] = [System.Text.Encoding]::UTF8.GetString(
                [Convert]::FromBase64String([string]$customCompliance.deviceCompliancePolicyScriptDefinition.detectionScriptContentBase64)
            )

            $violations = [System.Collections.Generic.List[string]]::new()
            $ps7OnlyTokenKinds = @(
                [System.Management.Automation.Language.TokenKind]::QuestionQuestion
                [System.Management.Automation.Language.TokenKind]::QuestionQuestionEquals
                [System.Management.Automation.Language.TokenKind]::AndAnd
                [System.Management.Automation.Language.TokenKind]::OrOr
            )

            foreach ($entry in $scriptsToValidate.GetEnumerator()) {
                $tokens = $null
                $parseErrors = $null
                $ast = [System.Management.Automation.Language.Parser]::ParseInput($entry.Value, [ref]$tokens, [ref]$parseErrors)

                if (@($parseErrors).Count -gt 0) {
                    $violations.Add("$($entry.Key): parse error(s): $((@($parseErrors) | ForEach-Object { $_.Message }) -join '; ')")
                    continue
                }

                $ternaryNodes = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TernaryExpressionAst] }, $true)
                if ($ternaryNodes.Count -gt 0) {
                    $violations.Add("$($entry.Key): uses PowerShell 7-only ternary operator (?:)")
                }

                $nullConditionalNodes = $ast.FindAll({
                        param($n)
                        ($n -is [System.Management.Automation.Language.MemberExpressionAst] -or
                         $n -is [System.Management.Automation.Language.IndexExpressionAst]) -and
                        $n.NullConditional
                    }, $true)
                if ($nullConditionalNodes.Count -gt 0) {
                    $violations.Add("$($entry.Key): uses PowerShell 7-only null-conditional operator (?./?[)")
                }

                $ps7Tokens = @($tokens | Where-Object { $_.Kind -in $ps7OnlyTokenKinds })
                if ($ps7Tokens.Count -gt 0) {
                    $violations.Add("$($entry.Key): uses PowerShell 7-only token(s): $(($ps7Tokens.Kind | Select-Object -Unique) -join ', ')")
                }

                if ($entry.Value -match 'ProgramData\\Microsoft\\DesktopAppInstaller') {
                    $violations.Add("$($entry.Key): references user-writable ProgramData DesktopAppInstaller path")
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should URL-encode dynamic OData $filter expressions in Public/ and Private/' {
            $sourceFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -File -Recurse
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse
            )

            # Static enum/GUID filter interpolations with no user/template string values
            $allowedStaticFilterVars = @('intuneProvisioningClientAppId', 'typeFilter')

            $unwrapExpression = {
                param($node)
                $current = $node
                while ($null -ne $current) {
                    if ($current -is [System.Management.Automation.Language.PipelineAst] -and $current.PipelineElements.Count -eq 1) {
                        $current = $current.PipelineElements[0]
                        continue
                    }
                    if ($current -is [System.Management.Automation.Language.CommandExpressionAst]) {
                        $current = $current.Expression
                        continue
                    }
                    if ($current -is [System.Management.Automation.Language.ParenExpressionAst]) {
                        $current = $current.Pipeline
                        continue
                    }
                    if ($current -is [System.Management.Automation.Language.SubExpressionAst] -and
                        $current.SubExpression.Statements.Count -eq 1) {
                        $current = $current.SubExpression.Statements[0]
                        continue
                    }
                    break
                }
                return $current
            }

            $isDirectEscapeCall = {
                param($node)
                $expr = & $unwrapExpression $node
                return (
                    $expr -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                    $expr.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                    $expr.Member.Value -eq 'EscapeDataString'
                )
            }

            $isEncodedFilterVar = {
                param($varName, $scopeAst)
                if ($varName -in $allowedStaticFilterVars) { return $true }

                $assignments = $scopeAst.FindAll({
                        param($n)
                        if ($n -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { return $false }
                        if ($n.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return $false }
                        if ($n.Left.VariablePath.UserPath -ne $varName) { return $false }
                        # Ignore assignments inside nested inner function definitions
                        $cursor = $n.Parent
                        while ($null -ne $cursor -and $cursor -ne $scopeAst) {
                            if ($cursor -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $false }
                            $cursor = $cursor.Parent
                        }
                        return $true
                    }, $true)

                if ($assignments.Count -eq 0) { return $false }
                foreach ($assignment in $assignments) {
                    if (-not (& $isDirectEscapeCall $assignment.Right)) {
                        return $false
                    }
                }
                return $true
            }

            $isSafeFilterExpr = $null
            $isSafeFilterExpr = {
                param($node, $scopeAst)
                $expr = & $unwrapExpression $node
                if ($null -eq $expr) { return $false }
                if ($expr -is [System.Management.Automation.Language.ConstantExpressionAst]) { return $true }
                if (& $isDirectEscapeCall $expr) { return $true }
                if ($expr -is [System.Management.Automation.Language.VariableExpressionAst]) {
                    return (& $isEncodedFilterVar $expr.VariablePath.UserPath $scopeAst)
                }
                if ($expr -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                    $expr.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
                    return (& $isSafeFilterExpr $expr.Left $scopeAst) -and (& $isSafeFilterExpr $expr.Right $scopeAst)
                }
                if ($expr -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                    foreach ($elem in $expr.Elements) {
                        if (-not (& $isSafeFilterExpr $elem $scopeAst)) { return $false }
                    }
                    return $true
                }
                if ($expr -is [System.Management.Automation.Language.ArrayExpressionAst]) {
                    foreach ($stmt in $expr.SubExpression.Statements) {
                        if (-not (& $isSafeFilterExpr $stmt $scopeAst)) { return $false }
                    }
                    return $true
                }
                return $false
            }

            $getEnclosingScope = {
                param($node, $rootAst)
                $enclosingFn = $node.Parent
                while ($null -ne $enclosingFn -and $enclosingFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                    $enclosingFn = $enclosingFn.Parent
                }
                if ($null -ne $enclosingFn) { return $enclosingFn.Body }
                return $rootAst
            }

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $sourceFiles) {
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName)

                # 1. Check every expandable string containing $filter= (inspecting every embedded expression inside the $filter= parameter)
                $filterStrings = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and
                        $node.Extent.Text -match '(?i)(?:`\$|\$)filter='
                    }, $true)

                foreach ($strNode in $filterStrings) {
                    $scopeAst = & $getEnclosingScope $strNode $ast
                    foreach ($filterMatch in [regex]::Matches($strNode.Extent.Text, '(?i)(?:`\$|\$)filter=([^&"]*)')) {
                        $segmentStart = $strNode.Extent.StartOffset + $filterMatch.Index
                        $segmentEnd = $segmentStart + $filterMatch.Length
                        $embeddedInFilter = @($strNode.NestedExpressions | Where-Object {
                                $_.Extent.StartOffset -ge $segmentStart -and $_.Extent.StartOffset -lt $segmentEnd
                            })

                        foreach ($nested in $embeddedInFilter) {
                            if (-not (& $isSafeFilterExpr $nested $scopeAst)) {
                                $violations.Add("$($relPath):$($strNode.Extent.StartLineNumber) embeds unencoded expression '$($nested.Extent.Text)' into `$filter=")
                            }
                        }
                    }
                }

                # 2. Check every -f (Format) expression building a $filter= URI (even when nested inside +)
                $formatBinaries = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                        $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Format -and
                        $node.Left.Extent.Text -match '(?i)(?:`\$|\$)filter='
                    }, $true)

                foreach ($fmtNode in $formatBinaries) {
                    $scopeAst = & $getEnclosingScope $fmtNode $ast
                    if (-not (& $isSafeFilterExpr $fmtNode.Right $scopeAst)) {
                        $violations.Add("$($relPath):$($fmtNode.Extent.StartLineNumber) constructs `$filter= via 'Format' without EscapeDataString")
                    }
                }

                # 3. Check top-level string concatenation (+) chains containing $filter=
                $flattenPlusOperands = $null
                $flattenPlusOperands = {
                    param($expr)
                    $u = & $unwrapExpression $expr
                    if ($u -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                        $u.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus) {
                        return @(& $flattenPlusOperands $u.Left) + @(& $flattenPlusOperands $u.Right)
                    }
                    return @($u)
                }

                $updateFilterStateFromText = {
                    param([string]$text, [bool]$currentState)
                    $matches = [regex]::Matches($text, '(?i)(?:`\$|\$)filter=')
                    if ($matches.Count -gt 0) {
                        $last = $matches[$matches.Count - 1]
                        $afterLast = $text.Substring($last.Index + $last.Length)
                        return ($afterLast -notmatch '&')
                    }
                    if ($currentState -and $text -match '&') {
                        return $false
                    }
                    return $currentState
                }

                $plusBinaries = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                        $node.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus -and
                        $node.Extent.Text -match '(?i)(?:`\$|\$)filter=' -and
                        -not ($node.Parent -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                              $node.Parent.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus)
                    }, $true)

                foreach ($binNode in $plusBinaries) {
                    $scopeAst = & $getEnclosingScope $binNode $ast
                    $operands = @(& $flattenPlusOperands $binNode)
                    $inFilter = $false
                    foreach ($operand in $operands) {
                        if ($operand -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                            $inFilter = & $updateFilterStateFromText $operand.Value $inFilter
                            continue
                        }

                        if ($inFilter -and -not (& $isSafeFilterExpr $operand $scopeAst)) {
                            $violations.Add("$($relPath):$($binNode.Extent.StartLineNumber) constructs `$filter= via 'Plus' with unencoded operand '$($operand.Extent.Text)'")
                        }

                        if ($operand -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                            # Embedded expressions inside ExpandableStringExpressionAst are already checked in step 1
                            $inFilter = & $updateFilterStateFromText $operand.Extent.Text $inFilter
                        } elseif ($operand -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                                  $operand.Operator -eq [System.Management.Automation.Language.TokenKind]::Format) {
                            # Format operands are already checked in step 2
                            $inFilter = & $updateFilterStateFromText $operand.Left.Extent.Text $inFilter
                        } elseif ($operand.Extent.Text -match '(?i)(?:`\$|\$)filter=') {
                            if (-not (& $isSafeFilterExpr $operand $scopeAst)) {
                                $violations.Add("$($relPath):$($binNode.Extent.StartLineNumber) embeds unencoded `$filter= operand '$($operand.Extent.Text)' in 'Plus' chain")
                            }
                            $inFilter = & $updateFilterStateFromText $operand.Extent.Text $inFilter
                        }
                    }
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should enforce a strict PSScriptAnalyzer warning ratchet on Public/ and Private/' {
            $settingsPath = Join-Path $script:RepoRoot 'PSScriptAnalyzerSettings.psd1'
            $results = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public'), (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse |
                    ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName -Settings $settingsPath }
            )

            $errors = @($results | Where-Object { $_.Severity -eq 'Error' })
            $errors | Should -BeNullOrEmpty

            $allowedWarningCeilings = @{
                PSUseSingularNouns            = 34
                PSUseBOMForUnicodeEncodedFile = 6
            }

            $disallowed = @($results | Where-Object { $_.Severity -eq 'Warning' -and -not $allowedWarningCeilings.ContainsKey($_.RuleName) })
            $disallowed | Should -BeNullOrEmpty -Because 'No new PSScriptAnalyzer warning rules may be introduced into Public/ or Private/'

            foreach ($rule in $allowedWarningCeilings.Keys) {
                $count = @($results | Where-Object { $_.RuleName -eq $rule }).Count
                $count | Should -BeLessOrEqual $allowedWarningCeilings[$rule] -Because "$rule count in Public/ and Private/ must not increase above $($allowedWarningCeilings[$rule])"
            }
        }

        It 'Should keep settings.example.json valid against settings.schema.json and default omitted imports to false' {
            Import-Module (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1') -Force
            $schema = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'settings.schema.json') -Raw | ConvertFrom-Json -Depth 50
            foreach ($importProp in $schema.properties.imports.properties.PSObject.Properties) {
                $importProp.Value.PSObject.Properties['default'] | Should -Not -BeNullOrEmpty -Because "settings.schema.json imports.$($importProp.Name) must explicitly declare default: false"
                $importProp.Value.default | Should -BeExactly $false -Because "settings.schema.json imports.$($importProp.Name) must default to false"
            }

            $examplePath = Join-Path $script:RepoRoot 'settings.example.json'
            { Import-HydrationSettings -Path $examplePath } | Should -Not -Throw
        }
    }
}
