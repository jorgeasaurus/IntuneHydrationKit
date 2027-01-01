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

$script:AiLintRepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path

$script:AiLintConfig = @{
    MaxCognitiveComplexity    = 15
    MaxNestingDepth           = 4
    MaxFunctionLines          = 120
    MaxBooleanParameters      = 4
    ApprovedStateOwnerFiles   = @(
        'IntuneHydrationKit.psm1'
        'Private/Auth/Set-HydrationConnectionState.ps1'
        'Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1'
        'Public/Logging/Initialize-HydrationLogging.ps1'
    )
    ApprovedGraphTransportDir = 'Private/Graph'
    FlagSilentSwallowCatch    = $true
}

$script:ClosedUnionRegistry = [ordered]@{
    AuthSession           = @('Disconnected', 'Interactive', 'AppOnly', 'DelegatedToken')
    DeleteDecision        = @('Delete', 'NeedsMarkerVerification', 'Skip', 'VerificationFailed')
    LookupResult          = @('Found', 'NotFound', 'Failed')
    HydrationOutcome      = @('created', 'updated', 'deleted', 'would-create', 'would-delete', 'skipped-exists', 'skipped-gated', 'skipped-inuse', 'skipped-other', 'failed')
    HydrationResultAction = @('Created', 'Updated', 'Deleted', 'Skipped', 'WouldCreate', 'WouldUpdate', 'WouldDelete', 'Failed')
}

$script:ClosedUnionPSTypeMap = @{
    'IntuneHydrationKit.AuthSession'      = 'AuthSession'
    'IntuneHydrationKit.DeleteDecision'   = 'DeleteDecision'
    'IntuneHydrationKit.LookupResult'     = 'LookupResult'
    'IntuneHydrationKit.HydrationOutcome' = 'HydrationOutcome'
    'IntuneHydrationKit.HydrationResult'  = 'HydrationResultAction'
}

$script:ClosedUnionFactoryMap = @{
    'New-HydrationAuthSession'             = 'AuthSession'
    'New-HydrationDeleteDecision'          = 'DeleteDecision'
    'Resolve-HydrationDeleteDecision'      = 'DeleteDecision'
    'Resolve-HydrationMarkedDeleteCandidate' = 'DeleteDecision'
    'New-HydrationLookupResult'            = 'LookupResult'
    'New-HydrationResult'                  = 'HydrationResultAction'
}

$script:ClosedUnionDiscriminatorMap = @{
    AuthSession           = 'Kind'
    DeleteDecision        = 'Kind'
    LookupResult          = 'Kind'
    HydrationOutcome      = 'outcome'
    HydrationResultAction = 'Action'
}

