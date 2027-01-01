#Requires -Version 7.0

if (-not ('Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord' -as [type])) {
    Import-Module PSScriptAnalyzer -ErrorAction Stop
}

<#
.SYNOPSIS
    Deterministic AST rules and monotonic baseline ratchet helpers for AI-coding guardrails.
.DESCRIPTION
    Implements PSScriptAnalyzer-compatible Measure-* AST rules targeting LLM coding failure modes
    and architectural boundaries for IntuneHydrationKit, plus cross-file anti-fragmentation
    detection and monotonic baseline ratchet evaluation.
#>

$script:AiLintConfig = @{
    MaxCognitiveComplexity    = 15
    MaxNestingDepth           = 4
    MaxFunctionLines          = 120
    MaxBooleanParameters      = 4
    ApprovedStateOwnerFiles   = @(
        'IntuneHydrationKit.psm1'
        'Set-HydrationConnectionState.ps1'
        'Update-HydrationGraphTokenIfNeeded.ps1'
        'Initialize-HydrationLogging.ps1'
    )
    ApprovedGraphTransportDir = 'Private/Graph'
    FlagSilentSwallowCatch    = $true
}

function Set-AiLintConfig {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Overrides
    )

    if ($Overrides) {
        foreach ($key in $Overrides.Keys) {
            $script:AiLintConfig[$key] = $Overrides[$key]
        }
    }
}

function Get-AiLintConfig {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    return $script:AiLintConfig.Clone()
}

function New-AiLintDiagnostic {
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter(Mandatory)]
        [System.Management.Automation.Language.IScriptExtent]$Extent,

        [Parameter(Mandatory)]
        [string]$RuleName,

        [Parameter()]
        [ValidateSet('Error', 'Warning', 'Information')]
        [string]$Severity = 'Warning'
    )

    if (-not ('Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord' -as [type])) {
        Import-Module PSScriptAnalyzer -ErrorAction Stop
    }

    return [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]::new(
        $Message,
        $Extent,
        $RuleName,
        $Severity,
        $Extent.File,
        $null
    )
}

function Get-TopLevelAndNamedFunction {
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    return @(
        $ScriptBlockAst.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
            }, $true)
    )
}

