#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    Import-Module (Join-Path $PSScriptRoot 'Helpers/AiLintRules.psm1') -Force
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

    # Returns one message per OData $filter= that embeds an unencoded value or is built with + or -f.
    # -AllowedStaticVariable lists 'relative/path.ps1:variableName' entries with static, safe values.
    function Get-ODataFilterViolation {
        param(
            [Parameter(Mandatory)]
            [System.Management.Automation.Language.Ast]$Ast,

            [Parameter(Mandatory)]
            [string]$RelativePath,

            [string[]]$AllowedStaticVariable = @()
        )

        $allowedStaticEntries = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@($AllowedStaticVariable),
            [System.StringComparer]::OrdinalIgnoreCase
        )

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
                if ($current -is [System.Management.Automation.Language.ConvertExpressionAst]) {
                    $current = $current.Child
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
                $expr.Static -and
                $expr.Expression.Extent.Text -match '\[\s*(?:(?:global::)?System\.)?Uri\s*\]$' -and
                $expr.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                $expr.Member.Value -eq 'EscapeDataString'
            )
        }

        $isInScope = {
            param($node, $scopeAst)
            $cursor = $node.Parent
            while ($null -ne $cursor -and $cursor -ne $scopeAst) {
                if ($cursor -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $false }
                $cursor = $cursor.Parent
            }
            return $true
        }

        $isEncodedFilterVar = {
            param($varName, $scopeAst, $normalizedRelPath)
            if ($allowedStaticEntries.Contains("${normalizedRelPath}:$varName")) { return $true }

            # Reject parameter bindings or foreach loop variables with this name in scope
            $nonEscapeBindings = $scopeAst.FindAll({
                    param($n)
                    if (-not (& $isInScope $n $scopeAst)) { return $false }
                    if ($n -is [System.Management.Automation.Language.ParameterAst] -and
                        $n.Name.VariablePath.UserPath -eq $varName) {
                        return $true
                    }
                    if ($n -is [System.Management.Automation.Language.ForEachStatementAst] -and
                        $n.Variable.VariablePath.UserPath -eq $varName) {
                        return $true
                    }
                    return $false
                }, $true)
            if ($nonEscapeBindings.Count -gt 0) { return $false }

            $matchingAssignments = $scopeAst.FindAll({
                    param($n)
                    if ($n -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { return $false }
                    if (-not (& $isInScope $n $scopeAst)) { return $false }
                    $lhs = & $unwrapExpression $n.Left
                    if ($lhs -is [System.Management.Automation.Language.VariableExpressionAst]) {
                        return $lhs.VariablePath.UserPath -eq $varName
                    }
                    if ($lhs -is [System.Management.Automation.Language.ArrayLiteralAst]) {
                        return $lhs.FindAll({
                                param($v)
                                $v -is [System.Management.Automation.Language.VariableExpressionAst] -and
                                $v.VariablePath.UserPath -eq $varName
                            }, $true).Count -gt 0
                    }
                    return $false
                }, $true)

            if ($matchingAssignments.Count -eq 0) { return $false }
            foreach ($assignment in $matchingAssignments) {
                $lhs = & $unwrapExpression $assignment.Left
                if ($lhs -isnot [System.Management.Automation.Language.VariableExpressionAst]) {
                    return $false
                }
                if (-not (& $isDirectEscapeCall $assignment.Right)) {
                    return $false
                }
            }
            return $true
        }

        $isSafeFilterExpr = $null
        $isSafeFilterExpr = {
            param($node, $scopeAst, $normalizedRelPath)
            $expr = & $unwrapExpression $node
            if ($null -eq $expr) { return $false }
            if ($expr -is [System.Management.Automation.Language.ConstantExpressionAst]) { return $true }
            if (& $isDirectEscapeCall $expr) { return $true }
            if ($expr -is [System.Management.Automation.Language.VariableExpressionAst]) {
                return (& $isEncodedFilterVar $expr.VariablePath.UserPath $scopeAst $normalizedRelPath)
            }
            return $false
        }

        $updateFilterStateFromLiteral = {
            param([string]$text, [bool]$currentState)
            $filterMatches = [regex]::Matches($text, '(?i)`\$filter=')
            if ($filterMatches.Count -gt 0) {
                $last = $filterMatches[$filterMatches.Count - 1]
                $afterLast = $text.Substring($last.Index + $last.Length)
                return ($afterLast -notmatch '&')
            }
            if ($currentState -and $text -match '&') {
                return $false
            }
            return $currentState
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

        $normalizedRelPath = $RelativePath -replace '\\', '/'
        $found = [System.Collections.Generic.List[string]]::new()

        # 1. Walk NestedExpressions in source-offset order, tracking in-filter state from literal text
        #    slices between expressions so quotes inside subexpressions never truncate scanning.
        $filterStrings = $Ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and
                $node.Extent.Text -match '(?i)(?:`\$|\$)filter='
            }, $true)

        foreach ($strNode in $filterStrings) {
            $scopeAst = & $getEnclosingScope $strNode $Ast
            $inFilter = $false
            $strText = $strNode.Extent.Text
            $strStart = $strNode.Extent.StartOffset
            $prevOffset = $strStart
            $orderedNested = @($strNode.NestedExpressions | Sort-Object { $_.Extent.StartOffset })

            foreach ($nested in $orderedNested) {
                $sliceLen = $nested.Extent.StartOffset - $prevOffset
                if ($sliceLen -gt 0) {
                    $literalSlice = $strText.Substring($prevOffset - $strStart, $sliceLen)
                    $inFilter = & $updateFilterStateFromLiteral $literalSlice $inFilter
                }

                if ($nested -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $nested.VariablePath.UserPath -eq 'filter' -and
                    $strText.Substring($nested.Extent.EndOffset - $strStart).StartsWith('=')) {
                    $found.Add("$($RelativePath):$($strNode.Extent.StartLineNumber) interpolates `$filter as a variable; escape it as ```$filter=")
                    $inFilter = $true
                    if ($nested.Extent.EndOffset -gt $prevOffset) {
                        $prevOffset = $nested.Extent.EndOffset
                    }
                    continue
                }

                if ($inFilter -and -not (& $isSafeFilterExpr $nested $scopeAst $normalizedRelPath)) {
                    $found.Add("$($RelativePath):$($strNode.Extent.StartLineNumber) embeds unencoded expression '$($nested.Extent.Text)' into `$filter=")
                }

                if ($nested.Extent.EndOffset -gt $prevOffset) {
                    $prevOffset = $nested.Extent.EndOffset
                }
            }
        }

        # 2. Forbid building $filter= URIs via string concatenation (+) or format (-f);
        #    require expandable strings with a direct EscapeDataString variable validated in step 1.
        $filterBinaries = $Ast.FindAll({
                param($node)
                if ($node -isnot [System.Management.Automation.Language.BinaryExpressionAst]) { return $false }
                if ($node.Operator -ne [System.Management.Automation.Language.TokenKind]::Plus -and
                    $node.Operator -ne [System.Management.Automation.Language.TokenKind]::Format) {
                    return $false
                }
                if ($node.Parent -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                    ($node.Parent.Operator -eq [System.Management.Automation.Language.TokenKind]::Plus -or
                     $node.Parent.Operator -eq [System.Management.Automation.Language.TokenKind]::Format)) {
                    return $false
                }
                return $node.FindAll({
                        param($n)
                        ($n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                         $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) -and
                        $n.Extent.Text -match '(?i)(?:`\$|\$)filter='
                    }, $true).Count -gt 0
            }, $true)

        foreach ($binNode in $filterBinaries) {
            $found.Add("$($RelativePath):$($binNode.Extent.StartLineNumber) constructs OData `$filter= via '$($binNode.Operator)'; use an expandable string with [System.Uri]::EscapeDataString(...) instead")
        }

        return $found
    }

    function Get-NullConditionalOperatorViolation {
        param(
            [Parameter(Mandatory)]
            [System.Management.Automation.Language.Ast]$Ast,

            [Parameter(Mandatory)]
            [string]$RelativePath
        )

        $found = [System.Collections.Generic.List[string]]::new()
        $nodes = $Ast.FindAll({
                param($n)
                ($n -is [System.Management.Automation.Language.MemberExpressionAst] -or
                 $n -is [System.Management.Automation.Language.IndexExpressionAst]) -and
                $n.NullConditional
            }, $true)

        foreach ($node in $nodes) {
            $found.Add("$($RelativePath):$($node.Extent.StartLineNumber) uses PowerShell 7.1+ null-conditional operator '$($node.Extent.Text)' (experimental in PS 7.0)")
        }

        return $found
    }
}