function ConvertTo-AiLintRelativePath {
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$FilePath
    )

    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        return ''
    }

    if ([System.IO.Path]::IsPathRooted($FilePath)) {
        $fullRepo = $script:AiLintRepoRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
        $normalizedFull = $FilePath.Replace('\', '/')
        $normalizedRepo = $fullRepo.Replace('\', '/')
        if ($normalizedFull.StartsWith("$normalizedRepo/", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $normalizedFull.Substring($normalizedRepo.Length + 1)
        }
        return $normalizedFull
    }

    return ($FilePath.Replace('\', '/') -replace '^\./', '')
}

function Get-NormalizedCommandName {
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.Language.CommandAst]$CommandAst
    )

    $rawName = $CommandAst.GetCommandName()
    if ([string]::IsNullOrWhiteSpace($rawName)) {
        return $null
    }

    if ($rawName -match '^[A-Za-z0-9_.-]+\\(.+)$') {
        return $Matches[1]
    }

    return $rawName
}

function Get-NumericLiteralValue {
    param(
        [Parameter()]
        [AllowNull()]
        [System.Management.Automation.Language.Ast]$Node
    )

    if ($null -eq $Node) {
        return $null
    }

    if ($Node -is [System.Management.Automation.Language.ConstantExpressionAst]) {
        if ($Node.Value -is [int] -or $Node.Value -is [long] -or $Node.Value -is [double] -or $Node.Value -is [decimal]) {
            return [double]$Node.Value
        }
    }

    if ($Node -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
        $parsed = 0.0
        if ([double]::TryParse($Node.Value.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            return $parsed
        }
    }

    return $null
}

function Test-ScriptScopeTargetAst {
    param(
        [Parameter()]
        [AllowNull()]
        [System.Management.Automation.Language.Ast]$Node
    )

    $cursor = $Node
    while ($null -ne $cursor) {
        if ($cursor -is [System.Management.Automation.Language.MemberExpressionAst]) {
            $cursor = $cursor.Expression
            continue
        }
        if ($cursor -is [System.Management.Automation.Language.IndexExpressionAst]) {
            $cursor = $cursor.Target
            continue
        }
        if ($cursor -is [System.Management.Automation.Language.ConvertExpressionAst] -or
            $cursor -is [System.Management.Automation.Language.AttributedExpressionAst]) {
            $cursor = $cursor.Child
            continue
        }
        if ($cursor -is [System.Management.Automation.Language.ParenExpressionAst] -and
            $cursor.Pipeline -is [System.Management.Automation.Language.PipelineAst] -and
            $cursor.Pipeline.PipelineElements.Count -eq 1 -and
            $cursor.Pipeline.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) {
            $cursor = $cursor.Pipeline.PipelineElements[0].Expression
            continue
        }
        break
    }

    return (
        $cursor -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $cursor.VariablePath.IsScript
    )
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
                    for ($idx = 1; $idx -lt $elem.CommandElements.Count; $idx++) {
                        $cmdElem = $elem.CommandElements[$idx]
                        if ($cmdElem -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                            $innerNesting = if ($cmdName -in @('ForEach-Object', '%', 'Where-Object', '?')) { $Nesting + 1 } else { $Nesting }
                            & $walkStatements $cmdElem.ScriptBlock $innerNesting
                        } else {
                            & $walkStatements $cmdElem $Nesting
                        }
                    }
                } elseif ($elem -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    & $walkStatements $elem.Expression $Nesting
                }
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.PipelineChainAst]) {
            & $walkStatements $Node.LhsPipelineChain $Nesting
            & $walkStatements $Node.RhsPipeline $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.AssignmentStatementAst]) {
            & $walkStatements $Node.Right $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ReturnStatementAst] -or
            $Node -is [System.Management.Automation.Language.ThrowStatementAst] -or
            $Node -is [System.Management.Automation.Language.ExitStatementAst]) {
            & $walkStatements $Node.Pipeline $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.CommandExpressionAst]) {
            & $walkStatements $Node.Expression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.CommandParameterAst]) {
            if ($null -ne $Node.Argument) {
                & $walkStatements $Node.Argument $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.HashtableAst]) {
            foreach ($kv in $Node.KeyValuePairs) {
                & $walkStatements $kv.Item1 $Nesting
                & $walkStatements $kv.Item2 $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.ParenExpressionAst]) {
            & $walkStatements $Node.Pipeline $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.SubExpressionAst] -or
            $Node -is [System.Management.Automation.Language.ArrayExpressionAst] -or
            $Node -is [System.Management.Automation.Language.UsingExpressionAst]) {
            & $walkStatements $Node.SubExpression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ArrayLiteralAst]) {
            foreach ($item in $Node.Elements) {
                & $walkStatements $item $Nesting
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) {
            & $walkStatements $Node.Expression $Nesting
            if ($Node.Arguments) {
                foreach ($arg in $Node.Arguments) {
                    & $walkStatements $arg $Nesting
                }
            }
            return
        }

        if ($Node -is [System.Management.Automation.Language.MemberExpressionAst]) {
            & $walkStatements $Node.Expression $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.IndexExpressionAst]) {
            & $walkStatements $Node.Target $Nesting
            & $walkStatements $Node.Index $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.BinaryExpressionAst]) {
            if ($Node.Operator -in $logicalOps) {
                $state.CognitiveComplexity += (& $countLogicalSequences $Node)
                $walkLogicalLeaves = $null
                $walkLogicalLeaves = {
                    param($expr)
                    if ($null -eq $expr) { return }
                    if ($expr -is [System.Management.Automation.Language.BinaryExpressionAst] -and $expr.Operator -in $logicalOps) {
                        & $walkLogicalLeaves $expr.Left
                        & $walkLogicalLeaves $expr.Right
                        return
                    }
                    if ($expr -is [System.Management.Automation.Language.ParenExpressionAst] -and
                        $expr.Pipeline -is [System.Management.Automation.Language.PipelineAst] -and
                        $expr.Pipeline.PipelineElements.Count -eq 1 -and
                        $expr.Pipeline.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) {
                        & $walkLogicalLeaves $expr.Pipeline.PipelineElements[0].Expression
                        return
                    }
                    if ($expr -is [System.Management.Automation.Language.UnaryExpressionAst]) {
                        & $walkLogicalLeaves $expr.Child
                        return
                    }
                    & $walkStatements $expr $Nesting
                }
                & $walkLogicalLeaves $Node
                return
            }
            & $walkStatements $Node.Left $Nesting
            & $walkStatements $Node.Right $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.UnaryExpressionAst] -or
            $Node -is [System.Management.Automation.Language.ConvertExpressionAst] -or
            $Node -is [System.Management.Automation.Language.AttributedExpressionAst]) {
            & $walkStatements $Node.Child $Nesting
            return
        }

        if ($Node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
            foreach ($nested in $Node.NestedExpressions) {
                & $walkStatements $nested $Nesting
            }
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

    $localEnums = @{}
    foreach ($typeDef in $ScriptBlockAst.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.TypeDefinitionAst] -and $node.IsEnum
            }, $true)) {
        $memberNames = @($typeDef.Members | ForEach-Object { $_.Name })
        if ($memberNames.Count -gt 0) {
            $localEnums[$typeDef.Name] = $memberNames
        }
    }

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

        # Check enclosing function's ValidateSet or enum type constraint for direct parameter switches
        $enclosingFn = $sw.Parent
        while ($null -ne $enclosingFn -and $enclosingFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
            $enclosingFn = $enclosingFn.Parent
        }

        $closedValues = @()
        $closedSource = $null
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
                                $closedValues += $posArg.Value
                            }
                        }
                        if ($closedValues.Count -gt 0) {
                            $closedSource = 'ValidateSet'
                        }
                    } elseif ($attr -is [System.Management.Automation.Language.TypeConstraintAst] -and $closedValues.Count -eq 0) {
                        $typeFullName = $attr.TypeName.FullName
                        $typeShortName = $attr.TypeName.Name
                        if ($localEnums.ContainsKey($typeFullName)) {
                            $closedValues = @($localEnums[$typeFullName])
                            $closedSource = "enum '$typeFullName'"
                        } elseif ($localEnums.ContainsKey($typeShortName)) {
                            $closedValues = @($localEnums[$typeShortName])
                            $closedSource = "enum '$typeShortName'"
                        } else {
                            $reflectionType = $attr.TypeName.GetReflectionType()
                            if ($null -ne $reflectionType -and $reflectionType.IsEnum) {
                                $closedValues = @([System.Enum]::GetNames($reflectionType))
                                $closedSource = "enum '$($reflectionType.Name)'"
                            }
                        }
                    }
                }
            }
        }

        # Collect handled literal or static enum member clause labels (unwrapping parenthesized expressions)
        $handledLabels = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($clause in $sw.Clauses) {
            $labelNode = $clause.Item1
            while ($null -ne $labelNode) {
                if ($labelNode -is [System.Management.Automation.Language.ParenExpressionAst]) {
                    $labelNode = $labelNode.Pipeline
                    continue
                }
                if ($labelNode -is [System.Management.Automation.Language.PipelineAst] -and $labelNode.PipelineElements.Count -eq 1) {
                    $labelNode = $labelNode.PipelineElements[0]
                    continue
                }
                if ($labelNode -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    $labelNode = $labelNode.Expression
                    continue
                }
                break
            }
            if ($labelNode -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                [void]$handledLabels.Add($labelNode.Value)
            } elseif ($labelNode -is [System.Management.Automation.Language.MemberExpressionAst] -and
                      $labelNode.Static -and
                      $labelNode.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                [void]$handledLabels.Add($labelNode.Member.Value)
            }
        }

        if ($closedValues.Count -gt 0) {
            $missing = @($closedValues | Where-Object { -not $handledLabels.Contains($_) })
            if ($missing.Count -gt 0 -and -not $hasDefault) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Non-exhaustive switch on $closedSource parameter '`$$discriminatorName': missing case(s) [$($missing -join ', ')] and no 'default' branch." `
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

function Measure-UnionSwitchExhaustiveness {
    <#
    .SYNOPSIS
        Enforces strict exhaustiveness on switch statements over IntuneHydrationKit closed discriminated unions.
    .DESCRIPTION
        Scans switch statements targeting closed unions (AuthSession, DeleteDecision, LookupResult,
        HydrationOutcome, HydrationResultAction), identified either via an explicit `# exhaustive: <UnionName>`
        comment on the same or preceding line, or automatically from [PSTypeName('IntuneHydrationKit.<Union>')]
        parameters and assignments from known union factories/resolvers.
        Flags:
          - Unknown union names in `# exhaustive:` annotations
          - Non-literal / dynamic switch clauses that cannot be statically verified
          - Unknown / misspelled variant labels (case-sensitive ordinal match)
          - Duplicate variant labels
          - Missing closed-union variants (even when a default branch is present, preventing swallowed-by-default regressions)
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

    $tokens = $null
    $parseErrors = $null
    $fullText = $ScriptBlockAst.Extent.StartScriptPosition.GetFullScript()
    $null = [System.Management.Automation.Language.Parser]::ParseInput($fullText, [ref]$tokens, [ref]$parseErrors)
    $commentTokens = @($tokens | Where-Object { $_.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment })

    $unwrapClauseAst = {
        param([System.Management.Automation.Language.Ast]$ClauseAst)
        $current = $ClauseAst
        while ($null -ne $current) {
            if ($current -is [System.Management.Automation.Language.ParenExpressionAst]) {
                $current = $current.Pipeline
                continue
            }
            if ($current -is [System.Management.Automation.Language.PipelineAst] -and $current.PipelineElements.Count -eq 1) {
                $current = $current.PipelineElements[0]
                continue
            }
            if ($current -is [System.Management.Automation.Language.CommandExpressionAst]) {
                $current = $current.Expression
                continue
            }
            break
        }
        return $current
    }

    $resolveTopLevelRhsCommand = {
        param([System.Management.Automation.Language.Ast]$RhsAst)
        $cursor = $RhsAst
        while ($null -ne $cursor) {
            if ($cursor -is [System.Management.Automation.Language.PipelineAst] -and $cursor.PipelineElements.Count -gt 0) {
                $cursor = $cursor.PipelineElements[-1]
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.CommandExpressionAst]) {
                $cursor = $cursor.Expression
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.ParenExpressionAst]) {
                $cursor = $cursor.Pipeline
                continue
            }
            break
        }
        if ($cursor -is [System.Management.Automation.Language.CommandAst]) {
            return $cursor
        }
        return $null
    }

    $testSwitchParamEnabled = {
        param(
            [System.Management.Automation.Language.CommandAst]$CmdAst,
            [string]$ParamName
        )
        foreach ($elem in $CmdAst.CommandElements) {
            if ($elem -is [System.Management.Automation.Language.CommandParameterAst] -and
                $elem.ParameterName -ieq $ParamName) {
                if ($null -eq $elem.Argument) { return $true }
                return ($elem.Argument.Extent.Text.Trim() -ine '$false')
            }
        }
        return $false
    }

    $resolveVarUnionMap = {
        param([System.Management.Automation.Language.FunctionDefinitionAst]$FnAst)
        $map = @{}
        if ($null -eq $FnAst) { return $map }

        $params = @()
        if ($FnAst.Body.ParamBlock) {
            $params = @($FnAst.Body.ParamBlock.Parameters)
        } elseif ($FnAst.Parameters) {
            $params = @($FnAst.Parameters)
        }
        foreach ($p in $params) {
            foreach ($attr in $p.Attributes) {
                if ($attr -is [System.Management.Automation.Language.AttributeAst] -and
                    $attr.TypeName.Name -eq 'PSTypeName' -and
                    $attr.PositionalArguments.Count -gt 0 -and
                    $attr.PositionalArguments[0] -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    $typeName = $attr.PositionalArguments[0].Value
                    if ($script:ClosedUnionPSTypeMap.ContainsKey($typeName)) {
                        $map[$p.Name.VariablePath.UserPath] = $script:ClosedUnionPSTypeMap[$typeName]
                    }
                }
            }
        }

        $assignments = $FnAst.Body.FindAll({
                param($n)
                if ($n -isnot [System.Management.Automation.Language.AssignmentStatementAst] -or
                    $n.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) {
                    return $false
                }
                $ownerFn = $n.Parent
                while ($null -ne $ownerFn -and $ownerFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                    $ownerFn = $ownerFn.Parent
                }
                return ($ownerFn -eq $FnAst)
            }, $true)
        foreach ($assign in $assignments) {
            $topCmd = & $resolveTopLevelRhsCommand $assign.Right
            if ($null -eq $topCmd) { continue }
            $cmdName = Get-NormalizedCommandName -CommandAst $topCmd
            if (-not $cmdName) { continue }
            if ($script:ClosedUnionFactoryMap.ContainsKey($cmdName)) {
                $map[$assign.Left.VariablePath.UserPath] = $script:ClosedUnionFactoryMap[$cmdName]
            } elseif ($cmdName -ieq 'Select-HydrationExistingMatch' -and (& $testSwitchParamEnabled $topCmd 'AsLookupResult')) {
                $map[$assign.Left.VariablePath.UserPath] = 'LookupResult'
            }
        }

        return $map
    }

    $resolveConditionMember = {
        param([System.Management.Automation.Language.Ast]$CondAst)
        $cursor = $CondAst
        while ($null -ne $cursor) {
            if ($cursor -is [System.Management.Automation.Language.PipelineAst] -and $cursor.PipelineElements.Count -eq 1) {
                $cursor = $cursor.PipelineElements[0]
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.CommandExpressionAst]) {
                $cursor = $cursor.Expression
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.ParenExpressionAst]) {
                $cursor = $cursor.Pipeline
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.ConvertExpressionAst]) {
                $cursor = $cursor.Child
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.SubExpressionAst] -and $cursor.SubExpression.Statements.Count -eq 1) {
                $cursor = $cursor.SubExpression.Statements[0]
                continue
            }
            if ($cursor -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and
                $cursor.NestedExpressions.Count -eq 1 -and
                $cursor.Extent.Text -match '^"\$\(.+\)"$') {
                $cursor = $cursor.NestedExpressions[0]
                continue
            }
            break
        }
        if ($cursor -is [System.Management.Automation.Language.MemberExpressionAst] -and
            $cursor.Expression -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $cursor.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
            return $cursor
        }
        return $null
    }

    $consumedAnnotationOffsets = [System.Collections.Generic.HashSet[int]]::new()

    $switches = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.SwitchStatementAst]
        }, $true)

    foreach ($sw in $switches) {
        $unionName = $null
        $switchLine = $sw.Extent.StartLineNumber

        # 1. Explicit `# exhaustive: <UnionName>` annotation on same or preceding line
        foreach ($tok in $commentTokens) {
            if ($tok.Extent.StartLineNumber -eq $switchLine -or $tok.Extent.StartLineNumber -eq ($switchLine - 1)) {
                if ($tok.Text -match '#\s*exhaustive:\s*([A-Za-z0-9_]+)') {
                    [void]$consumedAnnotationOffsets.Add($tok.Extent.StartOffset)
                    $requested = $Matches[1]
                    if (-not $script:ClosedUnionRegistry.Contains($requested)) {
                        $violations.Add((New-AiLintDiagnostic `
                                    -Message "Unknown closed union '$requested' in '# exhaustive:' annotation. Known unions: [$($script:ClosedUnionRegistry.Keys -join ', ')]." `
                                    -Extent $sw.Extent `
                                    -RuleName 'Measure-UnionSwitchExhaustiveness' `
                                    -Severity 'Error'))
                        $unionName = '__INVALID__'
                    } else {
                        $unionName = $requested
                    }
                    break
                }
            }
        }

        if ($unionName -eq '__INVALID__') {
            continue
        }

        # 2. Automatic detection from [PSTypeName] parameter or known union factory/resolver assignment
        if (-not $unionName) {
            $enclosingFn = $sw.Parent
            while ($null -ne $enclosingFn -and $enclosingFn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) {
                $enclosingFn = $enclosingFn.Parent
            }
            if ($null -ne $enclosingFn) {
                $varUnionMap = & $resolveVarUnionMap $enclosingFn
                $memberNode = & $resolveConditionMember $sw.Condition
                if ($null -ne $memberNode) {
                    $targetVar = $memberNode.Expression.VariablePath.UserPath
                    if ($varUnionMap.ContainsKey($targetVar)) {
                        $candidateUnion = $varUnionMap[$targetVar]
                        $expectedProp = $script:ClosedUnionDiscriminatorMap[$candidateUnion]
                        if ($expectedProp -and $memberNode.Member.Value -ieq $expectedProp) {
                            $unionName = $candidateUnion
                        }
                    }
                }
            }
        }

        if (-not $unionName) {
            continue
        }

        $expectedVariants = $script:ClosedUnionRegistry[$unionName]
        $expectedSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$expectedVariants, [System.StringComparer]::Ordinal)
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

        foreach ($clause in $sw.Clauses) {
            $labelNode = & $unwrapClauseAst $clause.Item1
            $label = $null
            if ($labelNode -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $label = $labelNode.Value
            } elseif ($labelNode -is [System.Management.Automation.Language.MemberExpressionAst] -and
                      $labelNode.Static -and
                      $labelNode.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $label = $labelNode.Member.Value
            }

            if ($null -eq $label) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Non-literal clause '$($clause.Item1.Extent.Text)' cannot be statically verified for closed union '$unionName'." `
                            -Extent $clause.Item1.Extent `
                            -RuleName 'Measure-UnionSwitchExhaustiveness' `
                            -Severity 'Error'))
                continue
            }

            if (-not $expectedSet.Contains($label)) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Unknown variant '$label' for closed union '$unionName'. Allowed variants: [$($expectedVariants -join ', ')]." `
                            -Extent $clause.Item1.Extent `
                            -RuleName 'Measure-UnionSwitchExhaustiveness' `
                            -Severity 'Error'))
                continue
            }

            if (-not $seen.Add($label)) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Duplicate variant '$label' in switch for closed union '$unionName'." `
                            -Extent $clause.Item1.Extent `
                            -RuleName 'Measure-UnionSwitchExhaustiveness' `
                            -Severity 'Error'))
            }
        }

        $missing = @($expectedVariants | Where-Object { -not $seen.Contains($_) })
        if ($missing.Count -gt 0) {
            $hasDefault = ($null -ne $sw.Default)
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Non-exhaustive switch on closed union '$unionName': missing variant(s) [$($missing -join ', ')] (hasDefault=$hasDefault; default cannot swallow unhandled union variants)." `
                        -Extent $sw.Extent `
                        -RuleName 'Measure-UnionSwitchExhaustiveness' `
                        -Severity 'Error'))
        }
    }

    foreach ($tok in $commentTokens) {
        if ($tok.Text -match '#\s*exhaustive:' -and -not $consumedAnnotationOffsets.Contains($tok.Extent.StartOffset)) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Orphaned '# exhaustive:' annotation '$($tok.Text.Trim())' is not attached to a switch statement on the same or next line." `
                        -Extent $tok.Extent `
                        -RuleName 'Measure-UnionSwitchExhaustiveness' `
                        -Severity 'Error'))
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
    $relPath = ConvertTo-AiLintRelativePath -FilePath $ScriptBlockAst.Extent.File
    if ($relPath -and $relPath -in $script:AiLintConfig.ApprovedStateOwnerFiles) {
        return $violations.ToArray()
    }

    # 1. Direct assignments ($script:X = ..., $script:X.Y = ..., $script:X['k'] = ...)
    $assignments = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst]
        }, $true)

    foreach ($assign in $assignments) {
        if (Test-ScriptScopeTargetAst -Node $assign.Left) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Direct `$script:* state mutation '$($assign.Left.Extent.Text)' outside approved state-owner files." `
                        -Extent $assign.Extent `
                        -RuleName 'Measure-ScriptScopeStateMutation' `
                        -Severity 'Error'))
        }
    }

    # 2. Unary increment/decrement ($script:n++, ++$script:n, $script:obj.Count--)
    $unaryMutations = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.UnaryExpressionAst] -and
            $node.TokenKind -in @(
                [System.Management.Automation.Language.TokenKind]::PlusPlus
                [System.Management.Automation.Language.TokenKind]::MinusMinus
                [System.Management.Automation.Language.TokenKind]::PostfixPlusPlus
                [System.Management.Automation.Language.TokenKind]::PostfixMinusMinus
            )
        }, $true)

    foreach ($unary in $unaryMutations) {
        if (Test-ScriptScopeTargetAst -Node $unary.Child) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Direct `$script:* state mutation '$($unary.Extent.Text)' outside approved state-owner files." `
                        -Extent $unary.Extent `
                        -RuleName 'Measure-ScriptScopeStateMutation' `
                        -Severity 'Error'))
        }
    }

    # 3. Mutating collection/dictionary methods on $script:* state ($script:List.Add(...), $script:Map.Clear())
    $mutatingMethods = @(
        'Add', 'AddRange', 'Insert', 'Remove', 'RemoveAt', 'RemoveAll',
        'Clear', 'Set', 'Push', 'Pop', 'Enqueue', 'Dequeue',
        'TryAdd', 'TryRemove', 'Sort', 'Reverse'
    )
    $memberCalls = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
            $node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
            $node.Member.Value -in $mutatingMethods
        }, $true)

    foreach ($call in $memberCalls) {
        if (Test-ScriptScopeTargetAst -Node $call.Expression) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Direct `$script:* state mutation '$($call.Extent.Text)' outside approved state-owner files." `
                        -Extent $call.Extent `
                        -RuleName 'Measure-ScriptScopeStateMutation' `
                        -Severity 'Error'))
        }
    }

    # 4. Set-Variable / New-Variable / Remove-Variable / Clear-Variable with -Scope Script (or script:* name)
    $varMutatingCmds = @('Set-Variable', 'sv', 'set', 'New-Variable', 'nv', 'Remove-Variable', 'rv', 'Clear-Variable', 'clv')
    $varCmds = $ScriptBlockAst.FindAll({
            param($node)
            if ($node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
            $cmdName = Get-NormalizedCommandName -CommandAst $node
            return ($cmdName -and $cmdName -in $varMutatingCmds)
        }, $true)

    foreach ($cmd in $varCmds) {
        $targetsScriptScope = $false
        for ($i = 1; $i -lt $cmd.CommandElements.Count; $i++) {
            $elem = $cmd.CommandElements[$i]
            if ($elem -is [System.Management.Automation.Language.CommandParameterAst]) {
                $valNode = if ($null -ne $elem.Argument) { $elem.Argument } elseif (($i + 1) -lt $cmd.CommandElements.Count) { $cmd.CommandElements[$i + 1] } else { $null }
                if ($elem.ParameterName -eq 'Scope' -and $null -ne $valNode -and $valNode.Extent.Text.Trim("'", '"') -ieq 'Script') {
                    $targetsScriptScope = $true
                    break
                }
                if ($elem.ParameterName -eq 'Name' -and $null -ne $valNode -and $valNode.Extent.Text.Trim("'", '"') -match '(?i)^script:') {
                    $targetsScriptScope = $true
                    break
                }
            } elseif ($elem -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $elem.Value -match '(?i)^script:') {
                $targetsScriptScope = $true
                break
            }
        }
        if ($targetsScriptScope) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Direct `$script:* state mutation via '$($cmd.Extent.Text.Trim())' outside approved state-owner files." `
                        -Extent $cmd.Extent `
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
    $normalized = ConvertTo-AiLintRelativePath -FilePath $ScriptBlockAst.Extent.File
    $transportDir = $script:AiLintConfig.ApprovedGraphTransportDir
    if ($normalized -match "(?i)^$([regex]::Escape($transportDir))/") {
        return $violations.ToArray()
    }

    $blockedNames = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@('Invoke-MgGraphRequest', 'Invoke-MgRestMethod'),
        [System.StringComparer]::OrdinalIgnoreCase
    )

    $calls = $ScriptBlockAst.FindAll({
            param($node)
            if ($node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
            $bareName = Get-NormalizedCommandName -CommandAst $node
            if (-not $bareName) { return $false }
            if ($blockedNames.Contains($bareName)) { return $true }
            $alias = Get-Alias -Name $bareName -ErrorAction SilentlyContinue
            return ($null -ne $alias -and $alias.ResolvedCommandName -ieq 'Invoke-MgGraphRequest')
        }, $true)

    foreach ($call in $calls) {
        $violations.Add((New-AiLintDiagnostic `
                    -Message "Direct '$($call.GetCommandName())' call outside '$transportDir/'. Route Graph traffic through transport helpers." `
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

    # 1. Start-Sleep -Seconds <literal> / -Seconds:<literal> / -Milliseconds <literal> / positional <literal> / numeric string
    $sleepCalls = $ScriptBlockAst.FindAll({
            param($node)
            if ($node -isnot [System.Management.Automation.Language.CommandAst]) { return $false }
            $cmdName = Get-NormalizedCommandName -CommandAst $node
            return ($cmdName -and $cmdName -in @('Start-Sleep', 'sleep'))
        }, $true)

    foreach ($cmd in $sleepCalls) {
        for ($i = 1; $i -lt $cmd.CommandElements.Count; $i++) {
            $elem = $cmd.CommandElements[$i]
            $candidateNode = if ($elem -is [System.Management.Automation.Language.CommandParameterAst]) {
                $elem.Argument
            } else {
                $elem
            }
            $numVal = Get-NumericLiteralValue -Node $candidateNode
            if ($null -ne $numVal) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Magic sleep duration literal '$numVal' in '$($cmd.Extent.Text.Trim())'. Use a named constant or parameter." `
                            -Extent $cmd.Extent `
                            -RuleName 'Measure-RetryTimeoutMagicNumber' `
                            -Severity 'Warning'))
                break
            }
        }
    }

    # 2. Commands passing literal values to -TimeoutSec / -MaxRetries / -RetryDelaySeconds / -RetryIntervalSec (space or colon syntax)
    $timeoutParamNames = @('TimeoutSec', 'MaxRetries', 'RetryDelaySeconds', 'RetryIntervalSec', 'RetryCount', 'DelaySeconds', 'DelayMs')
    $allCmds = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst]
        }, $true)

    foreach ($cmd in $allCmds) {
        for ($i = 1; $i -lt $cmd.CommandElements.Count; $i++) {
            $elem = $cmd.CommandElements[$i]
            if ($elem -is [System.Management.Automation.Language.CommandParameterAst] -and
                $elem.ParameterName -in $timeoutParamNames) {
                $valNode = if ($null -ne $elem.Argument) {
                    $elem.Argument
                } elseif (($i + 1) -lt $cmd.CommandElements.Count) {
                    $cmd.CommandElements[$i + 1]
                } else {
                    $null
                }
                $numVal = Get-NumericLiteralValue -Node $valNode
                if ($null -ne $numVal) {
                    $violations.Add((New-AiLintDiagnostic `
                                -Message "Magic retry/timeout literal '-$($elem.ParameterName) $numVal' in '$($cmd.GetCommandName())'. Bind to a named constant or parameter." `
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
        $litVal = $null
        if ($cmp.Left -is [System.Management.Automation.Language.VariableExpressionAst]) {
            $candidate = Get-NumericLiteralValue -Node $cmp.Right
            if ($null -ne $candidate) {
                $varSide = $cmp.Left
                $litVal = $candidate
            }
        } elseif ($cmp.Right -is [System.Management.Automation.Language.VariableExpressionAst]) {
            $candidate = Get-NumericLiteralValue -Node $cmp.Left
            if ($null -ne $candidate) {
                $varSide = $cmp.Right
                $litVal = $candidate
            }
        }
        if ($null -ne $varSide -and
            $varSide.VariablePath.UserPath -match $retryVarPattern -and
            $varSide.VariablePath.UserPath -notmatch $statusVarExclusion -and
            $litVal -gt 1) {
            $violations.Add((New-AiLintDiagnostic `
                        -Message "Magic retry/timeout bound '$($cmp.Extent.Text.Trim())'. Extract '$litVal' to a named constant or parameter." `
                        -Extent $cmp.Extent `
                        -RuleName 'Measure-RetryTimeoutMagicNumber' `
                        -Severity 'Warning'))
        }
    }

    # 4. Retry/attempt range loops with literal bounds (e.g., foreach ($attempt in 1..5))
    $foreachLoops = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.ForEachStatementAst]
        }, $true)

    foreach ($loop in $foreachLoops) {
        $loopVarName = $loop.Variable.VariablePath.UserPath
        if ($loopVarName -notmatch $retryVarPattern -or $loopVarName -match $statusVarExclusion) {
            continue
        }
        $ranges = $loop.Condition.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and
                $n.Operator -eq [System.Management.Automation.Language.TokenKind]::DotDot
            }, $true)
        foreach ($range in $ranges) {
            $leftNum = Get-NumericLiteralValue -Node $range.Left
            $rightNum = Get-NumericLiteralValue -Node $range.Right
            $boundNum = if ($null -ne $rightNum -and $rightNum -gt 1) { $rightNum } elseif ($null -ne $leftNum -and $leftNum -gt 1) { $leftNum } else { $null }
            if ($null -ne $boundNum) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Magic retry range bound '$($range.Extent.Text.Trim())' in foreach (`$$loopVarName). Extract '$boundNum' to a named constant or parameter." `
                            -Extent $range.Extent `
                            -RuleName 'Measure-RetryTimeoutMagicNumber' `
                            -Severity 'Warning'))
            }
        }
    }

    # 5. Method timeout literals (e.g., $process.WaitForExit(2000), $handle.WaitOne(5000), [Task]::Delay(500))
    $timeoutMethods = @('WaitForExit', 'Wait', 'WaitOne', 'Delay')
    $methodCalls = $ScriptBlockAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
            $node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and
            $node.Member.Value -in $timeoutMethods -and
            $null -ne $node.Arguments -and
            $node.Arguments.Count -gt 0
        }, $true)

    foreach ($call in $methodCalls) {
        foreach ($arg in $call.Arguments) {
            $numVal = Get-NumericLiteralValue -Node $arg
            if ($null -ne $numVal) {
                $violations.Add((New-AiLintDiagnostic `
                            -Message "Magic timeout literal '$numVal' in '$($call.Extent.Text.Trim())'. Extract to a named constant or parameter." `
                            -Extent $call.Extent `
                            -RuleName 'Measure-RetryTimeoutMagicNumber' `
                            -Severity 'Warning'))
                break
            }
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
                    $n -is [System.Management.Automation.Language.DoWhileStatementAst] -or
                    $n -is [System.Management.Automation.Language.DoUntilStatementAst] -or
                    $n -is [System.Management.Automation.Language.TernaryExpressionAst] -or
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

            # Require genuine unchanged parameter-forwarding pass-through (no transforming logic/expressions)
            $hasTransformation = $fn.Body.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.BinaryExpressionAst] -or
                    $n -is [System.Management.Automation.Language.UnaryExpressionAst] -or
                    $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -or
                    $n -is [System.Management.Automation.Language.MemberExpressionAst] -or
                    $n -is [System.Management.Automation.Language.IndexExpressionAst] -or
                    $n -is [System.Management.Automation.Language.ConvertExpressionAst] -or
                    $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or
                    $n -is [System.Management.Automation.Language.SubExpressionAst] -or
                    $n -is [System.Management.Automation.Language.ArrayExpressionAst] -or
                    $n -is [System.Management.Automation.Language.ScriptBlockExpressionAst]
                }, $true).Count -gt 0
            if ($hasTransformation) { continue }

            $assignments = @($fn.Body.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.AssignmentStatementAst]
                    }, $true))
            $hasNonPassThroughAssignment = $false
            foreach ($assign in $assignments) {
                $isDirectCommandCapture = (
                    ($assign.Right -is [System.Management.Automation.Language.CommandAst]) -or
                    (
                        $assign.Right -is [System.Management.Automation.Language.PipelineAst] -and
                        $assign.Right.PipelineElements.Count -eq 1 -and
                        $assign.Right.PipelineElements[0] -is [System.Management.Automation.Language.CommandAst]
                    )
                )
                if ($isDirectCommandCapture) {
                    continue
                }

                $rhsExpr = $null
                if ($assign.Right -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    $rhsExpr = $assign.Right.Expression
                } elseif ($assign.Right -is [System.Management.Automation.Language.PipelineAst] -and
                          $assign.Right.PipelineElements.Count -eq 1 -and
                          $assign.Right.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) {
                    $rhsExpr = $assign.Right.PipelineElements[0].Expression
                }

                $isSplatTable = ($rhsExpr -is [System.Management.Automation.Language.HashtableAst])
                $isParamAlias = (
                    $rhsExpr -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $rhsExpr.VariablePath.UserPath -in $declaredParams
                )
                if (-not ($isSplatTable -or $isParamAlias)) {
                    $hasNonPassThroughAssignment = $true
                    break
                }
            }
            if ($hasNonPassThroughAssignment) { continue }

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