function Get-FunctionMetrics {
    <#
    .SYNOPSIS
        Computes SonarSource-aligned Cognitive Complexity, max nesting depth, and executable LOC for a FunctionDefinitionAst.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Metrics is a domain collective noun matching SonarSource cognitive complexity terminology.')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.FunctionDefinitionAst]$FunctionAst
    )

    $state = [pscustomobject]@{
        CognitiveComplexity = 0
        MaxNestingDepth     = 0
        FunctionName        = $FunctionAst.Name
    }

    $logicalOps = @(
        [System.Management.Automation.Language.TokenKind]::And
        [System.Management.Automation.Language.TokenKind]::Or
        [System.Management.Automation.Language.TokenKind]::Xor
    )

    $countLogicalSequences = {
        param([System.Management.Automation.Language.Ast]$Expr)
        if ($null -eq $Expr) { return 0 }

        # Flatten binary logical chain in left-to-right order (not crossing nested scriptblocks/functions)
        $ops = [System.Collections.Generic.List[System.Management.Automation.Language.TokenKind]]::new()
        $walkExpr = $null
        $walkExpr = {
            param($n)
            if ($null -eq $n) { return }
            if ($n -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -or
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
                return
            }
            if ($n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -in $logicalOps) {
                & $walkExpr $n.Left
                $ops.Add($n.Operator)
                & $walkExpr $n.Right
                return
            }
            if ($n -is [System.Management.Automation.Language.ParenExpressionAst]) {
                & $walkExpr $n.Pipeline
                return
            }
            if ($n -is [System.Management.Automation.Language.PipelineAst] -and $n.PipelineElements.Count -eq 1) {
                & $walkExpr $n.PipelineElements[0]
                return
            }
            if ($n -is [System.Management.Automation.Language.CommandExpressionAst]) {
                & $walkExpr $n.Expression
                return
            }
            if ($n -is [System.Management.Automation.Language.UnaryExpressionAst]) {
                & $walkExpr $n.Child
                return
            }
        }
        & $walkExpr $Expr

        if ($ops.Count -eq 0) { return 0 }
        $increments = 1
        for ($i = 1; $i -lt $ops.Count; $i++) {
            if ($ops[$i] -ne $ops[$i - 1]) {
                $increments++
            }
        }
        return $increments
    }

    $walkStatements = $null
    $walkStatements = {
        param(
            [System.Management.Automation.Language.Ast]$Node,
            [int]$Nesting
        )
        if ($null -eq $Node) { return }

        # Do not attribute nested named FunctionDefinitionAst complexity to outer function (matches Sonar S3776)
        if ($Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node -ne $FunctionAst) {
            return
        }

        if ($Node -is [System.Management.Automation.Language.IfStatementAst]) {
            $clauses = $Node.Clauses
            for ($i = 0; $i -lt $clauses.Count; $i++) {
                $cond = $clauses[$i].Item1
                $body = $clauses[$i].Item2
                if ($i -eq 0) {
                    # 'if': +1 + nesting
                    $state.CognitiveComplexity += (1 + $Nesting)
                    if (($Nesting + 1) -gt $state.MaxNestingDepth) { $state.MaxNestingDepth = $Nesting + 1 }
                } else {
                    # 'elseif': hybrid (+1, no nesting penalty per Sonar S3776)
                    $state.CognitiveComplexity += 1
                }
                $state.CognitiveComplexity += (& $countLogicalSequences $cond)
                & $walkStatements $body ($Nesting + 1)
            }
            if ($null -ne $Node.ElseClause) {
                # 'else': +1, no nesting penalty
                $state.CognitiveComplexity += 1
                & $walkStatements $Node.ElseClause ($Nesting + 1)
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.SwitchStatementAst]) {
            # Whole switch = +1 + nesting (Sonar S3776)
            $state.CognitiveComplexity += (1 + $Nesting)
            if (($Nesting + 1) -gt $state.MaxNestingDepth) { $state.MaxNestingDepth = $Nesting + 1 }
            foreach ($clause in $Node.Clauses) {
                & $walkStatements $clause.Item2 ($Nesting + 1)
            }
            if ($null -ne $Node.Default) {
                & $walkStatements $Node.Default ($Nesting + 1)
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.ForEachStatementAst] -or
            $Node -is [System.Management.Automation.Language.ForStatementAst] -or
            $Node -is [System.Management.Automation.Language.WhileStatementAst] -or
            $Node -is [System.Management.Automation.Language.DoWhileStatementAst] -or
            $Node -is [System.Management.Automation.Language.DoUntilStatementAst]) {
            $state.CognitiveComplexity += (1 + $Nesting)
            if (($Nesting + 1) -gt $state.MaxNestingDepth) { $state.MaxNestingDepth = $Nesting + 1 }
            if ($Node.PSObject.Properties['Condition'] -and $null -ne $Node.Condition) {
                $state.CognitiveComplexity += (& $countLogicalSequences $Node.Condition)
            }
            & $walkStatements $Node.Body ($Nesting + 1)
            return
        }

        if ($Node -is [System.Management.Automation.Language.TryStatementAst]) {
            & $walkStatements $Node.Body $Nesting
            foreach ($catchClause in $Node.CatchClauses) {
                $state.CognitiveComplexity += (1 + $Nesting)
                if (($Nesting + 1) -gt $state.MaxNestingDepth) { $state.MaxNestingDepth = $Nesting + 1 }
                & $walkStatements $catchClause.Body ($Nesting + 1)
            }
            if ($null -ne $Node.Finally) {
                & $walkStatements $Node.Finally $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.TernaryExpressionAst]) {
            $state.CognitiveComplexity += (1 + $Nesting)
            if (($Nesting + 1) -gt $state.MaxNestingDepth) { $state.MaxNestingDepth = $Nesting + 1 }
            $state.CognitiveComplexity += (& $countLogicalSequences $Node.Condition)
            & $walkStatements $Node.IfTrue ($Nesting + 1)
            & $walkStatements $Node.IfFalse ($Nesting + 1)
            return
        }

        if ($Node -is [System.Management.Automation.Language.BreakStatementAst] -or
            $Node -is [System.Management.Automation.Language.ContinueStatementAst]) {
            if ($null -ne $Node.Label) {
                $state.CognitiveComplexity += 1
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.StatementBlockAst]) {
            foreach ($stmt in $Node.Statements) {
                & $walkStatements $stmt $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.NamedBlockAst]) {
            foreach ($stmt in $Node.Statements) {
                & $walkStatements $stmt $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.ScriptBlockAst]) {
            if ($Node.BeginBlock) { & $walkStatements $Node.BeginBlock $Nesting }
            if ($Node.ProcessBlock) { & $walkStatements $Node.ProcessBlock $Nesting }
            if ($Node.EndBlock) { & $walkStatements $Node.EndBlock $Nesting }
            if ($Node.CleanBlock) { & $walkStatements $Node.CleanBlock $Nesting }
            return
        }

        if ($Node -is [System.Management.Automation.Language.PipelineAst]) {
            foreach ($elem in $Node.PipelineElements) {
                # Handle ForEach-Object / Where-Object inline scriptblocks (adds nesting for callbacks)
                if ($elem -is [System.Management.Automation.Language.CommandAst]) {
                    $cmdName = $elem.GetCommandName()
                    if ($cmdName -eq $FunctionAst.Name) {
                        # Direct recursion (+1 per Sonar S3776)
                        $state.CognitiveComplexity += 1
                    }
                    foreach ($cmdElem in $elem.CommandElements) {
                        if ($cmdElem -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                            $innerNesting = if ($cmdName -in @('ForEach-Object', '%', 'Where-Object', '?')) { $Nesting + 1 } else { $Nesting }
                            & $walkStatements $cmdElem.ScriptBlock $innerNesting
                        }
                    }
                } elseif ($elem -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    & $walkStatements $elem.Expression $Nesting
                }
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            & $walkStatements $Node.Right $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ReturnStatementAst]) {
            & $walkStatements $Node.Pipeline $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.CommandExpressionAst]) {
            & $walkStatements $Node.Expression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ParenExpressionAst]) {
            & $walkStatements $Node.Pipeline $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.SubExpressionAst]) {
            & $walkStatements $Node.SubExpression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ArrayExpressionAst]) {
            & $walkStatements $Node.SubExpression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
            & $walkStatements $Node.ScriptBlock ($Nesting + 1)
            return
        }
    }

    & $walkStatements $FunctionAst.Body 0

    # Compute raw LOC and non-blank/non-comment/non-here-string-data LOC
    $rawLines = $FunctionAst.Extent.Text -split '\r?\n'
    $hereStringLines = [System.Collections.Generic.HashSet[int]]::new()
    $fnStartLine = $FunctionAst.Extent.StartLineNumber
    $multilineStrings = $FunctionAst.Body.FindAll({
            param($n)
            ($n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
             $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) -and
            ($n.Extent.EndLineNumber - $n.Extent.StartLineNumber) -ge 8
        }, $true)
    foreach ($ms in $multilineStrings) {
        for ($ln = $ms.Extent.StartLineNumber + 1; $ln -le $ms.Extent.EndLineNumber; $ln++) {
            [void]$hereStringLines.Add($ln)
        }
    }

    $inBlockComment = $false
    $codeLines = 0
    for ($idx = 0; $idx -lt $rawLines.Count; $idx++) {
        $absLine = $fnStartLine + $idx
        if ($hereStringLines.Contains($absLine)) { continue }
        $trimmed = $rawLines[$idx].Trim()
        if ($inBlockComment) {
            if ($trimmed -match '#>') { $inBlockComment = $false }
            continue
        }
        if ($trimmed -match '^<#') {
            if ($trimmed -notmatch '#>') { $inBlockComment = $true }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) {
            continue
        }
        $codeLines++
    }

    return [pscustomobject]@{
        FunctionName        = $FunctionAst.Name
        StartLine           = $FunctionAst.Extent.StartLineNumber
        EndLine             = $FunctionAst.Extent.EndLineNumber
        RawLines            = $rawLines.Count
        CodeLines           = $codeLines
        CognitiveComplexity = $state.CognitiveComplexity
        MaxNestingDepth     = $state.MaxNestingDepth
    }
}

