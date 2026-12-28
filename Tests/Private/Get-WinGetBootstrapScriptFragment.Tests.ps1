#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-WinGetBootstrapScriptFragment.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-WinGetWrapperScriptContent.ps1
}

Describe 'Get-WinGetBootstrapScriptFragment' {
    It 'Should generate a reusable ZipFile-based WinGet bootstrap fragment' {
        $result = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'

        $result | Should -Match 'function Get-WinGetExecutablePath'
        $result | Should -Match 'function Get-UserWinGetExecutablePath'
        $result | Should -Match 'function Install-WinGetSystemBootstrap'
        $result | Should -Match 'System\.IO\.Compression\.ZipFile'
        $result | Should -Match "Write-TestLog -Message 'Bootstrapping WinGet for tests\.'"
        $result.Contains('$machineWingetRoot = Join-Path -Path $hydrationRoot -ChildPath ''WinGet''') | Should -BeTrue
        $result.Contains('$stagingRoot = Join-Path -Path $hydrationRoot -ChildPath ''WinGetBootstrap''') | Should -BeTrue
        $result | Should -Match 'if \(-not \$isSystem\)'
        $result | Should -Match '\[string\]::IsNullOrWhiteSpace\(\$env:LOCALAPPDATA\)'
        $result | Should -Match '\[string\]::IsNullOrWhiteSpace\(\$env:ProgramFiles\)'
        $result | Should -Match '\[string\]::IsNullOrWhiteSpace\(\$\{env:ProgramFiles\(x86\)\}\)'
        $result | Should -Match 'winget\.exe could not be located for this user context'
        $result | Should -Not -Match '7zip|7za|Install-WingetWith7Zip'
    }

    It 'Should recognize SYSTEM without its localized account name' {
        $result = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'

        $result.Contains('$isSystem = [System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem') | Should -BeTrue
        $result | Should -Not -Match 'NT AUTHORITY'
    }

    It 'Should not run or stage executables in folders where standard users can create files' {
        $result = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'

        $code = @($result -split '\r?\n' | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
        $code | Should -Not -Match 'ProgramData|GetTempPath|\$env:TEMP|Windows\\Temp'
    }

    It 'Should ignore a winget.exe planted under ProgramData and use the Program Files copy as SYSTEM' {
        $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
        # The tests do not run as SYSTEM, and the stub files are not real executables.
        $fragment = $fragment.Replace("[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem", '$true')
        $fragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
        . ([scriptblock]::Create($fragment))

        $saved = @{ ProgramData = $env:ProgramData; ProgramW6432 = $env:ProgramW6432 }
        try {
            $env:ProgramData = Join-Path $TestDrive 'ProgramData'
            $env:ProgramW6432 = Join-Path $TestDrive 'ProgramFiles'
            $planted = Join-Path $env:ProgramData 'Microsoft.DesktopAppInstaller'
            $trusted = Join-Path $env:ProgramW6432 'IntuneHydrationKit' 'WinGet'
            foreach ($folder in @($planted, $trusted)) {
                $null = New-Item -Path $folder -ItemType Directory -Force
                Set-Content -Path (Join-Path $folder 'winget.exe') -Value 'stub'
            }

            Get-WinGetExecutablePath | Should -Be (Join-Path $trusted 'winget.exe')
        } finally {
            $env:ProgramData = $saved.ProgramData
            $env:ProgramW6432 = $saved.ProgramW6432
        }
    }

    It 'Should return only the winget.exe path even when the bootstrap logger writes to stdout' {
        $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-StdoutLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
        $fragment = $fragment.Replace("[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem", '$true')
        $fragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')

        $script:BootstrapLogEntries = [System.Collections.Generic.List[string]]::new()
        function Write-StdoutLog {
            param([string]$Message, [string]$Level = 'INFO')
            $entry = "[$Level] $Message"
            $script:BootstrapLogEntries.Add($entry)
            Write-Output $entry
        }

        $saved = @{ ProgramW6432 = $env:ProgramW6432 }
        try {
            $env:ProgramW6432 = Join-Path $TestDrive 'BootstrapStdoutTest'
            $expectedWinget = Join-Path $env:ProgramW6432 'IntuneHydrationKit' 'WinGet' 'winget.exe'

            # Stub Install-WinGetSystemBootstrap body to emit stdout via Write-StdoutLog (un-silenced) and plant winget.exe
            $stubBody = @"
    function Install-WinGetSystemBootstrap {
        Write-StdoutLog -Message 'Bootstrapping WinGet for tests.'
        `$null = New-Item -Path `$machineWingetRoot -ItemType Directory -Force
        Set-Content -Path `$machineWingetExe -Value 'stub'
        Write-StdoutLog -Message "Bootstrapped WinGet to '`$machineWingetRoot'."
    }
"@
            # Verify the real fragment silences every Write-StdoutLog call and Install-WinGetSystemBootstrap
            $fragment | Should -Match '\$null = Write-StdoutLog -Message ''Bootstrapping WinGet for tests\.'''
            $fragment | Should -Match '\$null = Install-WinGetSystemBootstrap'

            $testFragment = [regex]::Replace($fragment, '(?ms)^    function Install-WinGetSystemBootstrap \{.*?^    \}', $stubBody)
            . ([scriptblock]::Create($testFragment))

            $resolved = Get-WinGetExecutablePath
            $resolved | Should -BeOfType [string]
            $resolved | Should -Be $expectedWinget
            $script:BootstrapLogEntries.Count | Should -Be 2
        } finally {
            $env:ProgramW6432 = $saved.ProgramW6432
        }
    }

    It 'Should generate parseable remediation scripts that tolerate native winget stderr under Stop preference' {
        . $PSScriptRoot/../../Private/WinGet/New-WinGetRemediationScriptContent.ps1
        foreach ($scriptType in @('Detection', 'Remediation')) {
            $content = New-WinGetRemediationScriptContent -PackageIdentifiers @('Contoso.App') -Scope 'system' -ScriptType $scriptType
            $content | Should -Match '\$null = Install-WinGetSystemBootstrap'
            $content | Should -Match "\`$ErrorActionPreference = 'Continue'"
            $content | Should -Match '\$scanExitCode = \$LASTEXITCODE'
            $content | Should -Match 'Upgrade scan failed for \$scopeLabel scope with exit code \$scanExitCode'

            $parseErrors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseInput($content, [ref]$null, [ref]$parseErrors)
            $parseErrors | Should -BeNullOrEmpty
        }
    }

    It 'Should generate a parseable log directory fallback helper' {
        $result = Get-WinGetLogDirectoryScriptFragment

        $result | Should -Match 'function Test-HydrationWinGetLogDirectory'
        $result | Should -Match 'function Get-HydrationWinGetLogDirectory'
        $result | Should -Match 'Microsoft\\IntuneManagementExtension\\Logs'
        $result | Should -Match 'IntuneHydrationKit\\Logs'
        $result | Should -Match 'IntuneHydrationKit-LogProbe'
        $result | Should -Match 'No writable log directory was available'

        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($result, [ref]$null, [ref]$parseErrors)
        $parseErrors | Should -BeNullOrEmpty
    }
}