function Get-AiLintRuleActualMap {
    <#
    .SYNOPSIS
        Computes exact per-key actual values for a ratcheted AI-lint rule across parsed module ASTs.
    .DESCRIPTION
        - For count-based rules (Measure-ScriptScopeStateMutation, Measure-DynamicDomainAddMember):
          maps RelPath -> exact violation count (> 0).
        - For per-function metric rules (Measure-CognitiveComplexity, Measure-MaxNestingDepth,
          Measure-MaxFunctionLines):
          maps "RelPath::FunctionName" -> exact numeric metric value for every function exceeding
          the configured threshold (preventing an already-over-threshold function from silently
          growing worse or hiding a second violating function).
    .OUTPUTS
        [hashtable]
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'Measure-ScriptScopeStateMutation',
            'Measure-DynamicDomainAddMember',
            'Measure-MaxNestingDepth',
            'Measure-CognitiveComplexity',
            'Measure-MaxFunctionLines'
        )]
        [string]$RuleName,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$ModuleFileAsts
    )

    $actual = [ordered]@{}
    $config = Get-AiLintConfig

    switch ($RuleName) {
        'Measure-CognitiveComplexity' {
            $threshold = [int]$config.MaxCognitiveComplexity
            foreach ($entry in $ModuleFileAsts.GetEnumerator()) {
                foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $entry.Value)) {
                    $m = Get-FunctionMetrics -FunctionAst $fn
                    if ($m.CognitiveComplexity -gt $threshold) {
                        $key = "$($entry.Key)::$($fn.Name)"
                        if ($actual.Contains($key)) {
                            $actual[$key] = [Math]::Max([int]$actual[$key], [int]$m.CognitiveComplexity)
                        } else {
                            $actual[$key] = [int]$m.CognitiveComplexity
                        }
                    }
                }
            }
        }
        'Measure-MaxNestingDepth' {
            $threshold = [int]$config.MaxNestingDepth
            foreach ($entry in $ModuleFileAsts.GetEnumerator()) {
                foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $entry.Value)) {
                    $m = Get-FunctionMetrics -FunctionAst $fn
                    if ($m.MaxNestingDepth -gt $threshold) {
                        $key = "$($entry.Key)::$($fn.Name)"
                        if ($actual.Contains($key)) {
                            $actual[$key] = [Math]::Max([int]$actual[$key], [int]$m.MaxNestingDepth)
                        } else {
                            $actual[$key] = [int]$m.MaxNestingDepth
                        }
                    }
                }
            }
        }
        'Measure-MaxFunctionLines' {
            $threshold = [int]$config.MaxFunctionLines
            foreach ($entry in $ModuleFileAsts.GetEnumerator()) {
                foreach ($fn in (Get-TopLevelAndNamedFunction -ScriptBlockAst $entry.Value)) {
                    $m = Get-FunctionMetrics -FunctionAst $fn
                    if ($m.CodeLines -gt $threshold) {
                        $key = "$($entry.Key)::$($fn.Name)"
                        if ($actual.Contains($key)) {
                            $actual[$key] = [Math]::Max([int]$actual[$key], [int]$m.CodeLines)
                        } else {
                            $actual[$key] = [int]$m.CodeLines
                        }
                    }
                }
            }
        }
        default {
            foreach ($entry in $ModuleFileAsts.GetEnumerator()) {
                $hits = @(& $RuleName -ScriptBlockAst $entry.Value)
                if ($hits.Count -gt 0) {
                    $actual[$entry.Key] = [int]$hits.Count
                }
            }
        }
    }

    $sorted = @{}
    foreach ($k in ($actual.Keys | Sort-Object)) {
        $sorted[$k] = $actual[$k]
    }
    return $sorted
}