function Measure-CognitiveComplexity {
    <#
    .SYNOPSIS
        Measures SonarSource-style Cognitive Complexity per PowerShell function.
    .DESCRIPTION
        Functions with Cognitive Complexity exceeding the configured threshold (default 15)
        are harder for humans and LLMs to reason about safely. Decompose into cohesive helpers
        or flatten control flow with guard clauses.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $threshold = [int]$script:AiLintConfig.MaxCognitiveComplexity
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $ScriptBlockAst)) {
        $m = Get-FunctionMetrics -FunctionAst $fn
        if ($m.CognitiveComplexity -gt $threshold) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Function '$($fn.Name)' has Cognitive Complexity $($m.CognitiveComplexity) (max $threshold). Flatten nesting or extract cohesive helpers." `
                        -Extent $fn.Extent `
                        -RuleName 'Measure-CognitiveComplexity' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Measure-MaxNestingDepth {
    <#
    .SYNOPSIS
        Enforces maximum control-flow nesting depth per PowerShell function.
    .DESCRIPTION
        Deeply nested conditionals and loops rapidly increase cognitive load and LLM hallucination rates.
        Use early returns/guard clauses to keep nesting depth at or below the threshold (default 4).
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $threshold = [int]$script:AiLintConfig.MaxNestingDepth
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $ScriptBlockAst)) {
        $m = Get-FunctionMetrics -FunctionAst $fn
        if ($m.MaxNestingDepth -gt $threshold) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Function '$($fn.Name)' reaches control-flow nesting depth $($m.MaxNestingDepth) (max $threshold). Use guard clauses or extract a helper." `
                        -Extent $fn.Extent `
                        -RuleName 'Measure-MaxNestingDepth' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Measure-MaxFunctionLines {
    <#
    .SYNOPSIS
        Flags oversized god-functions exceeding the executable LOC threshold.
    .DESCRIPTION
        Functions with excessive executable lines of code accumulate mixed responsibilities and degrade
        context-window comprehension. Pair with anti-fragmentation checks to avoid trivial pass-through wrappers.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Rule name intentionally uses plural Lines to match the ai-lint-baseline.json contract.')]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $threshold = [int]$script:AiLintConfig.MaxFunctionLines
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $ScriptBlockAst)) {
        $m = Get-FunctionMetrics -FunctionAst $fn
        if ($m.CodeLines -gt $threshold) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Function '$($fn.Name)' has $($m.CodeLines) executable lines (max $threshold). Split cohesive phases without creating trivial pass-through wrappers." `
                        -Extent $fn.Extent `
                        -RuleName 'Measure-MaxFunctionLines' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Measure-SwitchExhaustiveness {
    <#
    .SYNOPSIS
        Requires switch statements on closed ValidateSet/enum/domain discriminators to be exhaustive.
    .DESCRIPTION
        Detects switch statements over closed ValidateSet parameters, enums, or domain discriminators
        (Operation, Action, Mode, Platform, Status, Environment, Cloud, Scope, Category, TaskType, BaselineType)
        that omit a ValidateSet member or lack a default branch.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $domainDiscriminatorPattern = '(?i)^(operation|action|mode|platform|status|state|environment|cloud|scope|category|tasktype|baselinetype|result|method|outcome|kind|phase)$'
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    $switches = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.SwitchStatementAst]
        }, $true)

    foreach ($sw in $switches) {
        $hasDefault = ($null -ne $sw.Default)

        # Extract variable name from switch condition (e.g., switch ($Mode) or switch ($item.Status))
        $condVars = @($sw.Condition.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.VariableExpressionAst]
                }, $true))

        $memberExprs = @($sw.Condition.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    $n.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]
                }, $true))

        $discriminatorName = $null
        if ($memberExprs.Count -gt 0) {
            $discriminatorName = $memberExprs[-1].Member.Value
        } elseif ($condVars.Count -eq 1) {
            $discriminatorName = $condVars[0].VariablePath.UserPath
        }

        # Check enclosing function's ValidateSet for direct parameter switches
        $enclosingFn = $sw.Parent
        while ($null -ne $enclosingFn -and $enclosingFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $enclosingFn = $enclosingFn.Parent
        }

        $validateSetValues = @()
        if ($null -ne $enclosingFn -and $condVars.Count -eq 1 -and $memberExprs.Count -eq 0) {
            $varName = $condVars[0].VariablePath.UserPath
            $params = @()
            if ($enclosingFn.Body.ParamBlock) {
                $params = @($enclosingFn.Body.ParamBlock.Parameters)
            } elseif ($enclosingFn.Parameters) {
                $params = @($enclosingFn.Parameters)
            }
            $matchingParam = $params | Where-Object { $_.Name.VariablePath.UserPath -eq $varName } | Select-Object -First 1
            if ($matchingParam) {
                foreach ($attr in $matchingParam.Attributes) {
                    if ($attr -is [System.Management.Automation.Language.AttributeAst] -and
                        $attr.TypeName.Name -eq 'ValidateSet') {
                        foreach ($posArg in $attr.PositionalArguments) {
                            if ($posArg -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                                $validateSetValues += $posArg.Value
                            }
                        }
                    }
                }
            }
        }

        # Collect handled literal clause labels
        $handledLabels = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($clause in $sw.Clauses) {
            if ($clause.Item1 -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                [void]$handledLabels.Add($clause.Item1.Value)
            }
        }

        if ($validateSetValues.Count -gt 0) {
            $missing = @($validateSetValues | Where-Object { -not $handledLabels.Contains($_) })
            if ($missing.Count -gt 0 -and -not $hasDefault) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Non-exhaustive switch on ValidateSet parameter '`$$discriminatorName': missing case(s) [$($missing -join ', ')] and no 'default' branch." `
                            -Extent $sw.Extent `
                            -RuleName 'Measure-SwitchExhaustiveness' `
                            -Severity 'Error'))
            }
        } elseif ($discriminatorName -and $discriminatorName -match $domainDiscriminatorPattern -and -not $hasDefault) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Switch on domain discriminator '$discriminatorName' lacks a 'default' branch (exhaustive guard)." `
                        -Extent $sw.Extent `
                        -RuleName 'Measure-SwitchExhaustiveness' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Measure-UntypedParameter {
    <#
    .SYNOPSIS
        Disallows untyped parameters in named PowerShell functions.
    .DESCRIPTION
        Every parameter in a named function's param() block must declare an explicit type constraint
        (e.g., [string], [int], [switch], [hashtable], [psobject]) to prevent LLM dynamic-type drift.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $ScriptBlockAst)) {
        $params = @()
        if ($fn.Body.ParamBlock) {
            $params = @($fn.Body.ParamBlock.Parameters)
        } elseif ($fn.Parameters) {
            $params = @($fn.Parameters)
        }

        foreach ($p in $params) {
            $hasType = @($p.Attributes | Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] }).Count -gt 0
            if (-not $hasType) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Function '$($fn.Name)' has untyped parameter '`$$($p.Name.VariablePath.UserPath)'. Add an explicit type constraint." `
                            -Extent $p.Extent `
                            -RuleName 'Measure-UntypedParameter' `
                            -Severity 'Warning'))
            }
        }
    }

    return $violations.ToArray()
}

