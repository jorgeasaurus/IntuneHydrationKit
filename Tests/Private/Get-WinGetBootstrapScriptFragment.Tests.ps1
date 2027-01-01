#Requires -Modules Pester

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The bootstrap runs against stubs of these cmdlets.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The stubs have the parameters that the bootstrap uses.')]
param()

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
        $result.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeTrue
        $result | Should -Match 'System\.Security\.AccessControl\.MutexSecurity'
        $result | Should -Match 'System\.Threading\.MutexAcl'
        $result | Should -Match 'System\.Threading\.ThreadingAclExtensions'
        $result | Should -Match 'GetConstructor'
        $result | Should -Match "S-1-5-18"
        $result | Should -Match "S-1-5-32-544"
        $result | Should -Match 'if \(\$mutexAcquired\) \{\r?\n\s+Remove-Item -Path \$stagingRoot'
        $result | Should -Match 'Get-AuthenticodeSignature'
        $result | Should -Match 'SecurityProtocol -bor \[Net.SecurityProtocolType\]::Tls12'
        $result.Contains('$lockPath = Join-Path -Path $hydrationRoot -ChildPath ''WinGetBootstrap.lock''') | Should -BeTrue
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

    Context 'When SYSTEM bootstraps WinGet' {
        BeforeAll {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $source = New-Item -Path (Join-Path $TestDrive 'source') -ItemType Directory -Force
            $bundle = New-Item -Path (Join-Path $source 'bundle') -ItemType Directory -Force
            # The real bundle holds one package per architecture. Each stub winget.exe names its package.
            foreach ($architecture in @('x64', 'arm64')) {
                $payload = New-Item -Path (Join-Path $source "payload-$architecture") -ItemType Directory -Force
                Set-Content -Path (Join-Path $payload 'winget.exe') -Value "stub $architecture"
                [System.IO.Compression.ZipFile]::CreateFromDirectory($payload, (Join-Path $bundle "AppInstaller_$architecture.msix"))
            }
            $script:BundleZip = Join-Path $source 'bundle.zip'
            [System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $script:BundleZip)

            # An older bundle without an ARM64 package.
            Remove-Item -Path (Join-Path $bundle 'AppInstaller_arm64.msix')
            $script:X64OnlyBundleZip = Join-Path $source 'bundle-x64.zip'
            [System.IO.Compression.ZipFile]::CreateFromDirectory($bundle, $script:X64OnlyBundleZip)

            $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
            $fragment = $fragment.Replace('[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem', '$true')
            # File access rules need Windows. The bootstrap tests stub the lock ACL.
            $lockCall = 'Protect-WinGetBootstrapLock -Path $lockPath'
            $fragment.Contains($lockCall) | Should -BeTrue
            $fragment = $fragment.Replace($lockCall, '$script:Events.Add(''protect lock'')')
            $script:SystemFragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
            $script:BootstrapMutexName = 'Global\IntuneHydrationKit-WinGetBootstrap'
        }

        BeforeEach {
            $script:Events = [System.Collections.Generic.List[string]]::new()
            $script:Signatures = @{}
            $script:DownloadProgress = [System.Collections.Generic.List[string]]::new()
            $script:DownloadUris = [System.Collections.Generic.List[string]]::new()
            $script:BundleSource = $script:BundleZip
            function Write-TestLog { param([string]$Message, [string]$Level) $script:Events.Add("log $Message") }
            function Invoke-WebRequest {
                param($Uri, $OutFile, $TimeoutSec, [switch]$UseBasicParsing)
                $script:Events.Add("download $(Split-Path $OutFile -Leaf)")
                $script:DownloadProgress.Add("$ProgressPreference")
                $script:DownloadUris.Add("$Uri")
                Copy-Item -Path $script:BundleSource -Destination $OutFile
            }
            function Get-AuthenticodeSignature {
                param($FilePath)
                $name = Split-Path $FilePath -Leaf
                $script:Events.Add("signature $name")
                $signature = $script:Signatures[$name]
                if (-not $signature) { $signature = @{ Status = 'Valid'; Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond, S=Washington, C=US' } }
                $certificate = if ($signature.Subject) { [pscustomobject]@{ Subject = $signature.Subject } }
                [pscustomobject]@{ Status = $signature.Status; SignerCertificate = $certificate }
            }
            function Start-Process {
                param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru)
                $script:Events.Add("run $(Split-Path $FilePath -Leaf)")
                [pscustomobject]@{ ExitCode = 0 }
            }
            . ([scriptblock]::Create($script:SystemFragment))

            $script:SavedProgramW6432 = $env:ProgramW6432
            $script:SavedArchitecture = @{ Native = $env:PROCESSOR_ARCHITECTURE; Wow = $env:PROCESSOR_ARCHITEW6432 }
            # The tests must not depend on the architecture of the machine that runs them.
            $env:PROCESSOR_ARCHITECTURE = 'AMD64'
            $env:PROCESSOR_ARCHITEW6432 = $null
            $env:ProgramW6432 = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Root = Join-Path $env:ProgramW6432 'IntuneHydrationKit'
            $script:WinGetExe = Join-Path $script:Root 'WinGet' 'winget.exe'
        }

        AfterEach {
            $env:ProgramW6432 = $script:SavedProgramW6432
            $env:PROCESSOR_ARCHITECTURE = $script:SavedArchitecture.Native
            $env:PROCESSOR_ARCHITEW6432 = $script:SavedArchitecture.Wow
        }

        It 'Should install the <Expected> packages when PROCESSOR_ARCHITECTURE is <Native> and PROCESSOR_ARCHITEW6432 is <Wow>' -ForEach @(
            @{ Native = 'AMD64'; Wow = $null; Expected = 'x64' }
            @{ Native = 'x86'; Wow = 'AMD64'; Expected = 'x64' }
            @{ Native = $null; Wow = $null; Expected = 'x64' }
            @{ Native = 'ARM64'; Wow = $null; Expected = 'arm64' }
            @{ Native = 'x86'; Wow = 'ARM64'; Expected = 'arm64' }
            @{ Native = 'AMD64'; Wow = 'ARM64'; Expected = 'arm64' }
        ) {
            $env:PROCESSOR_ARCHITECTURE = $Native
            $env:PROCESSOR_ARCHITEW6432 = $Wow

            Get-WinGetExecutablePath | Should -Be $WinGetExe

            Get-Content -Path $WinGetExe | Should -Be "stub $Expected"
            $DownloadUris | Should -Be @("https://aka.ms/vs/17/release/vc_redist.$Expected.exe", 'https://aka.ms/getwinget')
            @($Events | Where-Object { $_ -like 'run *' }) | Should -Be @("run vc_redist.$Expected.exe")
        }

        It 'Should fall back to the x64 package and its VC++ runtime on ARM64 when the bundle has no ARM64 package' {
            $env:PROCESSOR_ARCHITECTURE = 'ARM64'
            $script:BundleSource = $script:X64OnlyBundleZip

            Get-WinGetExecutablePath | Should -Be $WinGetExe

            Get-Content -Path $WinGetExe | Should -Be 'stub x64'
            $DownloadUris | Should -Be @(
                'https://aka.ms/vs/17/release/vc_redist.arm64.exe'
                'https://aka.ms/getwinget'
                'https://aka.ms/vs/17/release/vc_redist.x64.exe'
            )
            @($Events | Where-Object { $_ -like 'run *' }) | Should -Be @('run vc_redist.arm64.exe', 'run vc_redist.x64.exe')
        }

        It 'Should check both signatures before use and remove the staging folder' {
            Get-WinGetExecutablePath | Should -Be $WinGetExe

            @($Events | Where-Object { $_ -notlike 'log *' }) | Should -Be @(
                'protect lock'
                'download vc_redist.x64.exe', 'signature vc_redist.x64.exe', 'run vc_redist.x64.exe'
                'download Microsoft.DesktopAppInstaller.msixbundle', 'signature Microsoft.DesktopAppInstaller.msixbundle'
                'signature AppInstaller_x64.msix'
            )
            Join-Path $Root 'WinGetBootstrap' | Should -Not -Exist
            $WinGetExe | Should -Exist
        }

        It 'Should download without a progress bar and keep the preference of the script' {
            $ProgressPreference = 'Continue'

            Get-WinGetExecutablePath | Should -Be $WinGetExe

            $DownloadProgress | Should -Be @('SilentlyContinue', 'SilentlyContinue')
            $ProgressPreference | Should -Be 'Continue'
        }

        It 'Should refuse a WinGet bundle with <Case>' -ForEach @(
            @{ Case = 'a changed file'; Status = 'HashMismatch'; Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, C=US' }
            @{ Case = 'no signature'; Status = 'NotSigned'; Subject = $null }
            @{ Case = 'another signer'; Status = 'Valid'; Subject = 'CN=Microsoft Corporation, O=Contoso, C=US' }
            @{ Case = 'a longer organization name'; Status = 'Valid'; Subject = 'CN=x, O=Microsoft Corporation Ltd, C=US' }
        ) {
            $Signatures['Microsoft.DesktopAppInstaller.msixbundle'] = @{ Status = $Status; Subject = $Subject }

            { Get-WinGetExecutablePath } | Should -Throw '*does not have a valid Microsoft signature*'
            $WinGetExe | Should -Not -Exist
            Join-Path $Root 'WinGetBootstrap' | Should -Not -Exist
        }

        It 'Should not run an unsigned VC++ installer, and still install WinGet' {
            $Signatures['vc_redist.x64.exe'] = @{ Status = 'NotSigned'; Subject = $null }

            Get-WinGetExecutablePath | Should -Be $WinGetExe
            $Events | Should -Not -Contain 'run vc_redist.x64.exe'
            ($Events -join "`n") | Should -Match 'VC\+\+ bootstrap failed: .*valid Microsoft signature'
        }

        It 'Should refuse an App Installer package with <Case>' -ForEach @(
            @{ Case = 'a changed file'; Status = 'HashMismatch'; Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, C=US' }
            @{ Case = 'no signature'; Status = 'NotSigned'; Subject = $null }
            @{ Case = 'another signer'; Status = 'Valid'; Subject = 'CN=Microsoft Corporation, O=Contoso, C=US' }
        ) {
            $Signatures['AppInstaller_x64.msix'] = @{ Status = $Status; Subject = $Subject }

            { Get-WinGetExecutablePath } | Should -Throw '*does not have a valid Microsoft signature*'
            $WinGetExe | Should -Not -Exist
            Join-Path $Root 'WinGetBootstrap' | Should -Not -Exist
        }

        It 'Should wait for another bootstrap and use its result' {
            $readyPath = Join-Path $TestDrive ('mutex-ready-' + [guid]::NewGuid().ToString('N'))
            $releasePath = Join-Path $TestDrive ('mutex-release-' + [guid]::NewGuid().ToString('N'))
            $runspace = [runspacefactory]::CreateRunspace()
            $runspace.Open()
            $holder = [powershell]::Create()
            $holder.Runspace = $runspace
            $null = $holder.AddScript({
                    param($MutexName, $ReadyPath, $ReleasePath, $WinGetExePath)
                    $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, $MutexName)
                    $acquired = $false
                    try {
                        $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(10))
                        if (-not $acquired) {
                            throw 'The test holder did not acquire the bootstrap mutex.'
                        }
                        Set-Content -Path $ReadyPath -Value 'ready'
                        $deadline = (Get-Date).AddSeconds(15)
                        while (-not (Test-Path -Path $ReleasePath)) {
                            if ((Get-Date) -ge $deadline) {
                                throw 'The test holder did not receive the release signal.'
                            }
                            Start-Sleep -Milliseconds 50
                        }
                        $wingetDirectory = Split-Path -Path $WinGetExePath
                        if (-not (Test-Path -Path $wingetDirectory)) {
                            $null = New-Item -Path $wingetDirectory -ItemType Directory -Force
                        }
                        Set-Content -Path $WinGetExePath -Value 'stub'
                    } finally {
                        if ($acquired) {
                            $mutex.ReleaseMutex()
                        }
                        $mutex.Dispose()
                    }
                }).AddArgument($BootstrapMutexName).AddArgument($readyPath).AddArgument($releasePath).AddArgument($WinGetExe)
            $holderHandle = $holder.BeginInvoke()

            $deadline = (Get-Date).AddSeconds(10)
            while (-not (Test-Path -Path $readyPath) -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 50
            }
            Test-Path -Path $readyPath | Should -BeTrue

            $releaser = [powershell]::Create()
            $null = $releaser.AddScript({
                    param($ReleasePath)
                    Start-Sleep -Milliseconds 400
                    Set-Content -Path $ReleasePath -Value 'go'
                }).AddArgument($releasePath)
            $releaserHandle = $releaser.BeginInvoke()

            try {
                Get-WinGetExecutablePath | Should -Be $WinGetExe
            } finally {
                $null = $holder.EndInvoke($holderHandle)
                $null = $releaser.EndInvoke($releaserHandle)
                $holder.Dispose()
                $releaser.Dispose()
                $runspace.Dispose()
            }

            $Events | Where-Object { $_ -like 'download *' } | Should -BeNullOrEmpty
            $Events | Should -Contain 'protect lock'
        }

        It 'Should release the mutex after a failure' {
            $Signatures['Microsoft.DesktopAppInstaller.msixbundle'] = @{ Status = 'NotSigned'; Subject = $null }
            { Get-WinGetExecutablePath } | Should -Throw
            $Signatures.Clear()

            Get-WinGetExecutablePath | Should -Be $WinGetExe
        }
    }

    It 'Should generate parseable remediation scripts that tolerate native winget stderr under Stop preference' {
        . $PSScriptRoot/../../Private/WinGet/New-WinGetRemediationScriptContent.ps1
        foreach ($scriptType in @('Detection', 'Remediation')) {
            $content = New-WinGetRemediationScriptContent -PackageIdentifiers @('Contoso.App') -Scope 'system' -ScriptType $scriptType
            $content | Should -Match '\$null = Install-WinGetSystemBootstrap'
            $content.Contains('@($env:PROCESSOR_ARCHITEW6432, $env:PROCESSOR_ARCHITECTURE)') | Should -BeTrue
            $content.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeTrue
            $content | Should -Match 'System\.Security\.AccessControl\.MutexSecurity'
            $content | Should -Match 'System\.Threading\.MutexAcl'
            $content | Should -Match 'if \(\$mutexAcquired\) \{\r?\n\s+Remove-Item -Path \$stagingRoot'
            $content | Should -Match 'SecurityProtocol -bor \[Net.SecurityProtocolType\]::Tls12'
            $content | Should -Match "\`$ErrorActionPreference = 'Continue'"
            $content | Should -Match 'list --id \$PackageIdentifier --exact --upgrade-available'
            $content | Should -Not -Match 'wingetPath upgrade --scope \$scope --accept-source-agreements'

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
