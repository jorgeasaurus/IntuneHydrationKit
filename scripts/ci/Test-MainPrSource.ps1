<#
.SYNOPSIS
    Fails a pull request into main unless it comes from dev, backmerge/*, or hotfix/* in this repository.

.DESCRIPTION
    Feature pull requests target dev. main gets dev through a release merge, and a hotfix on main
    gets a back-merge into dev the same day. Inputs come from environment variables so the workflow
    never interpolates event data into the shell:

    BASE_REF           Base branch of the pull request.
    HEAD_REF           Head branch of the pull request.
    HEAD_REPOSITORY    owner/repo of the head branch.
    TARGET_REPOSITORY  owner/repo of this repository.

    Branch names compare case-sensitively and must match to the end of the string (\z, not $, which in .NET also
    matches before a trailing newline). Repository names compare case-insensitively, as GitHub does.

.EXAMPLE
    $env:BASE_REF = 'main'; $env:HEAD_REF = 'dev'
    $env:HEAD_REPOSITORY = $env:TARGET_REPOSITORY = 'jorgeasaurus/IntuneHydrationKit'
    pwsh -NoLogo -NoProfile -File scripts/ci/Test-MainPrSource.ps1
#>
[CmdletBinding()]
param()

$baseRef = $env:BASE_REF
$headRef = $env:HEAD_REF

if (-not [string]::Equals($baseRef, 'main', [System.StringComparison]::Ordinal)) {
    Write-Output "Base branch is '$baseRef', not main. The main source guard does not apply."
    exit 0
}

if ([string]::Equals($env:HEAD_REPOSITORY, $env:TARGET_REPOSITORY, [System.StringComparison]::OrdinalIgnoreCase)) {
    $rule = if ([string]::Equals($headRef, 'dev', [System.StringComparison]::Ordinal)) { 'release merge from dev' }
    elseif ($headRef -cmatch '^backmerge/.+\z') { 'backmerge/* branch' }
    elseif ($headRef -cmatch '^hotfix/.+\z') { 'hotfix/* branch' }

    if ($rule) {
        Write-Output "Allowed into main: '$headRef' ($rule) from $env:HEAD_REPOSITORY."
        exit 0
    }
}

Write-Output "::error::Pull requests to main must come from this repository's dev branch (release merge) or a same-repo backmerge/* or hotfix/* branch. Got '$headRef' from $env:HEAD_REPOSITORY. Retarget this pull request to dev (Edit > base: dev)."
exit 1