function Measure-DynamicDomainAddMember {
    <#
    .SYNOPSIS
        Disallows dynamic Add-Member mutation on domain result/state objects.
    .DESCRIPTION
        Mutating domain result, state, or entity objects via Add-Member hides schema contracts
        and breaks static comprehension. Construct objects with explicit [pscustomobject]@{ ... } schemas instead.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()
    $addMemberCalls = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -eq 'Add-Member'
        }, $true)

    foreach ($cmd in $addMemberCalls) {
        $violations.Add((New-AiLintDiagnostic `
                    -Message "Dynamic 'Add-Member' mutation detected ('$($cmd.Extent.Text.Trim())'). Prefer explicit [pscustomobject]@{...} or hashtable schemas." `
                    -Extent $cmd.Extent `
                    -RuleName 'Measure-DynamicDomainAddMember' `
                    -Severity 'Warning'))
    }

    return $violations.ToArray()
}

function Measure-NoEmptyCatchBlock {
    <#
    .SYNOPSIS
        Prohibits empty or silent-swallowing catch blocks.
    .DESCRIPTION
        Empty catch blocks (zero statements or comment-only) and silent-swallowing catch blocks
        hide failures and are a primary LLM error-suppression anti-pattern. Log, record, or rethrow.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()
    $catches = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CatchClauseAst]
        }, $true)

    foreach ($c in $catches) {
        $stmts = @($c.Body.Statements)
        if ($stmts.Count -eq 0) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message 'Empty catch block silently swallows exceptions. Log, handle explicitly, or rethrow.' `
                        -Extent $c.Extent `
                        -RuleName 'Measure-NoEmptyCatchBlock' `
                        -Severity 'Error'))
            continue
        }

        if ($script:AiLintConfig.FlagSilentSwallowCatch -and $stmts.Count -eq 1) {
            $only = $stmts[0]
            $isNoOp = (
                ($only -is [System.Management.Automation.Language.ContinueStatementAst]) -or
                ($only -is [System.Management.Automation.Language.BreakStatementAst]) -or
                ($only -is [System.Management.Automation.Language.PipelineAst] -and $only.Extent.Text.Trim() -eq '$null') -or
                ($only -is [System.Management.Automation.Language.ReturnStatementAst] -and (
                    $null -eq $only.Pipeline -or $only.Pipeline.Extent.Text.Trim() -eq '$null'
                ))
            )
            if ($isNoOp) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Silent-swallow catch block ('$($only.Extent.Text.Trim())') discards exception without logging or handling." `
                            -Extent $c.Extent `
                            -RuleName 'Measure-NoEmptyCatchBlock' `
                            -Severity 'Warning'))
            }
        }
    }

    return $violations.ToArray()
}

