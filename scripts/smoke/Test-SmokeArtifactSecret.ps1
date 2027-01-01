#Requires -Version 7.0

<#
.SYNOPSIS
    Exits 1 when a file to be uploaded holds something shaped like a token.
.DESCRIPTION
    Reads every file under -Path as text and looks for:

    jwt     'eyJ' + base64url, a dot, and another base64url run: the header and payload of a JSON Web
            Token (Graph access tokens and GitHub OIDC tokens both have this shape)
    bearer  'Bearer ' followed by 16 or more token characters

    Plain base64 of JSON (for example template content) also starts with 'eyJ', but it has no dot after
    the first run, so it does not match. Findings name the file, the line and the rule, never the match.
    The repository is public, so its artifacts can be downloaded by anyone who is signed in.
.PARAMETER Path
    Files or folders to scan. Folders are scanned recursively.
.EXAMPLE
    ./scripts/smoke/Test-SmokeArtifactSecret.ps1 -Path ./smoke-out
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string[]]$Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$rules = [ordered]@{
    jwt    = 'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'
    bearer = '(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{16,}'
}

$files = @(foreach ($item in $Path) {
        if (Test-Path -LiteralPath $item -PathType Container) {
            Get-ChildItem -LiteralPath $item -File -Recurse -Force
        } elseif (Test-Path -LiteralPath $item -PathType Leaf) {
            Get-Item -LiteralPath $item -Force
        } else {
            Write-Warning "Nothing to scan at '$item'."
        }
    })

$findings = 0
foreach ($file in $files) {
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadLines($file.FullName)) {
        $lineNumber++
        foreach ($rule in $rules.Keys) {
            if ($line -match $rules[$rule]) {
                $findings++
                Write-Host "::error file=$($file.FullName),line=$lineNumber,title=Possible secret::The line matches the '$rule' rule. Do not upload this file."
            }
        }
    }
}

Write-Host "Secret scan: $($files.Count) files, $findings findings."
if ($findings -gt 0) {
    exit 1
}
exit 0