function Test-AiLintBaselineRatchet {
    <#
    .SYNOPSIS
        Evaluates per-file or per-function actual metric/violation values against a monotonic ceiling baseline.
    .DESCRIPTION
        Enforces three invariants for a ratcheted AI-lint rule:
        1. Keys not listed in the baseline must have 0 violations / not exceed threshold (all new code starts clean).
        2. Listed keys must never exceed their recorded ceiling.
        3. Listed ceilings must not be stale (higher than actual value) and must not point to
           keys that no longer violate — forcing baseline ceilings to move strictly downward.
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

    foreach ($entryKey in ($ActualCountsByFile.Keys | Sort-Object)) {
        $actual = [int]$ActualCountsByFile[$entryKey]
        if ($actual -le 0) { continue }

        if (-not $BaselineCeilingsByFile.ContainsKey($entryKey)) {
            $failures.Add("$RuleName`: '$entryKey' has value $actual but is not in Tests/ai-lint-baseline.json (new/unlisted entries must be clean).")
            continue
        }

        $ceiling = [int]$BaselineCeilingsByFile[$entryKey]
        if ($actual -gt $ceiling) {
            $failures.Add("$RuleName`: '$entryKey' has value $actual, exceeding baseline ceiling $ceiling.")
        } elseif ($actual -lt $ceiling) {
            $failures.Add("$RuleName`: '$entryKey' improved to $actual below stale baseline ceiling $ceiling. Ratchet Tests/ai-lint-baseline.json downward to $actual.")
        }
    }

    foreach ($baselineKey in ($BaselineCeilingsByFile.Keys | Sort-Object)) {
        $ceiling = [int]$BaselineCeilingsByFile[$baselineKey]
        $actual = if ($ActualCountsByFile.ContainsKey($baselineKey)) { [int]$ActualCountsByFile[$baselineKey] } else { 0 }
        if ($actual -eq 0) {
            $failures.Add("$RuleName`: '$baselineKey' is now clean (or no longer exists) but still has stale baseline ceiling $ceiling. Remove it from Tests/ai-lint-baseline.json.")
        }
    }

    return $failures.ToArray()
}