Describe 'Architecture Contracts' {
    Context 'Function Naming and Verb Hygiene' {
        It 'Should define one top-level function matching the file basename in Public/ and non-empty unique functions in Private/' {
            $mismatches = [System.Collections.Generic.List[string]]::new()
            $seenFunctionNames = @{}

            foreach ($file in $script:PublicFiles) {
                $expectedName = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                $topLevelNames = @(Get-TopLevelFunctionAst -Path $file.FullName | ForEach-Object { $_.Name })
                if ($topLevelNames.Count -ne 1 -or $topLevelNames[0] -ne $expectedName) {
                    $mismatches.Add("Public/$($file.Name): expected single top-level function '$expectedName', found [$($topLevelNames -join ', ')]")
                }
                foreach ($name in $topLevelNames) {
                    if ($seenFunctionNames.ContainsKey($name)) {
                        $mismatches.Add("Duplicate top-level function '$name' in $($file.Name) and $($seenFunctionNames[$name])")
                    } else {
                        $seenFunctionNames[$name] = $file.Name
                    }
                }
            }

            foreach ($file in $script:PrivateFiles) {
                $topLevelNames = @(Get-TopLevelFunctionAst -Path $file.FullName | ForEach-Object { $_.Name })
                if ($topLevelNames.Count -eq 0) {
                    $mismatches.Add("Private/$($file.Name): expected at least one top-level function, found none")
                }
                foreach ($name in $topLevelNames) {
                    if ($seenFunctionNames.ContainsKey($name)) {
                        $mismatches.Add("Duplicate top-level function '$name' in $($file.Name) and $($seenFunctionNames[$name])")
                    } else {
                        $seenFunctionNames[$name] = $file.Name
                    }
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
            $rootFiles = @(
                $script:PublicFiles
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psm1')
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1')
                Get-Item -Path (Join-Path $script:RepoRoot 'Invoke-IntuneHydration.ps1')
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'scripts') -Filter '*.ps1' -Recurse -File
            )

            function Get-AstReferencedIdentifier {
                param(
                    [Parameter(Mandatory)]
                    [System.Management.Automation.Language.Ast]$Node
                )

                $ids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

                foreach ($cmd in $Node.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                    $cmdName = $cmd.GetCommandName()
                    if ($cmdName) { [void]$ids.Add($cmdName) }
                }

                foreach ($str in $Node.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) {
                    if ($str.Value) { [void]$ids.Add($str.Value) }
                }

                foreach ($var in $Node.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true)) {
                    if ($var.VariablePath.IsDriveQualified -and $var.VariablePath.DriveName -eq 'function') {
                        $fnRef = $var.VariablePath.UserPath -replace '^function:', ''
                        if ($fnRef) { [void]$ids.Add($fnRef) }
                    }
                }

                return , $ids
            }

            $rootIdentifiers = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($file in $rootFiles) {
                $ast = Get-ParsedFileAst -Path $file.FullName
                foreach ($id in (Get-AstReferencedIdentifier -Node $ast)) {
                    [void]$rootIdentifiers.Add($id)
                }
            }

            $privateFuncIds = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.HashSet[string]]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $privateFuncFile = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($privateFile in $script:PrivateFiles) {
                foreach ($fn in (Get-TopLevelFunctionAst -Path $privateFile.FullName)) {
                    $privateFuncIds[$fn.Name] = Get-AstReferencedIdentifier -Node $fn.Body
                    $privateFuncFile[$fn.Name] = $privateFile.Name
                }
            }

            # Traverse reachability transitively from production entry roots so dead cycles in Private/ are caught
            $reachable = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $queue = [System.Collections.Generic.Queue[string]]::new()
            foreach ($funcName in $privateFuncIds.Keys) {
                if ($rootIdentifiers.Contains($funcName) -and $reachable.Add($funcName)) {
                    $queue.Enqueue($funcName)
                }
            }

            while ($queue.Count -gt 0) {
                $current = $queue.Dequeue()
                foreach ($ref in $privateFuncIds[$current]) {
                    if ($privateFuncIds.ContainsKey($ref) -and $reachable.Add($ref)) {
                        $queue.Enqueue($ref)
                    }
                }
            }

            $orphans = [System.Collections.Generic.List[string]]::new()
            foreach ($funcName in ($privateFuncIds.Keys | Sort-Object)) {
                if (-not $reachable.Contains($funcName)) {
                    $orphans.Add("$funcName ($($privateFuncFile[$funcName]))")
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
                    $isLookupResultUnionSwitch = @(
                        $switchNode.Clauses | Where-Object {
                            $_.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                            $_.Item1.Value -ceq 'Found'
                        }
                    ).Count -gt 0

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
                            $isLookupNotFoundVariant = $isLookupResultUnionSwitch -and
                                $cond -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
                                $cond.Value -ceq 'NotFound'
                            if (-not $isLookupNotFoundVariant) {
                                $violations.Add("$($file.Name):$($cond.Extent.StartLineNumber): switch clause $($cond.Extent.Text)")
                            }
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
                            if ($node.Static -and $node.Expression.Extent.Text -match '\[\s*(?:[\w.:]+(?:[\.:]))?OperatingSystem\s*\]$') {
                                return $true
                            }
                            if ($node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                                if ($node.Static -and $node.Member.Value -in $bannedStaticMembers) { return $true }
                                if (-not $node.Static -and $node.Member.Value -in $bannedInstanceMethods) { return $true }
                                if ($node.Static -and $node.Member.Value -eq 'GetBytes' -and $node.Expression.Extent.Text -match '\[\s*(?:[\w.:]+(?:[\.:]))?RandomNumberGenerator\s*\]$') {
                                    return $true
                                }
                            }
                        }
                        if ($node -is [System.Management.Automation.Language.MemberExpressionAst] -and
                            $node.Static -and
                            $node.Extent.Text -match '\[\s*(?:[\w.:]+(?:[\.:]))?(?:Random\s*\]::Shared|Environment\s*\]::ProcessId|Encoding\s*\]::Latin1|ReferenceEqualityComparer\s*\]::Instance)$') {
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

        It 'Should not use PowerShell 7.1+ null-conditional operators (?./?[) in module source files to preserve PowerShell 7.0 compatibility' {
            $sourceFiles = @(
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Public') -Filter '*.ps1' -File -Recurse
                Get-ChildItem -Path (Join-Path $script:RepoRoot 'Private') -Filter '*.ps1' -File -Recurse
                Get-Item -Path (Join-Path $script:RepoRoot 'IntuneHydrationKit.psm1')
                Get-Item -Path (Join-Path $script:RepoRoot 'Invoke-IntuneHydration.ps1')
            )

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $sourceFiles) {
                $ast = Get-ParsedFileAst -Path $file.FullName
                $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName).Replace('\', '/')
                foreach ($v in @(Get-NullConditionalOperatorViolation -Ast $ast -RelativePath $relPath)) {
                    $violations.Add($v)
                }
            }

            $violations | Should -BeNullOrEmpty -Because ($violations -join "`n")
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

        It 'Should send every POST that creates an object through Invoke-HydrationGraphPost' {
            # The Graph SDK resends a POST after 503 and 504, which can create a duplicate.
            # All Graph POSTs (including non-creating actions with -AllowResend) must flow through Invoke-HydrationGraphPost.
            $violations = foreach ($folder in 'Public', 'Private') {
                foreach ($file in Get-ChildItem -Path (Join-Path $script:RepoRoot $folder) -Filter '*.ps1' -File -Recurse) {
                    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
                    $ast.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst] -and
                            $node.GetCommandName() -eq 'Invoke-MgGraphRequest' -and
                            $node.Extent.Text -match '-Method\s+\W?POST'
                        }, $true) | ForEach-Object { "$($file.Name):$($_.Extent.StartLineNumber)" }
                }
            }

            $violations | Should -BeNullOrEmpty
        }

        It 'Should centralize interactive token refresh inside Private/Graph without copy-pasted RefreshToken guards' {
            $violations = [System.Collections.Generic.List[string]]::new()

            foreach ($file in $script:AllModuleFiles) {
                if ($file.Name -eq 'Update-HydrationGraphTokenIfNeeded.ps1') {
                    continue
                }

                $ast = Get-ParsedFileAst -Path $file.FullName
                $guardNodes = $ast.FindAll({
                        param($node)
                        $node -is [System.Management.Automation.Language.IfStatementAst] -and
                        $node.Extent.Text -match 'HydrationState\.RefreshToken' -and
                        $node.Extent.Text -match 'Update-HydrationGraphTokenIfNeeded'
                    }, $true)

                foreach ($guard in $guardNodes) {
                    $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName).Replace('\', '/')
                    $violations.Add("$($relPath):$($guard.Extent.StartLineNumber) duplicates RefreshToken guard around Update-HydrationGraphTokenIfNeeded; call Update-HydrationGraphTokenIfNeeded inside Private/Graph transport helpers instead")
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

            foreach ($remediationScript in @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'Templates/Remediations') -Filter '*.ps1' -File -Recurse | Sort-Object FullName)) {
                $relScriptPath = [System.IO.Path]::GetRelativePath((Join-Path $script:RepoRoot 'Templates/Remediations'), $remediationScript.FullName).Replace('\', '/')
                $scriptsToValidate["Remediation-$relScriptPath"] = Get-Content -LiteralPath $remediationScript.FullName -Raw -Encoding utf8
            }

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
            # File-scoped static enum/GUID filter interpolations with no user/template string values
            $allowedStaticFilterVars = @(
                'Public/Groups/New-IntuneStaticGroup.ps1:intuneProvisioningClientAppId'
                'Private/Groups/Invoke-GroupBatchImport.ps1:intuneProvisioningClientAppId'
                'Private/Groups/Invoke-GroupBatchImport.ps1:typeFilter'
            )

            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($file in $script:AllModuleFiles) {
                $ast = Get-ParsedFileAst -Path $file.FullName
                $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName)
                foreach ($violation in @(Get-ODataFilterViolation -Ast $ast -RelativePath $relPath -AllowedStaticVariable $allowedStaticFilterVars)) {
                    $violations.Add($violation)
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
                PSUseBOMForUnicodeEncodedFile = 0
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
                $importProp.Value.default | Should -BeOfType [bool] -Because "settings.schema.json imports.$($importProp.Name) default must be a boolean"
                $importProp.Value.default | Should -BeExactly $false -Because "settings.schema.json imports.$($importProp.Name) must default to false"
            }

            $examplePath = Join-Path $script:RepoRoot 'settings.example.json'
            { Import-HydrationSettings -Path $examplePath } | Should -Not -Throw
        }
    }

    # Each case pins one rule of Get-ODataFilterViolation that an earlier version of the guard missed.
    Context 'OData $filter= Guard Self-Tests' {
        It 'Should flag <Name>' -ForEach @(
            @{
                Name     = 'a filter value that is never encoded'
                Source   = 'function Get-Sample { param($Raw) $value = $Raw; "groups?`$filter=displayName eq ''$value''" }'
                Expected = @('embeds unencoded expression ''$value''')
            }
            @{
                Name     = 'an unencoded value next to an encoded one'
                Source   = 'function Get-Sample { param($Raw) $safe = [System.Uri]::EscapeDataString($Raw); "groups?`$filter=displayName eq ''$safe'' or mailNickname eq ''$Raw''" }'
                Expected = @('embeds unencoded expression ''$Raw''')
            }
            @{
                Name     = 'a variable that is encoded and then overwritten with a raw value'
                Source   = 'function Get-Sample { param($Raw) $value = [System.Uri]::EscapeDataString($Raw); $value = $Raw; "groups?`$filter=displayName eq ''$value''" }'
                Expected = @('embeds unencoded expression ''$value''')
            }
            @{
                Name     = 'EscapeDataString called on another type'
                Source   = 'function Get-Sample { param($Raw) $value = [MyEncoder]::EscapeDataString($Raw); "groups?`$filter=displayName eq ''$value''" }'
                Expected = @('embeds unencoded expression ''$value''')
            }
            @{
                Name     = 'EscapeDataString called on an instance'
                Source   = 'function Get-Sample { param($Raw, $Encoder) $value = $Encoder.EscapeDataString($Raw); "groups?`$filter=displayName eq ''$value''" }'
                Expected = @('embeds unencoded expression ''$value''')
            }
            @{
                Name     = 'a filter built with +'
                Source   = 'function Get-Sample { param($Raw) $value = [System.Uri]::EscapeDataString($Raw); ''groups?$filter=displayName eq '' + $value }'
                Expected = @('constructs OData $filter= via ''Plus''')
            }
            @{
                Name     = 'a filter built with -f'
                Source   = 'function Get-Sample { param($Raw) $value = [System.Uri]::EscapeDataString($Raw); ''groups?$filter=displayName eq {0}'' -f $value }'
                Expected = @('constructs OData $filter= via ''Format''')
            }
            @{
                Name     = 'an unencoded value after a subexpression that contains quotes'
                Source   = 'function Get-Sample { param($Map, $Raw) "groups?`$filter=id eq ''$([System.Uri]::EscapeDataString($Map["key"]))'' or displayName eq ''$Raw''" }'
                Expected = @('embeds unencoded expression ''$Raw''')
            }
            @{
                Name     = 'a filter without the backtick and the unencoded value after it'
                Source   = 'function Get-Sample { $raw = "x"; "groups?$filter=displayName eq ''$raw''" }'
                Expected = @('interpolates $filter as a variable', 'embeds unencoded expression ''$raw''')
            }
            @{
                Name     = 'an allowlisted variable name used in another file'
                Source   = 'function Get-Sample { param($Raw) $typeFilter = $Raw; "groups?`$filter=$typeFilter" }'
                Allowed  = @('Private/Other.ps1:typeFilter')
                Expected = @('embeds unencoded expression ''$typeFilter''')
            }
        ) {
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)
            $violations = @(Get-ODataFilterViolation -Ast $ast -RelativePath 'Private/Sample.ps1' -AllowedStaticVariable @($Allowed | Where-Object { $_ }))

            $violations.Count | Should -Be $Expected.Count -Because ($violations -join '; ')
            for ($i = 0; $i -lt $Expected.Count; $i++) {
                $violations[$i] | Should -BeLike "Private/Sample.ps1:1 $($Expected[$i])*"
            }
        }

        It 'Should accept <Name>' -ForEach @(
            @{
                Name   = 'an escaped filter whose value is encoded in a variable'
                Source = 'function Get-Sample { param($Raw) $value = [System.Uri]::EscapeDataString($Raw); "groups?`$filter=displayName eq ''$value''" }'
            }
            @{
                Name   = 'an inline call to [Uri]::EscapeDataString'
                Source = 'function Get-Sample { param($Raw) "groups?`$filter=displayName eq ''$([Uri]::EscapeDataString($Raw))''" }'
            }
            @{
                Name   = 'encoded values around a subexpression that contains quotes'
                Source = 'function Get-Sample { param($Map, $Raw) $value = [System.Uri]::EscapeDataString($Raw); "groups?`$filter=id eq ''$([System.Uri]::EscapeDataString($Map["key"]))'' or displayName eq ''$value''" }'
            }
            @{
                Name   = 'an unencoded value in a later query parameter'
                Source = 'function Get-Sample { param($Raw, $Top) $value = [System.Uri]::EscapeDataString($Raw); "groups?`$filter=displayName eq ''$value''&`$top=$Top" }'
            }
            @{
                Name   = '+ and -f in a string without a filter'
                Source = 'function Get-Sample { param($Id) (''groups/'' + $Id); (''groups/{0}'' -f $Id) }'
            }
            @{
                Name    = 'an allowlisted variable in its own file'
                Source  = 'function Get-Sample { param($Raw) $typeFilter = $Raw; "groups?`$filter=$typeFilter" }'
                Allowed = @('Private/Sample.ps1:typeFilter')
            }
        ) {
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$null)
            $violations = @(Get-ODataFilterViolation -Ast $ast -RelativePath 'Private/Sample.ps1' -AllowedStaticVariable @($Allowed | Where-Object { $_ }))

            $violations | Should -BeNullOrEmpty
        }
    }

    Context 'AI-Lint Tier-0 Hard Gates and Monotonic Baseline Ratchet' {
        BeforeAll {
            $script:ModuleFileAsts = [ordered]@{}
            foreach ($file in ($script:AllModuleFiles | Sort-Object FullName)) {
                $relPath = [System.IO.Path]::GetRelativePath($script:RepoRoot, $file.FullName).Replace('\', '/')
                $script:ModuleFileAsts[$relPath] = Get-ParsedFileAst -Path $file.FullName
            }

            $baselinePath = Join-Path $PSScriptRoot 'ai-lint-baseline.json'
            $script:AiLintBaseline = Get-Content -LiteralPath $baselinePath -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable
        }

        It 'Should have zero violations for Tier-0 AI-lint rule <RuleName>' -ForEach @(
            @{ RuleName = 'Measure-UntypedParameter' }
            @{ RuleName = 'Measure-NoEmptyCatchBlock' }
            @{ RuleName = 'Measure-SwitchExhaustiveness' }
            @{ RuleName = 'Measure-UnionSwitchExhaustiveness' }
            @{ RuleName = 'Measure-RetryTimeoutMagicNumber' }
            @{ RuleName = 'Measure-GraphTransportBoundary' }
        ) {
            $violations = [System.Collections.Generic.List[string]]::new()
            foreach ($entry in $script:ModuleFileAsts.GetEnumerator()) {
                foreach ($diag in @(& $RuleName -ScriptBlockAst $entry.Value)) {
                    $violations.Add("$($entry.Key):$($diag.Extent.StartLineNumber) $($diag.Message)")
                }
            }

            $violations | Should -BeNullOrEmpty -Because ($violations -join "`n")
        }

        It 'Should have zero single-caller trivial pass-through wrappers in Private/' {
            $wrappers = @(Find-SingleCallerPassThroughWrappers -RepoRoot $script:RepoRoot)
            $formatted = @($wrappers | ForEach-Object { "$($_.File):$($_.Line) $($_.FunctionName) (caller: $($_.CallerFile))" })

            $formatted | Should -BeNullOrEmpty -Because ($formatted -join "`n")
        }

        It 'Should enforce Measure-BooleanFlagSoup with explicit allowlist only' {
            $allowedFlagSoupFunctions = @(
                'Invoke-IntuneHydration'
            )
            $violations = [System.Collections.Generic.List[string]]::new()

            foreach ($entry in $script:ModuleFileAsts.GetEnumerator()) {
                foreach ($diag in @(Measure-BooleanFlagSoup -ScriptBlockAst $entry.Value)) {
                    $fnName = if ($diag.Message -match "Function '([^']+)'") { $Matches[1] } else { '' }
                    if ($fnName -notin $allowedFlagSoupFunctions) {
                        $violations.Add("$($entry.Key):$($diag.Extent.StartLineNumber) $($diag.Message)")
                    }
                }
            }

            $violations | Should -BeNullOrEmpty -Because ($violations -join "`n")
        }

        It 'Should keep Tests/ai-lint-baseline.json thresholds and rule keys synchronized with AiLintRules config' {
            $config = Get-AiLintConfig
            $script:AiLintBaseline.schemaVersion | Should -Be 1
            [int]$script:AiLintBaseline.thresholds.maxCognitiveComplexity | Should -Be $config.MaxCognitiveComplexity
            [int]$script:AiLintBaseline.thresholds.maxNestingDepth | Should -Be $config.MaxNestingDepth
            [int]$script:AiLintBaseline.thresholds.maxFunctionLines | Should -Be $config.MaxFunctionLines

            $expectedRatchetRules = @(
                'Measure-CognitiveComplexity'
                'Measure-DynamicDomainAddMember'
                'Measure-MaxFunctionLines'
                'Measure-MaxNestingDepth'
                'Measure-ScriptScopeStateMutation'
            )
            @($script:AiLintBaseline.rules.Keys | Sort-Object) | Should -Be $expectedRatchetRules
        }

        It 'Should enforce monotonic baseline ratchet for <RuleName>' -ForEach @(
            @{ RuleName = 'Measure-ScriptScopeStateMutation' }
            @{ RuleName = 'Measure-DynamicDomainAddMember' }
            @{ RuleName = 'Measure-MaxNestingDepth' }
            @{ RuleName = 'Measure-CognitiveComplexity' }
            @{ RuleName = 'Measure-MaxFunctionLines' }
        ) {
            $script:AiLintBaseline.rules.ContainsKey($RuleName) | Should -BeTrue -Because "Tests/ai-lint-baseline.json must declare '$RuleName'"

            $actualCounts = Get-AiLintRuleActualMap -RuleName $RuleName -ModuleFileAsts $script:ModuleFileAsts

            $baselineCeilings = @{}
            foreach ($k in $script:AiLintBaseline.rules[$RuleName].Keys) {
                $baselineCeilings[$k] = [int]$script:AiLintBaseline.rules[$RuleName][$k]
            }

            $ratchetFailures = @(Test-AiLintBaselineRatchet `
                    -RuleName $RuleName `
                    -ActualCountsByFile $actualCounts `
                    -BaselineCeilingsByFile $baselineCeilings)

            $ratchetFailures | Should -BeNullOrEmpty -Because ($ratchetFailures -join "`n")
        }

        It 'Should not weaken or expand Tests/ai-lint-baseline.json relative to the base branch' {
            $check = Invoke-AiLintBaseBranchBaselineCheck `
                -RepoRoot $script:RepoRoot `
                -HeadBaseline $script:AiLintBaseline

            if ($check.Status -eq 'Skipped') {
                Set-ItResult -Skipped -Because $check.Reason
                return
            }

            $check.Status | Should -Be 'Passed' -Because ($check.Failures -join "`n")
            $check.Failures | Should -BeNullOrEmpty -Because ($check.Failures -join "`n")
        }
    }

    Context 'AI-Lint Guardrail Self-Tests' {
        BeforeAll {
            function Invoke-AiLintRuleFixture {
                param(
                    [Parameter(Mandatory)]
                    [string]$Source,

                    [Parameter(Mandatory)]
                    [string]$RuleName,

                    [Parameter()]
                    [string]$FilePath = 'Private/Sample/Test-Sample.ps1'
                )

                $tokens = $null
                $parseErrors = $null
                $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, $FilePath, [ref]$tokens, [ref]$parseErrors)
                if (@($parseErrors).Count -gt 0) {
                    throw "Fixture failed to parse: $(($parseErrors | ForEach-Object { $_.Message }) -join '; ')"
                }
                return @(& $RuleName -ScriptBlockAst $ast)
            }
        }

        It 'Measure-CognitiveComplexity and Measure-MaxNestingDepth: flags complex deeply nested function and accepts flat guard clauses' {
            $bad = @'
function Test-Complex {
    param([int[]]$Items, [bool]$Flag)
    foreach ($x in $Items) {
        if ($x -gt 0) {
            if ($Flag) {
                for ($i = 0; $i -lt $x; $i++) {
                    if ($i % 2 -eq 0 -and $x -lt 100 -or $i -eq 5) {
                        try {
                            if ($i -gt 1) { Write-Output $i }
                        } catch {
                            Write-Warning $_
                        }
                    }
                }
            }
        }
    }
}
'@
            $good = @'
function Test-Simple {
    param([int[]]$Items, [bool]$Flag)
    if (-not $Flag) { return }
    foreach ($x in $Items) {
        if ($x -le 0) { continue }
        Write-Output $x
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-CognitiveComplexity').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-MaxNestingDepth').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-CognitiveComplexity').Count | Should -Be 0
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-MaxNestingDepth').Count | Should -Be 0
        }

        It 'Measure-CognitiveComplexity and Measure-MaxNestingDepth: count control flow nested inside hashtable values and command-argument subexpressions' {
            $nestedInHashAndArg = @'
function Test-HiddenNesting {
    param([int]$A, [int]$B, [int]$C, [int]$D, [int]$E)
    $map = @{
        Result = if ($A -gt 0) {
            if ($B -gt 0) {
                if ($C -gt 0) {
                    if ($D -gt 0) {
                        if ($E -gt 0) { 'deep' }
                    }
                }
            }
        }
    }
    Write-Output $(if ($A -gt 0) {
        if ($B -gt 0) {
            if ($C -gt 0) {
                if ($D -gt 0) {
                    if ($E -gt 0) { $map.Result }
                }
            }
        }
    })
}
'@
            (Invoke-AiLintRuleFixture -Source $nestedInHashAndArg -RuleName 'Measure-CognitiveComplexity').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $nestedInHashAndArg -RuleName 'Measure-MaxNestingDepth').Count | Should -Be 1
        }

        It 'Measure-CognitiveComplexity: counts logical operator sequences in assignments, returns, and arguments without double-counting branch conditions' {
            $exprLogicalAst = [System.Management.Automation.Language.Parser]::ParseInput(@'
function Test-LogicalExpressions {
    param([bool]$A, [bool]$B, [bool]$C, [bool]$D)
    $x = $A -and $B -or $C
    Write-Output ($A -and $B -and $C)
    if ($A -and $B -or $C) {
        return ($B -or $C -and $D)
    }
    return $x
}
'@, 'Private/Sample/Test-LogicalExpressions.ps1', [ref]$null, [ref]$null)
            $fnAst = $exprLogicalAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
            $metrics = Get-FunctionMetrics -FunctionAst $fnAst
            # Breakdown:
            # $x = $A -and $B -or $C          -> +2 (and, or)
            # Write-Output ($A -and $B -and $C)-> +1 (and chain)
            # if ($A -and $B -or $C)          -> +1 (if) + 2 (and, or) = +3 (NOT double-counted)
            # return ($B -or $C -and $D)      -> +2 (or, and)
            # Total = 8
            $metrics.CognitiveComplexity | Should -Be 8
        }

        It 'Measure-MaxFunctionLines: flags oversized function and accepts concise or here-string-only function' {
            $bodyLines = (1..130 | ForEach-Object { "    `$v$_ = $_" }) -join "`n"
            $bad = "function Test-GodFunction {`n    param([int]`$Seed)`n$bodyLines`n    return `$Seed`n}"
            $hereStringLines = (1..130 | ForEach-Object { "line $_" }) -join "`n"
            $good = "function Test-TemplateBuilder {`n    param([string]`$Name)`n    return @'`n$hereStringLines`n'@`n}"

            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-MaxFunctionLines').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-MaxFunctionLines').Count | Should -Be 0
        }

        It 'Find-SingleCallerPassThroughWrappers: flags trivial single-caller wrapper and ignores branching or multi-caller helpers' {
            $tempRepo = Join-Path ([System.IO.Path]::GetTempPath()) ("ihk-ailint-wrap-" + [guid]::NewGuid().ToString('N'))
            New-Item -Path (Join-Path $tempRepo 'Public'), (Join-Path $tempRepo 'Private') -ItemType Directory -Force | Out-Null
            try {
                Set-Content -Path (Join-Path $tempRepo 'Private/Invoke-FakeWrapper.ps1') -Value @'
function Invoke-FakeWrapper {
    param([string]$Uri)
    return Invoke-HydrationGraphRequest -Method GET -Uri $Uri
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Invoke-AliasCaptureWrapper.ps1') -Value @'
function Invoke-AliasCaptureWrapper {
    param([string]$Uri)
    $targetUri = $Uri
    $result = Invoke-HydrationGraphRequest -Method GET -Uri $targetUri
    return $result
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Get-RealHelper.ps1') -Value @'
function Get-RealHelper {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return 'default' }
    return $Name.Trim()
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Format-SharedHelper.ps1') -Value @'
function Format-SharedHelper {
    param([string]$Value)
    return $Value.ToUpperInvariant()
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Convert-TransformedHelper.ps1') -Value @'
function Convert-TransformedHelper {
    param([string]$Value)
    $trimmed = $Value.Trim()
    return Write-Output $trimmed
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Invoke-DoLoopHelper.ps1') -Value @'
function Invoke-DoLoopHelper {
    param([int]$Max)
    $i = 0
    do { $i++ } while ($i -lt $Max)
    return Write-Output $i
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Private/Invoke-TernaryHelper.ps1') -Value @'
function Invoke-TernaryHelper {
    param([string]$Value)
    return Write-Output ($Value ? $Value : 'fallback')
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Public/Invoke-CallerA.ps1') -Value @'
function Invoke-CallerA {
    $a = Invoke-FakeWrapper -Uri 'users'
    $a2 = Invoke-AliasCaptureWrapper -Uri 'groups'
    $b = Get-RealHelper -Name 'x'
    $c = Format-SharedHelper -Value 'y'
    $d = Convert-TransformedHelper -Value 'z'
    $e = Invoke-DoLoopHelper -Max 2
    $f = Invoke-TernaryHelper -Value 'w'
    return "$a$a2$b$c$d$e$f"
}
'@
                Set-Content -Path (Join-Path $tempRepo 'Public/Invoke-CallerB.ps1') -Value @'
function Invoke-CallerB {
    return Format-SharedHelper -Value 'z'
}
'@
                $found = @(Find-SingleCallerPassThroughWrappers -RepoRoot $tempRepo)
                $found.Count | Should -Be 2
                @($found.FunctionName | Sort-Object) | Should -Be @('Invoke-AliasCaptureWrapper', 'Invoke-FakeWrapper')
            } finally {
                Remove-Item -Path $tempRepo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        It 'Measure-SwitchExhaustiveness: flags missing ValidateSet/discriminator branches and accepts exhaustive switches' {
            $badValidateSet = @'
function Invoke-Op {
    param(
        [ValidateSet('Create', 'Update', 'Delete')]
        [string]$Operation
    )
    switch ($Operation) {
        'Create' { 'c' }
        'Update' { 'u' }
    }
}
'@
            $badDiscriminator = @'
function Resolve-Platform {
    param([string]$Platform)
    switch ($Platform) {
        'Windows' { 'win' }
        'macOS'   { 'mac' }
    }
}
'@
            $good = @'
function Invoke-Op {
    param(
        [ValidateSet('Create', 'Delete')]
        [string]$Operation,
        [string]$Platform
    )
    switch ($Operation) {
        'Create' { 'c' }
        'Delete' { 'd' }
    }
    switch ($Platform) {
        'Windows' { 'win' }
        default   { throw "Unsupported platform: $Platform" }
    }
}
'@
            $res1 = Invoke-AiLintRuleFixture -Source $badValidateSet -RuleName 'Measure-SwitchExhaustiveness'
            $res1.Count | Should -Be 1
            $res1[0].Message | Should -Match 'Delete'
            (Invoke-AiLintRuleFixture -Source $badDiscriminator -RuleName 'Measure-SwitchExhaustiveness').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-SwitchExhaustiveness').Count | Should -Be 0

            $badDotNetEnum = @'
function Format-Color {
    param([ConsoleColor]$Color)
    switch ($Color) {
        ([ConsoleColor]::Red) { 'r' }
        'Blue' { 'b' }
    }
}
'@
            $badLocalEnum = @'
enum HydrationStep {
    Groups
    Baselines
    Apps
}
function Invoke-Step {
    param([HydrationStep]$Step)
    switch ($Step) {
        'Groups' { 1 }
        'Baselines' { 2 }
    }
}
'@
            $goodLocalEnum = @'
enum HydrationStep {
    Groups
    Baselines
}
function Invoke-Step {
    param([HydrationStep]$Step)
    switch ($Step) {
        ([HydrationStep]::Groups) { 1 }
        ([HydrationStep]::Baselines) { 2 }
    }
}
'@
            $dotNetEnumRes = Invoke-AiLintRuleFixture -Source $badDotNetEnum -RuleName 'Measure-SwitchExhaustiveness'
            $dotNetEnumRes.Count | Should -Be 1
            $dotNetEnumRes[0].Message | Should -Match "enum 'ConsoleColor'"
            $dotNetEnumRes[0].Message | Should -Not -Match '\bRed\b'

            $localEnumRes = Invoke-AiLintRuleFixture -Source $badLocalEnum -RuleName 'Measure-SwitchExhaustiveness'
            $localEnumRes.Count | Should -Be 1
            $localEnumRes[0].Message | Should -Match 'Apps'

            (Invoke-AiLintRuleFixture -Source $goodLocalEnum -RuleName 'Measure-SwitchExhaustiveness').Count | Should -Be 0
        }

        It 'Measure-UnionSwitchExhaustiveness: accepts complete switches and flags missing, unknown, duplicate, dynamic, swallowed-by-default, and auto-detected union switches' {
            $completeAnnotated = @'
function Invoke-CompleteSwitch {
    param([PSCustomObject]$Decision)
    # exhaustive: DeleteDecision
    switch ($Decision.Kind) {
        'Delete'                  { 'delete' }
        'NeedsMarkerVerification' { 'verify' }
        'Skip'                    { 'skip' }
        'VerificationFailed'      { 'fail' }
        default                   { throw "Unexpected: $($Decision.Kind)" }
    }
}
'@
            $completeAutoDetected = @'
function Invoke-AutoDetected {
    param(
        [PSTypeName('IntuneHydrationKit.AuthSession')]
        [PSCustomObject]$Session
    )
    switch ($Session.Kind) {
        'Disconnected'   { 0 }
        'Interactive'    { 1 }
        'AppOnly'        { 2 }
        'DelegatedToken' { 3 }
    }
}
'@
            $missingAutoFromFactory = @'
function Invoke-MissingAuto {
    param([string]$Name)
    $decision = Resolve-HydrationDeleteDecision -Name $Name
    switch ($decision.Kind) {
        'Delete'                  { 'delete' }
        'NeedsMarkerVerification' { 'verify' }
        'Skip'                    { 'skip' }
    }
}
'@
            $typoAndDuplicate = @'
function Invoke-TypoAndDup {
    param([PSCustomObject]$Outcome)
    # exhaustive: HydrationOutcome
    switch ($Outcome.outcome) {
        'created'        { 1 }
        'created'        { 2 }
        'updated'        { 3 }
        'deleted'        { 4 }
        'would-create'   { 5 }
        'would-delete'   { 6 }
        'skipped-exists' { 7 }
        'skipped-gated'  { 8 }
        'skipped-in-use' { 9 }
        'skipped-other'  { 10 }
        'failed'         { 11 }
    }
}
'@
            $swallowedByDefault = @'
function Invoke-SwallowedByDefault {
    param([PSCustomObject]$Lookup)
    # exhaustive: LookupResult
    switch ($Lookup.Kind) {
        'Found'    { 'ok' }
        'NotFound' { 'miss' }
        default    { 'swallowed Failed!' }
    }
}
'@
            $dynamicAndUnknownUnion = @'
function Invoke-DynamicAndUnknown {
    param([PSCustomObject]$Lookup, [string]$DynamicVariant)
    # exhaustive: LookupResult
    switch ($Lookup.Kind) {
        $DynamicVariant { 'dyn' }
        'Found'         { 'ok' }
        'NotFound'      { 'miss' }
        'Failed'        { 'fail' }
    }
    # exhaustive: NonExistentUnion
    switch ($Lookup.Kind) {
        'Found' { 'ok' }
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $completeAnnotated -RuleName 'Measure-UnionSwitchExhaustiveness').Count | Should -Be 0
            (Invoke-AiLintRuleFixture -Source $completeAutoDetected -RuleName 'Measure-UnionSwitchExhaustiveness').Count | Should -Be 0

            $autoMissingRes = Invoke-AiLintRuleFixture -Source $missingAutoFromFactory -RuleName 'Measure-UnionSwitchExhaustiveness'
            $autoMissingRes.Count | Should -Be 1
            $autoMissingRes[0].Message | Should -Match 'VerificationFailed'

            $typoDupRes = Invoke-AiLintRuleFixture -Source $typoAndDuplicate -RuleName 'Measure-UnionSwitchExhaustiveness'
            $typoDupRes.Count | Should -Be 3
            ($typoDupRes.Message -join "`n") | Should -Match "Duplicate variant 'created'"
            ($typoDupRes.Message -join "`n") | Should -Match "Unknown variant 'skipped-in-use'"
            ($typoDupRes.Message -join "`n") | Should -Match 'skipped-inuse'

            $swallowedRes = Invoke-AiLintRuleFixture -Source $swallowedByDefault -RuleName 'Measure-UnionSwitchExhaustiveness'
            $swallowedRes.Count | Should -Be 1
            $swallowedRes[0].Message | Should -Match 'Failed'
            $swallowedRes[0].Message | Should -Match 'hasDefault=True'

            $dynUnknownRes = Invoke-AiLintRuleFixture -Source $dynamicAndUnknownUnion -RuleName 'Measure-UnionSwitchExhaustiveness'
            $dynUnknownRes.Count | Should -Be 2
            ($dynUnknownRes.Message -join "`n") | Should -Match 'Non-literal clause'
            ($dynUnknownRes.Message -join "`n") | Should -Match "Unknown closed union 'NonExistentUnion'"

            # Auto-detect Select-HydrationExistingMatch -AsLookupResult, but NOT without -AsLookupResult or nested inside arguments
            $selectAsLookupMissing = @'
function Invoke-SelectLookup {
    param([object[]]$Items)
    $r = Select-HydrationExistingMatch -Candidates $Items -Name 'Test' -AsLookupResult
    switch ($r.Kind) {
        'Found' { $r.Item }
    }
}
'@
            $selectPlainAndNested = @'
function Invoke-NestedFactoryNonUnion {
    param([object[]]$Items)
    $plain = Select-HydrationExistingMatch -Candidates $Items -Name 'Test'
    switch ($plain.Kind) {
        'RootCA' { 1 }
    }
    $nested = Get-Foo -Seed (New-HydrationLookupResult -Kind NotFound).Kind
    switch ($nested.Kind) {
        'RootCA' { 2 }
    }
}
'@
            $orphanedAnnotation = @'
function Invoke-OrphanedAnnotation {
    param([string]$Value)
    # exhaustive: DeleteDecision
    Write-Verbose $Value
}
'@
            $selectRes = Invoke-AiLintRuleFixture -Source $selectAsLookupMissing -RuleName 'Measure-UnionSwitchExhaustiveness'
            $selectRes.Count | Should -Be 1
            $selectRes[0].Message | Should -Match 'NotFound, Failed'

            (Invoke-AiLintRuleFixture -Source $selectPlainAndNested -RuleName 'Measure-UnionSwitchExhaustiveness').Count | Should -Be 0

            $orphanRes = Invoke-AiLintRuleFixture -Source $orphanedAnnotation -RuleName 'Measure-UnionSwitchExhaustiveness'
            $orphanRes.Count | Should -Be 1
            $orphanRes[0].Message | Should -Match "Orphaned '# exhaustive:' annotation"

            # Nested function assignments must not overwrite outer function variable union mappings
            $nestedFnIsolation = @'
function Invoke-OuterDelete {
    param([string]$Name)
    $decision = Resolve-HydrationDeleteDecision -Name $Name
    function Get-InnerLookup {
        $decision = New-HydrationLookupResult -Kind NotFound -QueriedName $Name
        return $decision
    }
    switch ($decision.Kind) {
        'Delete'                  { 'delete' }
        'NeedsMarkerVerification' { 'verify' }
        'Skip'                    { 'skip' }
        'VerificationFailed'      { 'fail' }
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $nestedFnIsolation -RuleName 'Measure-UnionSwitchExhaustiveness').Count | Should -Be 0

            # Auto-detect IntuneHydrationKit.HydrationResult / New-HydrationResult on .Action without annotation
            $hydrationResultAutoMissing = @'
function Invoke-ResultActionSwitch {
    param(
        [PSTypeName('IntuneHydrationKit.HydrationResult')]
        [PSCustomObject]$Result
    )
    switch ($Result.Action) {
        'Created' { 'ok' }
        'Failed'  { 'err' }
    }
}
function Invoke-ResultFromFactoryMissing {
    $res = New-HydrationResult -Name 'Test' -Action 'Created' -Status 'OK'
    switch ($res.Action) {
        'Created' { 'ok' }
    }
}
'@
            $resultAutoRes = Invoke-AiLintRuleFixture -Source $hydrationResultAutoMissing -RuleName 'Measure-UnionSwitchExhaustiveness'
            $resultAutoRes.Count | Should -Be 2
            ($resultAutoRes[0].Message) | Should -Match "closed union 'HydrationResultAction'"
            ($resultAutoRes[1].Message) | Should -Match "closed union 'HydrationResultAction'"

            # Boolean comparison condition like ($Decision.Kind -eq 'Delete') must NOT trigger union variant checking
            $booleanConditionSwitch = @'
function Invoke-BooleanCondition {
    param(
        [PSTypeName('IntuneHydrationKit.DeleteDecision')]
        [PSCustomObject]$Decision
    )
    switch ($Decision.Kind -eq 'Delete') {
        $true  { 'yes' }
        $false { 'no' }
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $booleanConditionSwitch -RuleName 'Measure-UnionSwitchExhaustiveness').Count | Should -Be 0
        }

        It 'Get-NullConditionalOperatorViolation: flags ?. and ?[ operators and accepts explicit null checks' {
            $badAst = [System.Management.Automation.Language.Parser]::ParseInput(@'
function Test-Ps71Only {
    param([object]$Item, [object[]]$Items)
    $a = ${Item}?.id
    $b = ${Items}?[0]
    return @($a, $b)
}
'@, 'Private/Sample/Test-Ps71Only.ps1', [ref]$null, [ref]$null)
            $goodAst = [System.Management.Automation.Language.Parser]::ParseInput(@'
function Test-Ps70Safe {
    param([object]$Item, [object[]]$Items)
    $a = if ($null -ne $Item) { $Item.id } else { $null }
    $b = if ($null -ne $Items -and $Items.Count -gt 0) { $Items[0] } else { $null }
    return @($a, $b)
}
'@, 'Private/Sample/Test-Ps70Safe.ps1', [ref]$null, [ref]$null)

            $badHits = @(Get-NullConditionalOperatorViolation -Ast $badAst -RelativePath 'Private/Sample/Test-Ps71Only.ps1')
            $badHits.Count | Should -Be 2
            ($badHits -join "`n") | Should -Match 'null-conditional operator'
            (Get-NullConditionalOperatorViolation -Ast $goodAst -RelativePath 'Private/Sample/Test-Ps70Safe.ps1').Count | Should -Be 0
        }

        It 'Measure-UntypedParameter and Measure-DynamicDomainAddMember: flag violations and accept typed explicit schemas' {
            $bad = @'
function New-BadDomainObj {
    param($Name, [string]$Id)
    $result = [pscustomobject]@{ Name = $Name; Id = $Id }
    $result | Add-Member -NotePropertyName 'Extra' -NotePropertyValue 'x'
    return $result
}
'@
            $good = @'
function New-GoodDomainObj {
    param([string]$Name, [string]$Id, [switch]$Force)
    return [pscustomobject]@{ Name = $Name; Id = $Id; Force = $Force.IsPresent }
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-UntypedParameter').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-DynamicDomainAddMember').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-UntypedParameter').Count | Should -Be 0
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-DynamicDomainAddMember').Count | Should -Be 0
        }

        It 'Measure-NoEmptyCatchBlock: flags empty and silent-swallow catch blocks and accepts logged/rethrown catches' {
            $bad = @'
function Invoke-Risky {
    try { 1 / 0 } catch { }
    try { 1 / 0 } catch {
        # ignored
    }
    try { 1 / 0 } catch { return $null }
}
'@
            $good = @'
function Invoke-Safe {
    try { 1 / 0 } catch {
        Write-Verbose "Failed: $($_.Exception.Message)"
        return $null
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-NoEmptyCatchBlock').Count | Should -Be 3
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-NoEmptyCatchBlock').Count | Should -Be 0
        }

        It 'Measure-ScriptScopeStateMutation: flags writes, typed writes, increments, collection mutations, Set-Variable -Scope Script, and spoofed owner paths; allows reads and exact approved owners' {
            $bad = @'
function Set-RogueState {
    param([string]$Value)
    $script:ImportPrefix = $Value
    [int]$script:TypedCounter = 1
    $script:HydrationState['TenantId'] = $Value
    $script:Counter++
    $script:HydrationState.Errors.Add($Value)
    Set-Variable -Name 'ImportPrefix' -Value $Value -Scope Script
}
'@
            $readOnly = @'
function Get-Prefix {
    return $script:ImportPrefix
}
'@
            $ownerWrite = @'
function Set-HydrationConnectionState {
    param([string]$TenantId)
    $script:HydrationState['TenantId'] = $TenantId
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-ScriptScopeStateMutation' -FilePath 'Private/Imports/Rogue.ps1').Count | Should -Be 6
            (Invoke-AiLintRuleFixture -Source $ownerWrite -RuleName 'Measure-ScriptScopeStateMutation' -FilePath 'Private/Imports/Set-HydrationConnectionState.ps1').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $readOnly -RuleName 'Measure-ScriptScopeStateMutation' -FilePath 'Private/Imports/Reader.ps1').Count | Should -Be 0
            (Invoke-AiLintRuleFixture -Source $ownerWrite -RuleName 'Measure-ScriptScopeStateMutation' -FilePath 'Private/Auth/Set-HydrationConnectionState.ps1').Count | Should -Be 0
        }

        It 'Measure-GraphTransportBoundary and Measure-RetryTimeoutMagicNumber: flag leaky transport/aliases/magic numbers/ranges/method timeouts and accept clean transport/constants' {
            $bad = @'
function Invoke-LeakyCaller {
    param([string]$Uri, [object]$Process)
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        Start-Sleep -Seconds:3
        Start-Sleep '4'
        $null = Invoke-MgGraphRequest -Method GET -Uri $Uri
        $null = Microsoft.Graph.Authentication\Invoke-MgGraphRequest -Method GET -Uri $Uri
        $null = Invoke-MgRestMethod -Method GET -Uri $Uri
        $null = Invoke-RestMethod -Uri $Uri -TimeoutSec:30
    }
    foreach ($attempt in 1..5) {
        $null = $Process.WaitForExit(2000)
    }
}
'@
            $good = @'
function Invoke-Transport {
    param([string]$Uri, [object]$Process, [int]$MaxRetries = 3, [int]$DelaySeconds = 2, [int]$ExitTimeoutMs = 2000)
    $retryStatusCode = 400
    if ($retryStatusCode -eq 400) { Write-Verbose 'status check' }
    for ($attempt = 0; $attempt -lt $MaxRetries; $attempt++) {
        Start-Sleep -Seconds $DelaySeconds
        $null = Invoke-MgGraphRequest -Method GET -Uri $Uri
    }
    foreach ($attempt in 1..$MaxRetries) {
        $null = $Process.WaitForExit($ExitTimeoutMs)
    }
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-GraphTransportBoundary' -FilePath 'Public/Imports/Leaky.ps1').Count | Should -Be 3
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-GraphTransportBoundary' -FilePath 'Public/Imports/Private/Graph/Invoke-Leaky.ps1').Count | Should -Be 3
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-RetryTimeoutMagicNumber' -FilePath 'Public/Imports/Leaky.ps1').Count | Should -Be 6
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-GraphTransportBoundary' -FilePath 'Private/Graph/Invoke-Transport.ps1').Count | Should -Be 0
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-RetryTimeoutMagicNumber' -FilePath 'Private/Graph/Invoke-Transport.ps1').Count | Should -Be 0
        }

        It 'Measure-BooleanFlagSoup: flags >4 boolean/switch parameters and accepts <=4' {
            $bad = @'
function Invoke-FlagSoup {
    param([switch]$A, [switch]$B, [switch]$C, [bool]$D, [bool]$E)
    return $A.IsPresent
}
'@
            $good = @'
function Invoke-CleanFlags {
    param([string]$Mode, [switch]$Force, [switch]$WhatIf)
    return $Mode
}
'@
            (Invoke-AiLintRuleFixture -Source $bad -RuleName 'Measure-BooleanFlagSoup').Count | Should -Be 1
            (Invoke-AiLintRuleFixture -Source $good -RuleName 'Measure-BooleanFlagSoup').Count | Should -Be 0
        }

        It 'Test-AiLintBaselineRatchet and Get-AiLintRuleActualMap: enforce exact per-function metric ceilings and reject growth or stale ceilings' {
            $baseline = @{
                'Private/LegacyA.ps1::Invoke-LegacyA' = 22
                'Private/LegacyB.ps1::Invoke-LegacyB' = 18
            }

            (Test-AiLintBaselineRatchet -RuleName 'Measure-CognitiveComplexity' -ActualCountsByFile @{
                'Private/LegacyA.ps1::Invoke-LegacyA' = 22
                'Private/LegacyB.ps1::Invoke-LegacyB' = 18
            } -BaselineCeilingsByFile $baseline) | Should -BeNullOrEmpty

            $unlisted = @(Test-AiLintBaselineRatchet -RuleName 'Measure-CognitiveComplexity' -ActualCountsByFile @{
                'Private/LegacyA.ps1::Invoke-LegacyA' = 22
                'Private/LegacyB.ps1::Invoke-LegacyB' = 18
                'Private/LegacyA.ps1::Invoke-SecondBad' = 19
            } -BaselineCeilingsByFile $baseline)
            $unlisted.Count | Should -Be 1
            $unlisted[0] | Should -Match 'Invoke-SecondBad'

            $exceeded = @(Test-AiLintBaselineRatchet -RuleName 'Measure-CognitiveComplexity' -ActualCountsByFile @{
                'Private/LegacyA.ps1::Invoke-LegacyA' = 23
                'Private/LegacyB.ps1::Invoke-LegacyB' = 18
            } -BaselineCeilingsByFile $baseline)
            $exceeded.Count | Should -Be 1
            $exceeded[0] | Should -Match 'exceeding baseline ceiling'

            $stale = @(Test-AiLintBaselineRatchet -RuleName 'Measure-CognitiveComplexity' -ActualCountsByFile @{
                'Private/LegacyA.ps1::Invoke-LegacyA' = 20
            } -BaselineCeilingsByFile $baseline)
            $stale.Count | Should -Be 2
            ($stale -join '; ') | Should -Match 'stale baseline ceiling'

            $sampleAst = [System.Management.Automation.Language.Parser]::ParseInput(@'
function Invoke-SampleHeavy {
    param([int]$A, [int]$B, [int]$C, [int]$D, [int]$E)
    if ($A -gt 0) {
        if ($B -gt 0) {
            if ($C -gt 0) {
                if ($D -gt 0) {
                    if ($E -gt 0) { Write-Output 'deep' }
                }
            }
        }
    }
}
'@, 'Private/Sample/Invoke-SampleHeavy.ps1', [ref]$null, [ref]$null)
            $depthMap = Get-AiLintRuleActualMap -RuleName 'Measure-MaxNestingDepth' -ModuleFileAsts @{
                'Private/Sample/Invoke-SampleHeavy.ps1' = $sampleAst
            }
            $depthMap['Private/Sample/Invoke-SampleHeavy.ps1::Invoke-SampleHeavy'] | Should -Be 5
        }

        It 'Test-AiLintBaselineMonotonicity: allows identical or strictly lowered baselines and rejects added entries, added rules, or raised ceilings/thresholds' {
            $base = @{
                thresholds = @{
                    maxCognitiveComplexity = 15
                    maxNestingDepth        = 4
                    maxFunctionLines       = 120
                }
                rules      = @{
                    'Measure-CognitiveComplexity' = @{
                        'Private/A.ps1::Invoke-A' = 25
                        'Private/B.ps1::Invoke-B' = 19
                    }
                }
            }

            # Identical or lowered/removed entries must pass
            $lowered = @{
                thresholds = @{
                    maxCognitiveComplexity = 15
                    maxNestingDepth        = 4
                    maxFunctionLines       = 120
                }
                rules      = @{
                    'Measure-CognitiveComplexity' = @{
                        'Private/A.ps1::Invoke-A' = 20
                    }
                }
            }
            (Test-AiLintBaselineMonotonicity -BaseBaseline $base -HeadBaseline $lowered) | Should -BeNullOrEmpty

            # Raised ceiling, added entry, added rule, and weakened threshold must all fail
            $regressed = @{
                thresholds = @{
                    maxCognitiveComplexity = 20
                    maxNestingDepth        = 4
                    maxFunctionLines       = 120
                }
                rules      = @{
                    'Measure-CognitiveComplexity' = @{
                        'Private/A.ps1::Invoke-A' = 26
                        'Private/B.ps1::Invoke-B' = 19
                        'Private/C.ps1::Invoke-C' = 17
                    }
                    'Measure-NewSneakyRule'       = @{
                        'Private/A.ps1' = 1
                    }
                }
            }
            $failures = @(Test-AiLintBaselineMonotonicity -BaseBaseline $base -HeadBaseline $regressed)
            $failures.Count | Should -Be 4
            ($failures -join "`n") | Should -Match "threshold 'maxCognitiveComplexity' increased"
            ($failures -join "`n") | Should -Match "raised ceiling for 'Private/A.ps1::Invoke-A'"
            ($failures -join "`n") | Should -Match "added new entry 'Private/C.ps1::Invoke-C'"
            ($failures -join "`n") | Should -Match "added new rule 'Measure-NewSneakyRule'"
        }

        It 'Invoke-AiLintBaseBranchBaselineCheck: fails in PR CI when merge-base is missing, skips locally when base ref is absent, and enforces monotonicity when base has baseline' {
            $tempRepo = Join-Path ([System.IO.Path]::GetTempPath()) ("ihk-ailint-git-" + [guid]::NewGuid().ToString('N'))
            New-Item -Path (Join-Path $tempRepo 'Tests') -ItemType Directory -Force | Out-Null
            try {
                & git -C $tempRepo init -q -b feature-only
                & git -C $tempRepo config user.email 'test@example.com'
                & git -C $tempRepo config user.name 'Test'

                $baseObj = @{
                    schemaVersion = 1
                    thresholds    = @{ maxCognitiveComplexity = 15; maxNestingDepth = 4; maxFunctionLines = 120 }
                    rules         = @{
                        'Measure-CognitiveComplexity' = @{
                            'Private/A.ps1::Invoke-A' = 25
                        }
                    }
                }
                Set-Content -Path (Join-Path $tempRepo 'Tests/ai-lint-baseline.json') -Value ($baseObj | ConvertTo-Json -Depth 10)
                & git -C $tempRepo add -A
                & git -C $tempRepo commit -q -m 'base commit'

                # 1. PR CI (GITHUB_BASE_REF set) with missing base ref MUST FAIL (not silently pass)
                $ciMissing = Invoke-AiLintBaseBranchBaselineCheck -RepoRoot $tempRepo -HeadBaseline $baseObj -GitHubBaseRef 'dev' -AllowBaselineIncrease $false
                $ciMissing.Status | Should -Be 'Failed'
                ($ciMissing.Failures -join "`n") | Should -Match 'fetch-depth: 0'

                # 2. Local run with no dev/main base ref returns Skipped visibly
                $localMissing = Invoke-AiLintBaseBranchBaselineCheck -RepoRoot $tempRepo -HeadBaseline $baseObj -GitHubBaseRef '' -AllowBaselineIncrease $false
                $localMissing.Status | Should -Be 'Skipped'

                # 3. Create dev branch at base commit; feature branch raising ceiling MUST FAIL
                & git -C $tempRepo branch dev
                $raisedObj = @{
                    schemaVersion = 1
                    thresholds    = @{ maxCognitiveComplexity = 15; maxNestingDepth = 4; maxFunctionLines = 120 }
                    rules         = @{
                        'Measure-CognitiveComplexity' = @{
                            'Private/A.ps1::Invoke-A' = 30
                        }
                    }
                }
                $ciRaised = Invoke-AiLintBaseBranchBaselineCheck -RepoRoot $tempRepo -HeadBaseline $raisedObj -GitHubBaseRef 'dev' -AllowBaselineIncrease $false
                $ciRaised.Status | Should -Be 'Failed'
                ($ciRaised.Failures -join "`n") | Should -Match "raised ceiling for 'Private/A.ps1::Invoke-A' from 25 to 30"

                # 4. Lowered ceiling against dev MUST PASS
                $loweredObj = @{
                    schemaVersion = 1
                    thresholds    = @{ maxCognitiveComplexity = 15; maxNestingDepth = 4; maxFunctionLines = 120 }
                    rules         = @{
                        'Measure-CognitiveComplexity' = @{
                            'Private/A.ps1::Invoke-A' = 20
                        }
                    }
                }
                $ciLowered = Invoke-AiLintBaseBranchBaselineCheck -RepoRoot $tempRepo -HeadBaseline $loweredObj -GitHubBaseRef 'dev' -AllowBaselineIncrease $false
                $ciLowered.Status | Should -Be 'Passed'

                # 5. Explicit opt-in override returns Skipped
                $override = Invoke-AiLintBaseBranchBaselineCheck -RepoRoot $tempRepo -HeadBaseline $raisedObj -GitHubBaseRef 'dev' -AllowBaselineIncrease $true
                $override.Status | Should -Be 'Skipped'
            } finally {
                Remove-Item -Path $tempRepo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