function Measure-ScriptScopeStateMutation {
    <#
    .SYNOPSIS
        Prevents direct $script:* state mutation outside approved state-owner files.
    .DESCRIPTION
        Scattered $script:* mutations create hidden global coupling and flaky tests. Mutate
        module-scoped state only inside approved state-owner files.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()
    $filePath = $ScriptBlockAst.Extent.File
    $fileName = if ($filePath) { [System.IO.Path]::GetFileName($filePath) } else { '' }
    if ($fileName -and $fileName -in $script:AiLintConfig.ApprovedStateOwnerFiles) {
        return $violations.ToArray()
    }

    $assignments = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst]
        }, $true)

    foreach ($assign in $assignments) {
        $lhs = $assign.Left
        while ($lhs -is [System.Management.Automation.Language.MemberExpressionAst] -or
               $lhs -is [System.Management.Automation.Language.IndexExpressionAst]) {
            if ($lhs -is [System.Management.Automation.Language.MemberExpressionAst]) {
                $lhs = $lhs.Expression
            } else {
                $lhs = $lhs.Target
            }
        }
        if ($lhs -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $lhs.VariablePath.IsScript) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Direct `$script:* state mutation '$($assign.Left.Extent.Text)' outside approved state-owner files." `
                        -Extent $assign.Extent `
                        -RuleName 'Measure-ScriptScopeStateMutation' `
                        -Severity 'Error'))
        }
    }

    return $violations.ToArray()
}

function Measure-GraphTransportBoundary {
    <#
    .SYNOPSIS
        Disallows direct Invoke-MgGraphRequest calls outside the Private/Graph transport layer.
    .DESCRIPTION
        All Microsoft Graph API requests must flow through Private/Graph transport helpers
        (Invoke-HydrationGraphRequest, Invoke-HydrationGraphPost, Invoke-GraphBatchOperation,
        Get-GraphPagedResults) to guarantee consistent retry, token refresh, and error handling.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()
    $filePath = $ScriptBlockAst.Extent.File
    $normalized = if ($filePath) { $filePath.Replace('\', '/') } else { '' }
    $transportDir = $script:AiLintConfig.ApprovedGraphTransportDir
    if ($normalized -match "(?i)(?:^|/)$([regex]::Escape($transportDir))/") {
        return $violations.ToArray()
    }

    $calls = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -eq 'Invoke-MgGraphRequest'
        }, $true)

    foreach ($call in $calls) {
        $violations.Add((New-AiLintDiagnostic `
                    -Message "Direct 'Invoke-MgGraphRequest' call outside '$transportDir/'. Route Graph traffic through transport helpers." `
                    -Extent $call.Extent `
                    -RuleName 'Measure-GraphTransportBoundary' `
                    -Severity 'Error'))
    }

    return $violations.ToArray()
}