function Test-AiLintBaselineMonotonicity {
    <#
    .SYNOPSIS
        Mechanically enforces that HEAD's Tests/ai-lint-baseline.json never weakens or expands relative to the base branch.
    .DESCRIPTION
        Compares HEAD's baseline against the merge-base baseline and rejects:
        - Any threshold increase (e.g., maxCognitiveComplexity raised from 15 to 20).
        - Any newly added rule key under rules.
        - Any newly added file/function entry key under an existing rule.
        - Any ceiling increase for an existing entry key.
        Decreasing ceilings or removing entries is always permitted.
    .OUTPUTS
        [string[]] List of monotonicity violation messages (empty when strictly non-increasing).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [hashtable]$BaseBaseline,

        [Parameter(Mandatory)]
        [hashtable]$HeadBaseline
    )

    $failures = [System.Collections.Generic.List[string]]::new()

    if ($BaseBaseline.ContainsKey('thresholds') -and $HeadBaseline.ContainsKey('thresholds')) {
        foreach ($thresholdKey in ($HeadBaseline.thresholds.Keys | Sort-Object)) {
            if (-not $BaseBaseline.thresholds.ContainsKey($thresholdKey)) {
                continue
            }
            $baseThreshold = [int]$BaseBaseline.thresholds[$thresholdKey]
            $headThreshold = [int]$HeadBaseline.thresholds[$thresholdKey]
            if ($headThreshold -gt $baseThreshold) {
                $failures.Add("Baseline threshold '$thresholdKey' increased from $baseThreshold to $headThreshold (weakening thresholds is forbidden).")
            }
        }
    }

    $baseRules = if ($BaseBaseline.ContainsKey('rules') -and $BaseBaseline.rules) { $BaseBaseline.rules } else { @{} }
    $headRules = if ($HeadBaseline.ContainsKey('rules') -and $HeadBaseline.rules) { $HeadBaseline.rules } else { @{} }

    foreach ($ruleName in ($headRules.Keys | Sort-Object)) {
        if (-not $baseRules.ContainsKey($ruleName)) {
            $failures.Add("Baseline added new rule '$ruleName' that was not present on the base branch.")
            continue
        }

        $baseEntries = $baseRules[$ruleName]
        $headEntries = $headRules[$ruleName]
        foreach ($entryKey in ($headEntries.Keys | Sort-Object)) {
            $headVal = [int]$headEntries[$entryKey]
            if (-not $baseEntries.ContainsKey($entryKey)) {
                $failures.Add("$ruleName`: baseline added new entry '$entryKey' ($headVal) not present on the base branch.")
                continue
            }
            $baseVal = [int]$baseEntries[$entryKey]
            if ($headVal -gt $baseVal) {
                $failures.Add("$ruleName`: baseline raised ceiling for '$entryKey' from $baseVal to $headVal.")
            }
        }
    }

    return $failures.ToArray()
}

