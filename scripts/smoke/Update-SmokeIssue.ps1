#Requires -Version 7.0

<#
.SYNOPSIS
    Opens, comments on or closes one tracking issue of the smoke run (plan section 9).
.DESCRIPTION
    The issue is the open issue with the label and exactly the title (case included). Lookup:
    gh issue list --label <label> --state open --json number,title, then an exact title match.

    red, no issue      create it (label, assignee), body = -BodyPath (cut at 60,000 characters), the
                       fingerprint and a 'Last seen' line
    red, issue open    when the newest comment with a fingerprint (or the issue body, if no comment has
                       one) has the same fingerprint, edit its 'Last seen' line; otherwise add a comment
    green, issue open  comment 'Green again' with the run link, then close it
    green, no issue    nothing

    Every gh call goes through -GhCommand. With -WhatIf the reads run and the writes are only reported.
    Returns the action taken: none, create, comment, update-last-seen or close.
.PARAMETER Repository
    owner/name.
.PARAMETER Title
    Exact issue title, for example 'Weekly tenant smoke test failing'.
.PARAMETER State
    red or green.
.PARAMETER BodyPath
    Markdown for the issue body or the comment. Required for red.
.PARAMETER Fingerprint
    Identifies the finding set; the same set gives the same fingerprint.
.PARAMETER RunUrl
    Link to the workflow run.
.PARAMETER Assignee
    Assignee of a new issue.
.PARAMETER Label
    Label of the tracking issues.
.PARAMETER GhCommand
    The GitHub CLI command. Tests pass a fake.
.EXAMPLE
    ./scripts/smoke/Update-SmokeIssue.ps1 -Repository $env:GITHUB_REPOSITORY -Title 'Weekly tenant smoke test failing' -State red -BodyPath ./report/summary.md -Fingerprint $fp -RunUrl $url
#>
[CmdletBinding(SupportsShouldProcess)]
[OutputType([string])]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
    [string]$Repository,

    [Parameter(Mandatory)]
    [string]$Title,

    [Parameter(Mandatory)]
    [ValidateSet('red', 'green')]
    [string]$State,

    [Parameter()]
    [string]$BodyPath,

    [Parameter()]
    [string]$Fingerprint,

    [Parameter(Mandatory)]
    [string]$RunUrl,

    [Parameter()]
    [string]$Assignee = 'jorgeasaurus',

    [Parameter()]
    [string]$Label = 'smoke-test',

    [Parameter()]
    [string]$GhCommand = 'gh'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ghExecutable = $GhCommand

function Invoke-SmokeGh {
    param([string[]]$Arguments)

    $global:LASTEXITCODE = 0
    $output = & $ghExecutable @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "gh $($Arguments[0]) $($Arguments[1]) failed with exit code $LASTEXITCODE."
    }
    return $output
}

function Write-SmokeBodyFile {
    param([string]$Text)

    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "smoke-issue-$([guid]::NewGuid().ToString('N')).md"
    Set-Content -LiteralPath $path -Value $Text -Encoding utf8NoBOM
    return $path
}

$marker = '<!-- smoke-fingerprint: {0} -->'
$lastSeen = "Last seen: $RunUrl ($((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) UTC)"
if ($State -eq 'red' -and -not ($BodyPath -and (Test-Path -LiteralPath $BodyPath -PathType Leaf))) {
    throw 'A red state needs -BodyPath.'
}

$open = @((Invoke-SmokeGh -Arguments @('issue', 'list', '--repo', $Repository, '--label', $Label, '--state', 'open', '--json', 'number,title', '--limit', '100')) -join "`n" | ConvertFrom-Json)
$issue = $open | Where-Object { $_ -and $_.title -ceq $Title } | Sort-Object number | Select-Object -First 1

if ($State -eq 'green') {
    if (-not $issue) {
        return 'none'
    }
    if ($PSCmdlet.ShouldProcess("#$($issue.number) '$Title'", 'Comment green again and close')) {
        $null = Invoke-SmokeGh -Arguments @('issue', 'close', "$($issue.number)", '--repo', $Repository, '--comment', "Green again: $RunUrl")
    }
    return 'close'
}

# GitHub refuses an issue body or comment over 65,536 characters.
$text = (Get-Content -LiteralPath $BodyPath -Raw).TrimEnd()
if ($text.Length -gt 60000) {
    $text = "$($text.Substring(0, 60000))`n`nTruncated. The full summary is on the run: $RunUrl"
}
$body = "$text`n`n$($marker -f $Fingerprint)`n$lastSeen`n"
if (-not $issue) {
    if ($PSCmdlet.ShouldProcess("'$Title'", 'Create issue')) {
        $file = Write-SmokeBodyFile -Text $body
        try {
            $null = Invoke-SmokeGh -Arguments @('issue', 'create', '--repo', $Repository, '--title', $Title, '--label', $Label, '--assignee', $Assignee, '--body-file', $file)
        } finally {
            Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        }
    }
    return 'create'
}

# --slurp wraps the pages in one array: [[page 1], [page 2]].
$pages = (Invoke-SmokeGh -Arguments @('api', "repos/$Repository/issues/$($issue.number)/comments", '--paginate', '--slurp')) -join "`n" | ConvertFrom-Json -NoEnumerate
$comments = @($pages | ForEach-Object { $_ } | ForEach-Object { $_ })
$previous = $comments | Where-Object { $_ -and $_.body -match '<!-- smoke-fingerprint: ' } | Select-Object -Last 1
if (-not $previous) {
    $view = (Invoke-SmokeGh -Arguments @('issue', 'view', "$($issue.number)", '--repo', $Repository, '--json', 'body')) -join "`n" | ConvertFrom-Json
    $previous = [pscustomobject]@{ id = $null; body = $view.body }
}

if ($Fingerprint -and $previous.body -match [regex]::Escape(($marker -f $Fingerprint))) {
    $updated = $previous.body -replace '(?m)^Last seen: .*$', $lastSeen
    if ($PSCmdlet.ShouldProcess("#$($issue.number) '$Title'", 'Update the last seen line')) {
        $file = Write-SmokeBodyFile -Text $updated
        try {
            if ($previous.id) {
                $null = Invoke-SmokeGh -Arguments @('api', '--method', 'PATCH', "repos/$Repository/issues/comments/$($previous.id)", '-F', "body=@$file")
            } else {
                $null = Invoke-SmokeGh -Arguments @('issue', 'edit', "$($issue.number)", '--repo', $Repository, '--body-file', $file)
            }
        } finally {
            Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        }
    }
    return 'update-last-seen'
}

if ($PSCmdlet.ShouldProcess("#$($issue.number) '$Title'", 'Comment')) {
    $file = Write-SmokeBodyFile -Text $body
    try {
        $null = Invoke-SmokeGh -Arguments @('issue', 'comment', "$($issue.number)", '--repo', $Repository, '--body-file', $file)
    } finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
}
return 'comment'