function Measure-RetryTimeoutMagicNumber {
    <#
    .SYNOPSIS
        Flags un-named numeric literals in Start-Sleep, timeouts, and retry/backoff expressions.
    .DESCRIPTION
        Inline magic numbers in retry counts, sleep durations, and timeouts hide operational
        tuning parameters and invite inconsistent LLM-invented values. Extract to named parameters or constants.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    # 1. Start-Sleep -Seconds <literal> / -Milliseconds <literal> / positional <literal>
    $sleepCalls = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -in @('Start-Sleep', 'sleep')
        }, $true)

    foreach ($cmd in $sleepCalls) {
        for ($i = 1; $i -lt $cmd.CommandElements.Count; $i++) {
            $elem = $cmd.CommandElements[$i]
            if ($elem -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                ($elem.Value -is [int] -or $elem.Value -is [double] -or $elem.Value -is [long])) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Magic sleep duration literal '$($elem.Value)' in '$($cmd.Extent.Text.Trim())'. Use a named constant or parameter." `
                            -Extent $cmd.Extent `
                            -RuleName 'Measure-RetryTimeoutMagicNumber' `
                            -Severity 'Warning'))
                break
            }
        }
    }

    # 2. Commands passing literal values to -TimeoutSec / -MaxRetries / -RetryDelaySeconds / -RetryIntervalSec
    $timeoutParamNames = @('TimeoutSec', 'MaxRetries', 'RetryDelaySeconds', 'RetryIntervalSec', 'RetryCount', 'DelaySeconds', 'DelayMs')
    $allCmds = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)

    foreach ($cmd in $allCmds) {
        for ($i = 1; $i -lt ($cmd.CommandElements.Count - 1); $i++) {
            $elem = $cmd.CommandElements[$i]
            if ($elem -is [System.Management.Automation.Language.CommandParameterAst] -and
                $elem.ParameterName -in $timeoutParamNames) {
                $nextElem = $cmd.CommandElements[$i + 1]
                if ($nextElem -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                    ($nextElem.Value -is [int] -or $nextElem.Value -is [double])) {
                    $violations.Add((New-AiLintDiagnostic `
                                -Message "Magic retry/timeout literal '-$($elem.ParameterName) $($nextElem.Value)' in '$($cmd.GetCommandName())'. Bind to a named constant or parameter." `
                                -Extent $cmd.Extent `
                                -RuleName 'Measure-RetryTimeoutMagicNumber' `
                                -Severity 'Warning'))
                }
            }
        }
    }

    # 3. Direct comparison in loop/if against literal retry/attempt count (e.g., $attempt -lt 5, $retries -le 3)
    #    Exclude HTTP status-code variables (e.g., $retryStatusCode -eq 400) to avoid false positives.
    $retryVarPattern = '(?i)(retry|retries|attempt|timeout|backoff|delay)'
    $statusVarExclusion = '(?i)(status|code|http)'
    $comparisons = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
            $node.Operator -in @(
                [System.Management.Automation.Language.TokenKind]::Ilt
                [System.Management.Automation.Language.TokenKind]::Ile
                [System.Management.Automation.Language.TokenKind]::Igt
                [System.Management.Automation.Language.TokenKind]::Ige
                [System.Management.Automation.Language.TokenKind]::Ieq
            )
        }, $true)

    foreach ($cmp in $comparisons) {
        $varSide = $null
        $litSide = $null
        if ($cmp.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $cmp.Right -is [System.Management.Automation.Language.ConstantExpressionAst] -and
            $cmp.Right.Value -is [int]) {
            $varSide = $cmp.Left
            $litSide = $cmp.Right
        } elseif ($cmp.Right -is [System.Management.Automation.Language.VariableExpressionAst] -and
                  $cmp.Left -is [System.Management.Automation.Language.ConstantExpressionAst] -and
                  $cmp.Left.Value -is [int]) {
            $varSide = $cmp.Right
            $litSide = $cmp.Left
        }
        if ($null -ne $varSide -and
            $varSide.VariablePath.UserPath -match $retryVarPattern -and
            $varSide.VariablePath.UserPath -notmatch $statusVarExclusion -and
            $litSide.Value -gt 1) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Magic retry/timeout bound '$($cmp.Extent.Text.Trim())'. Extract '$($litSide.Value)' to a named constant or parameter." `
                        -Extent $cmp.Extent `
                        -RuleName 'Measure-RetryTimeoutMagicNumber' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Measure-BooleanFlagSoup {
    <#
    .SYNOPSIS
        Flags functions with excessive [bool]/[switch] parameters (boolean-flag soup).
    .DESCRIPTION
        Functions accepting many boolean/switch parameters suffer from combinatorial state explosion.
        Replace related flags with a ValidateSet mode parameter or structured options object.
    .INPUTS
        [System.Management.Automation.Language.ScriptBlockAst]
    .OUTPUTS
        [Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]]
    #>
    [CmdletBinding()]
    [OutputType([Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [System.Management.Automation.Language.ScriptBlockAst]$ScriptBlockAst
    )

    if ($null -ne $ScriptBlockAst.Parent) { return @() }
    $threshold = [int]$script:AiLintConfig.MaxBooleanParameters
    $violations = [System.Collections.Generic.List[Microsoft.Windows.PowerShell.ScriptAnalyzer.Generic.DiagnosticRecord]]::new()

    foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $ScriptBlockAst)) {
        $params = @()
        if ($fn.Body.ParamBlock) {
            $params = @($fn.Body.ParamBlock.Parameters)
        } elseif ($fn.Parameters) {
            $params = @($fn.Parameters)
        }

        $boolParams = @()
        foreach ($p in $params) {
            $typeAttrs = @($p.Attributes | Where-Object { $_ -is [System.Management.Automation.Language.TypeConstraintAst] })
            foreach ($ta in $typeAttrs) {
                $tName = $ta.TypeName.Name
                if ($tName -in @('switch', 'System.Management.Automation.SwitchParameter', 'bool', 'System.Boolean')) {
                    $boolParams += $p.Name.VariablePath.UserPath
                    break
                }
            }
        }

        if ($boolParams.Count -gt $threshold) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Function '$($fn.Name)' has $($boolParams.Count) boolean/switch parameters (max $threshold): [$($boolParams -join ', ')]." `
                        -Extent $fn.Extent `
                        -RuleName 'Measure-BooleanFlagSoup' `
                        -Severity 'Warning'))
        }
    }

    return $violations.ToArray()
}

