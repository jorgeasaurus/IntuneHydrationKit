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
            Log      = (Get-ChildItem -Path $logDir -Filter '*.log' | Get-Content -Raw)
        }
    }
}

Describe 'New-WinGetRemediationScriptContent' {
    It 'Should query each package by exact ID instead of matching the winget upgrade table' {
        foreach ($scriptType in @('Detection', 'Remediation')) {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType $scriptType
            $script | Should -Match 'list --id \$PackageIdentifier --exact --upgrade-available'
            $script | Should -Not -Match 'Get-WinGetPackageMatch'
            $script | Should -Not -Match 'wingetPath upgrade --scope \$scope --accept-source-agreements'
        }
    }

    It 'Should not match prefix-colliding package IDs like Microsoft.EdgeWebView2Runtime or Anthropic.ClaudeCode in Detection' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge', 'Anthropic.Claude') -Scope system -ScriptType Detection

        $fakeWinGet = @'
if ($args[0] -ne 'list' -or $args -notcontains '--exact' -or $args -notcontains '--upgrade-available') {
    Write-Output "UNEXPECTED $($args -join ' ')"
    $global:LASTEXITCODE = 99
    return
}
Write-Output 'No installed package found matching input criteria.'
$global:LASTEXITCODE = -1978335212
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'No upgrades needed'
        $result.Output | Should -Not -Match 'Upgrade available for Microsoft\.Edge'
        $result.Output | Should -Not -Match 'Upgrade available for Anthropic\.Claude'
        $result.Output | Should -Not -Match 'UNEXPECTED'
    }

    It 'Should still detect exact package IDs in Detection' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType Detection

        $fakeWinGet = @'
if ($args[0] -eq 'list' -and $args -contains '--id' -and $args -contains 'Microsoft.Edge' -and $args -contains '--exact') {
    Write-Output 'Name             Id               Version Available Source'
    Write-Output '-----------------------------------------------------------'
    Write-Output 'Microsoft Edge   Microsoft.Edge   131.0   132.0     winget'
    $global:LASTEXITCODE = 0
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'Pending upgrades: Microsoft\.Edge'
    }

    It 'Should not attempt to upgrade prefix-colliding packages in Remediation' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge', 'Anthropic.Claude') -Scope system -ScriptType Remediation

        $fakeWinGet = @'
