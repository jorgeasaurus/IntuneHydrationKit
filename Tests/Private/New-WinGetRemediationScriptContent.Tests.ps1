#Requires -Modules Pester

BeforeAll {
    $moduleRoot = Resolve-Path (Join-Path $PSScriptRoot '../..')
    . (Join-Path $moduleRoot 'Private/WinGet/Get-WinGetWrapperScriptContent.ps1')
    . (Join-Path $moduleRoot 'Private/WinGet/Get-WinGetBootstrapScriptFragment.ps1')
    . (Join-Path $moduleRoot 'Private/WinGet/New-WinGetRemediationScriptContent.ps1')

    function Invoke-GeneratedRemediationScript {
        param(
            [Parameter(Mandatory)]
            [string]$ScriptContent,

            [Parameter(Mandatory)]
            [string]$FakeWinGetScriptBody
        )

        $workDir = Join-Path -Path $TestDrive -ChildPath ("rem-" + [guid]::NewGuid().ToString('N'))
        New-Item -Path $workDir -ItemType Directory -Force | Out-Null

        $logDir = Join-Path -Path $workDir -ChildPath 'logs'
        New-Item -Path $logDir -ItemType Directory -Force | Out-Null

        # Override Get-HydrationWinGetLogDirectory and Get-WinGetExecutablePath right before they are invoked.
        # Use an in-process scriptblock so 32-bit Windows HRESULT exit codes (e.g. -1978335212) are preserved on POSIX.
        $patched = $ScriptContent + "`n"
        $logOverride = @"
`$env:ProgramFiles = '$($workDir -replace "'", "''")'
function Get-HydrationWinGetLogDirectory { return '$($logDir -replace "'", "''")' }
"@
        $winGetOverride = @"
function Invoke-FakeWinGet {
    $FakeWinGetScriptBody
}
function Get-WinGetExecutablePath {
    return 'Invoke-FakeWinGet'
}
"@
        $patched = $patched -replace '(?m)^\$logDirectory = Get-HydrationWinGetLogDirectory', "$logOverride`n`$logDirectory = Get-HydrationWinGetLogDirectory"
        $patched = $patched -replace '(?m)^\$wingetPath = Get-WinGetExecutablePath', "$winGetOverride`n`$wingetPath = Get-WinGetExecutablePath"

        $scriptFile = Join-Path -Path $workDir -ChildPath 'run.ps1'
        Set-Content -Path $scriptFile -Value $patched -Encoding utf8

        $output = & pwsh -NoLogo -NoProfile -File $scriptFile 2>&1
        return [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output   = ($output | Out-String)
        }
    }
}

Describe 'New-WinGetRemediationScriptContent' {
    It 'Should not match prefix-colliding package IDs like Microsoft.EdgeWebView2Runtime or Anthropic.ClaudeCode in Detection' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge', 'Anthropic.Claude') -Scope system -ScriptType Detection

        $fakeWinGet = @'
Write-Output 'Name                                Id                              Version   Available Source'
Write-Output '----------------------------------------------------------------------------------------------'
Write-Output 'Microsoft Edge WebView2 Runtime     Microsoft.EdgeWebView2Runtime   131.0     132.0     winget'
Write-Output 'Claude Code                         Anthropic.ClaudeCode            1.0.0     1.1.0     winget'
$global:LASTEXITCODE = 0
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'No upgrades needed'
        $result.Output | Should -Not -Match 'Upgrade available for Microsoft\.Edge'
        $result.Output | Should -Not -Match 'Upgrade available for Anthropic\.Claude'
    }

    It 'Should still detect exact package IDs surrounded by whitespace in Detection' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType Detection

        $fakeWinGet = @'
Write-Output 'Name             Id               Version Available Source'
Write-Output 'Microsoft Edge   Microsoft.Edge   131.0   132.0     winget'
$global:LASTEXITCODE = 0
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Pending upgrades: Microsoft\.Edge'
    }

    It 'Should not attempt to upgrade prefix-colliding packages in Remediation' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge', 'Anthropic.Claude') -Scope system -ScriptType Remediation

        $fakeWinGet = @'
if ($args -contains '--id') {
    Write-Output "UNEXPECTED_UPGRADE $($args -join ' ')"
    $global:LASTEXITCODE = 99
    return
}
Write-Output 'Microsoft Edge WebView2 Runtime Microsoft.EdgeWebView2Runtime 131.0 132.0 winget'
Write-Output 'Claude Code Anthropic.ClaudeCode 1.0.0 1.1.0 winget'
$global:LASTEXITCODE = 0
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Not -Match 'UNEXPECTED_UPGRADE'
        $result.Output | Should -Match 'No upgrades were applicable'
    }

    It 'Should treat -1978335212 (no applicable package) as non-fatal during per-package Remediation' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Anthropic.Claude') -Scope system -ScriptType Remediation

        $fakeWinGet = @'
if ($args -contains '--id') {
    Write-Output 'No installed package found matching input criteria.'
    $global:LASTEXITCODE = -1978335212
    return
}
Write-Output 'Claude Anthropic.Claude 1.0.0 1.1.0 winget'
$global:LASTEXITCODE = 0
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'No applicable upgrade found for Anthropic\.Claude'
        $result.Output | Should -Not -Match 'Upgrade failed'
    }
}