function Invoke-AiLintBaseBranchBaselineCheck {
    <#
    .SYNOPSIS
        Evaluates HEAD's AI-lint baseline against the merge-base commit of the target branch.
    .DESCRIPTION
        Resolves the git merge-base against origin/$GitHubBaseRef (in PR CI) or local base refs
        (origin/dev, dev, origin/main). In PR CI ($GitHubBaseRef set), fails hard if the merge-base
        cannot be resolved (e.g. shallow fetch-depth: 1 checkout) so the monotonic guard cannot
        silently pass. Skips visibly only when an explicit opt-in override is set, when a local run
        has no base ref, or when the base commit predates Tests/ai-lint-baseline.json.
    .OUTPUTS
        [pscustomobject] with Status ('Passed' | 'Skipped' | 'Failed'), Reason, and Failures.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$RepoRoot,

        [Parameter(Mandatory)]
        [hashtable]$HeadBaseline,

        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$GitHubBaseRef = $env:GITHUB_BASE_REF,

        [Parameter()]
        [bool]$AllowBaselineIncrease = ($env:IHK_ALLOW_AI_LINT_BASELINE_INCREASE -eq '1')
    )

    if ($AllowBaselineIncrease) {
        return [pscustomobject]@{
            Status   = 'Skipped'
            Reason   = 'IHK_ALLOW_AI_LINT_BASELINE_INCREASE=1 opt-in override is set.'
            Failures = [string[]]@()
        }
    }

    $isPrCi = -not [string]::IsNullOrWhiteSpace($GitHubBaseRef)
    $candidateRefs = if ($isPrCi) {
        @("origin/$GitHubBaseRef", $GitHubBaseRef)
    } else {
        @('origin/dev', 'dev', 'origin/main')
    }

    $mergeBase = $null
    foreach ($ref in $candidateRefs) {
        $probe = (& git -C $RepoRoot merge-base HEAD $ref 2>$null)
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($probe)) {
            $mergeBase = $probe.Trim()
            break
        }
    }

    if (-not $mergeBase) {
        if ($isPrCi) {
            return [pscustomobject]@{
                Status   = 'Failed'
                Reason   = "Could not resolve merge-base for PR base ref '$GitHubBaseRef'."
                Failures = [string[]]@(
                    "PR CI could not resolve git merge-base for GITHUB_BASE_REF='$GitHubBaseRef' (checked: $($candidateRefs -join ', ')). Ensure actions/checkout uses fetch-depth: 0 so the monotonic baseline check cannot be bypassed."
                )
            }
        }

        return [pscustomobject]@{
            Status   = 'Skipped'
            Reason   = "No local base ref ($($candidateRefs -join ', ')) is available for merge-base comparison."
            Failures = [string[]]@()
        }
    }

    & git -C $RepoRoot cat-file -e "${mergeBase}:Tests/ai-lint-baseline.json" 2>$null
    if ($LASTEXITCODE -ne 0) {
        return [pscustomobject]@{
            Status   = 'Skipped'
            Reason   = "Merge-base commit $mergeBase does not yet contain Tests/ai-lint-baseline.json (initial introduction)."
            Failures = [string[]]@()
        }
    }

    $baseJson = (& git -C $RepoRoot show "${mergeBase}:Tests/ai-lint-baseline.json" 2>$null) -join "`n"
    $baseBaseline = $baseJson | ConvertFrom-Json -AsHashtable

    $monotonicFailures = @(Test-AiLintBaselineMonotonicity `
            -BaseBaseline $baseBaseline `
            -HeadBaseline $HeadBaseline)

    if ($monotonicFailures.Count -gt 0) {
        return [pscustomobject]@{
            Status   = 'Failed'
            Reason   = "Baseline weakened relative to merge-base $mergeBase."
            Failures = [string[]]$monotonicFailures
        }
    }

    return [pscustomobject]@{
        Status   = 'Passed'
        Reason   = "Baseline is monotonically non-increasing relative to merge-base $mergeBase."
        Failures = [string[]]@()
    }
}

Export-ModuleMember -Function @(
    'Get-AiLintConfig'
    'Set-AiLintConfig'
    'Get-FunctionMetrics'
    'Get-AiLintRuleActualMap'
    'Measure-CognitiveComplexity'
    'Measure-MaxNestingDepth'
    'Measure-MaxFunctionLines'
    'Measure-SwitchExhaustiveness'
    'Measure-UnionSwitchExhaustiveness'
    'Measure-UntypedParameter'
    'Measure-DynamicDomainAddMember'
    'Measure-NoEmptyCatchBlock'
    'Measure-ScriptScopeStateMutation'
    'Measure-GraphTransportBoundary'
    'Measure-RetryTimeoutMagicNumber'
    'Measure-BooleanFlagSoup'
    'Find-SingleCallerPassThroughWrappers'
    'Test-AiLintBaselineRatchet'
    'Test-AiLintBaselineMonotonicity'
    'Invoke-AiLintBaseBranchBaselineCheck'
)