if ($args[0] -eq 'upgrade') {
    Write-Output "UNEXPECTED_UPGRADE $($args -join ' ')"
    $global:LASTEXITCODE = 99
    return
}
Write-Output 'No installed package found matching input criteria.'
$global:LASTEXITCODE = -1978335212
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Not -Match 'UNEXPECTED_UPGRADE'
        $result.Output | Should -Match 'No upgrades were applicable'
    }

    It 'Should treat -1978335212 (no applicable package) as non-fatal during per-package Remediation' {
        $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Anthropic.Claude') -Scope system -ScriptType Remediation

        $fakeWinGet = @'
if ($args[0] -eq 'list') {
    Write-Output 'Name    Id                 Version Available Source'
    Write-Output '----------------------------------------------------'
    Write-Output 'Claude  Anthropic.Claude   1.0.0   1.1.0     winget'
    $global:LASTEXITCODE = 0
    return
}
if ($args -contains '--id') {
    Write-Output 'No installed package found matching input criteria.'
    $global:LASTEXITCODE = -1978335212
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
        $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fakeWinGet

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'No applicable upgrade found for Anthropic\.Claude'
        $result.Output | Should -Not -Match 'Upgrade failed'
    }

    Context 'When WinGet cuts a long package ID' {
        BeforeAll {
            $script:LongIds = @('Microsoft.VCRedist.2015+.x64.Contoso', 'Microsoft.VCRedist.2015+.x86.Contoso')
            # Only the x64 package has an upgrade. The list output still cuts the long ID.
            $script:CutIdWinGet = @'
if ($args[0] -eq 'list') {
    $global:LASTEXITCODE = 0
    if ($args -contains '--id' -and $args[2] -like '*x64*') {
        Write-Output 'Name                         Id                              Version Available Source'
        Write-Output '--------------------------------------------------------------------------------------'
        Write-Output "Microsoft Visual C++ (x64) Microsoft.VCRedist.2015+ELLIPSIS 14.1 14.2 winget"
    } else {
        Write-Output 'No installed package found matching input criteria.'
        $global:LASTEXITCODE = -1978335212
    }
    return
}
if ($args -contains '--id') {
    Write-Output "UPGRADED $($args[2])"
    $global:LASTEXITCODE = 0
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
        }

        It 'Should report only the package that an exact lookup confirms (ellipsis read as <Name>)' -ForEach @(
            @{ Name = 'UTF-8'; CodePoints = @(0x2026) }
            @{ Name = 'code page 437'; CodePoints = @(0x0393, 0x00C7, 0x00AA) }
        ) {
            $ellipsis = -join ($CodePoints | ForEach-Object { [char]$_ })
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers $LongIds -Scope system -ScriptType Detection
            $fake = $CutIdWinGet.Replace('ELLIPSIS', $ellipsis)
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 1
            $result.Output | Should -Match 'Pending upgrades: Microsoft\.VCRedist\.2015\+\.x64\.Contoso\s'
            $result.Output | Should -Not -Match 'x86'
            $result.Output | Should -Not -Match 'UNEXPECTED'
        }

        It 'Should upgrade only the package that an exact lookup confirms' {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers $LongIds -Scope system -ScriptType Remediation
            $fake = $CutIdWinGet.Replace('ELLIPSIS', [string][char]0x2026)
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 0
            $result.Output | Should -Match 'UPGRADED Microsoft\.VCRedist\.2015\+\.x64\.Contoso'
            $result.Output | Should -Not -Match 'UPGRADED Microsoft\.VCRedist\.2015\+\.x86\.Contoso'
        }

        It 'Should detect an upgrade when the winget list header is localized' {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType Detection
            $fake = @'
if ($args[0] -eq 'list' -and $args -contains 'Microsoft.Edge') {
    $header = -join ([char]0x0418, [char]0x043C, [char]0x044F, '  ', [char]0x0418, [char]0x0414)
    Write-Output $header
    Write-Output '------------------------------'
    Write-Output 'Microsoft Edge   Microsoft.Edge   131.0   132.0     winget'
    $global:LASTEXITCODE = 0
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 1
            $result.Output | Should -Match 'Pending upgrades: Microsoft\.Edge'
        }

        It 'Should not treat a spinner dash and a localized no-upgrade message as an available upgrade' {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType Detection
            $fake = @'
if ($args[0] -eq 'list') {
    Write-Output '-'
    Write-Output 'Es wurde kein installiertes Paket gefunden, das den Eingabekriterien entspricht.'
    $global:LASTEXITCODE = 0
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 0
            $result.Output | Should -Match 'No upgrades needed'
            $result.Output | Should -Not -Match 'Upgrade available for Microsoft\.Edge'
        }

        It 'Should not treat a localized no-upgrade message as an available upgrade' {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers @('Microsoft.Edge') -Scope system -ScriptType Detection
            $fake = @'
if ($args[0] -eq 'list') {
    Write-Output 'Es wurde kein installiertes Paket gefunden, das den Eingabekriterien entspricht.'
    $global:LASTEXITCODE = 0
    return
}
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 0
            $result.Output | Should -Match 'No upgrades needed'
            $result.Output | Should -Not -Match 'Upgrade available for Microsoft\.Edge'
        }

        It 'Should fail the run when an upgrade lookup fails' {
            $script = New-WinGetRemediationScriptContent -PackageIdentifiers $LongIds[0] -Scope system -ScriptType Detection
            $fake = @'
if ($args[0] -eq 'list') { $global:LASTEXITCODE = -1978335230; return }
Write-Output "UNEXPECTED $($args -join ' ')"
$global:LASTEXITCODE = 99
'@
            $result = Invoke-GeneratedRemediationScript -ScriptContent $script -FakeWinGetScriptBody $fake

            $result.ExitCode | Should -Be 1
            $result.Log | Should -Match 'Upgrade lookup failed for .* exit code -1978335230'
            $result.Output | Should -Not -Match 'No upgrades needed'
        }
    }
}