function Find-SingleCallerPassThroughWrappers {
    <#
    .SYNOPSIS
        Detects tiny Private/ pass-through wrapper functions with <= 1 production caller and no real branching/logic.
    .DESCRIPTION
        Pairs with Measure-MaxFunctionLines to prevent LLMs from "gaming" function length limits by
        fragmenting code into trivial single-caller pass-through wrappers.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Rule name intentionally uses plural Wrappers to match the cross-file anti-fragmentation contract.')]
    [OutputType([psobject[]])]
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot,

        [Parameter()]
        [int]$MaxStatements = 3,

        [Parameter()]
        [int]$MaxCodeLines = 15
    )

    $publicFiles = @(Get-ChildItem -Path (Join-Path $RepoRoot 'Public') -Filter '*.ps1' -Recurse -File -ErrorAction SilentlyContinue)
    $privateFiles = @(Get-ChildItem -Path (Join-Path $RepoRoot 'Private') -Filter '*.ps1' -Recurse -File -ErrorAction SilentlyContinue)
    $allFiles = @($publicFiles + $privateFiles)

    # Index all command callers across production files (excluding each function's own file)
    $callerFiles = @{}
    $parsedAsts = @{}

    foreach ($file in $allFiles) {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
        $parsedAsts[$file.FullName] = $ast

        $cmds = $ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst]
            }, $true)

        $seenInFile = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($cmd in $cmds) {
            $name = $cmd.GetCommandName()
            if (-not $name) { continue }
            if (-not $callerFiles.ContainsKey($name)) {
                $callerFiles[$name] = [System.Collections.Generic.List[string]]::new()
            }
            if ($seenInFile.Add($name)) {
                $callerFiles[$name].Add($file.FullName)
            }
        }
    }

    $findings = [System.Collections.Generic.List[psobject]]::new()

    foreach ($file in $privateFiles) {
        $ast = $parsedAsts[$file.FullName]
        $fns = $ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $n.Parent -is [System.Management.Automation.Language.NamedBlockAst] -and
                $n.Parent.Parent -is [System.Management.Automation.Language.ScriptBlockAst] -and
                $null -eq $n.Parent.Parent.Parent
            }, $true)

        foreach ($fn in $fns) {
            $stmts = [System.Collections.Generic.List[System.Management.Automation.Language.StatementAst]]::new()
            foreach ($blk in @($fn.Body.BeginBlock, $fn.Body.ProcessBlock, $fn.Body.EndBlock)) {
                if ($blk) {
                    foreach ($s in $blk.Statements) { $stmts.Add($s) }
                }
            }

            if ($stmts.Count -eq 0 -or $stmts.Count -gt $MaxStatements) { continue }

            $hasControlFlow = $fn.Body.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.IfStatementAst] -or
                    $n -is [System.Management.Automation.Language.SwitchStatementAst] -or
                    $n -is [System.Management.Automation.Language.ForEachStatementAst] -or
                    $n -is [System.Management.Automation.Language.ForStatementAst] -or
                    $n -is [System.Management.Automation.Language.WhileStatementAst] -or
                    $n -is [System.Management.Automation.Language.TryStatementAst]
                }, $true).Count -gt 0

            if ($hasControlFlow) { continue }

            $declaredParams = @()
            if ($fn.Body.ParamBlock) {
                $declaredParams = @($fn.Body.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            } elseif ($fn.Parameters) {
                $declaredParams = @($fn.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            }
            if ($declaredParams.Count -eq 0) { continue }

            $innerCommands = @($fn.Body.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.CommandAst]
                    }, $true))
            if ($innerCommands.Count -ne 1) { continue }

            $rawLines = $fn.Body.Extent.Text -split '\r?\n'
            $codeLines = @($rawLines | Where-Object {
                    $t = $_.Trim()
                    -not [string]::IsNullOrWhiteSpace($t) -and -not $t.StartsWith('#')
                }).Count
            if ($codeLines -gt $MaxCodeLines) { continue }

            $externalCallers = @()
            if ($callerFiles.ContainsKey($fn.Name)) {
                $externalCallers = @($callerFiles[$fn.Name] | Where-Object { $_ -ne $file.FullName })
            }

            if ($externalCallers.Count -le 1) {
                $relPath = [System.IO.Path]::GetRelativePath($RepoRoot, $file.FullName).Replace('\', '/')
                $callerRel = if ($externalCallers.Count -eq 1) {
                    [System.IO.Path]::GetRelativePath($RepoRoot, $externalCallers[0]).Replace('\', '/')
                } else { '<none>' }

                $findings.Add([pscustomobject]@{
                        FunctionName    = $fn.Name
                        File            = $relPath
                        Line            = $fn.Extent.StartLineNumber
                        StatementCount  = $stmts.Count
                        CodeLines       = $codeLines
                        ExternalCallers = $externalCallers.Count
                        CallerFile      = $callerRel
                    })
            }
        }
    }

    return $findings.ToArray()
}

function Test-AiLintBaselineRatchet {
    <#
    .SYNOPSIS
        Evaluates per-file rule violation counts against a monotonic ceiling baseline.
    .DESCRIPTION
        Enforces three invariants for a ratcheted AI-lint rule:
        1. Files not listed in the baseline must have 0 violations (all new files start clean).
        2. Listed files must never exceed their recorded ceiling.
        3. Listed ceilings must not be stale (higher than actual count) and must not point to
           files with 0 violations — forcing baseline ceilings to move strictly downward.
    .OUTPUTS
        [string[]] List of ratchet failure messages (empty when clean).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [string]$RuleName,

        [Parameter(Mandatory)]
        [hashtable]$ActualCountsByFile,

        [Parameter(Mandatory)]
        [hashtable]$BaselineCeilingsByFile
    )

    $failures = [System.Collections.Generic.List[string]]::new()

    foreach ($fileKey in ($ActualCountsByFile.Keys | Sort-Object)) {
        $actual = [int]$ActualCountsByFile[$fileKey]
        if ($actual -le 0) { continue }

        if (-not $BaselineCeilingsByFile.ContainsKey($fileKey)) {
            $failures.Add("$RuleName`: '$fileKey' has $actual violation(s) but is not in Tests/ai-lint-baseline.json (new/unlisted files must have 0 violations).")
            continue
        }

        $ceiling = [int]$BaselineCeilingsByFile[$fileKey]
        if ($actual -gt $ceiling) {
            $failures.Add("$RuleName`: '$fileKey' has $actual violation(s), exceeding baseline ceiling $ceiling.")
        } elseif ($actual -lt $ceiling) {
            $failures.Add("$RuleName`: '$fileKey' improved to $actual violation(s) below stale baseline ceiling $ceiling. Ratchet Tests/ai-lint-baseline.json downward to $actual.")
        }
    }

    foreach ($baselineFile in ($BaselineCeilingsByFile.Keys | Sort-Object)) {
        $ceiling = [int]$BaselineCeilingsByFile[$baselineFile]
        $actual = if ($ActualCountsByFile.ContainsKey($baselineFile)) { [int]$ActualCountsByFile[$baselineFile] } else { 0 }
        if ($actual -eq 0) {
            $failures.Add("$RuleName`: '$baselineFile' has 0 violations (or no longer exists) but still has stale baseline ceiling $ceiling. Remove it from Tests/ai-lint-baseline.json.")
        }
    }

    return $failures.ToArray()
}

Export-ModuleMember -Function @(
    'Get-AiLintConfig'
    'Set-AiLintConfig'
    'Get-FunctionMetrics'
    'Measure-CognitiveComplexity'
    'Measure-MaxNestingDepth'
    'Measure-MaxFunctionLines'
    'Measure-SwitchExhaustiveness'
    'Measure-UntypedParameter'
    'Measure-DynamicDomainAddMember'
    'Measure-NoEmptyCatchBlock'
    'Measure-ScriptScopeStateMutation'
    'Measure-GraphTransportBoundary'
    'Measure-RetryTimeoutMagicNumber'
    'Measure-BooleanFlagSoup'
    'Find-SingleCallerPassThroughWrappers'
    'Test-AiLintBaselineRatchet'
)
