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
        $result.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeFalse
        $result | Should -Not -Match 'System\.Threading\.Mutex'
        $result | Should -Not -Match 'MutexSecurity'
        $result | Should -Not -Match 'MutexAcl'
        $result | Should -Match 'function Assert-WinGetBootstrapPathSecure'
        $result | Should -Match 'function Protect-WinGetBootstrapPath'
        $result | Should -Match 'function Test-WinGetBootstrapPrivilegedSid'
        $result | Should -Match "S-1-5-18"
        $result | Should -Match "S-1-5-32-544"
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$programFilesRoot'
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$hydrationRoot'
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$machineWingetRoot'
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$machineWingetExe'
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$lockPath'
        $result | Should -Match 'Assert-WinGetBootstrapPathSecure -Path \$machineWingetExe\r?\n\s+if \(Test-WinGetExecutable -Path \$machineWingetExe\)'
        $result | Should -Match "\`$lockStream = Open-WinGetBootstrapLock -Path \`$lockPath"
        $result | Should -Match 'if \(\$lockStream\) \{\r?\n\s+Remove-Item -Path \$stagingRoot'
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

    It 'Should emit exclusive lock-file serialization and omit the old global mutex name' {
        $result = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'

        $result.Contains('WinGetBootstrap.lock') | Should -BeTrue
        $result.Contains('$lockStream = Open-WinGetBootstrapLock -Path $lockPath') | Should -BeTrue
        $result | Should -Match 'function Open-WinGetBootstrapLock'
        $result | Should -Match 'System\.IO\.FileMode\]::CreateNew'
        $result | Should -Match 'System\.IO\.FileSystemAclExtensions'
        $result.Contains('[string]$Path') | Should -BeTrue
        $result.Contains('[System.Security.AccessControl.FileSystemRights]$rights') | Should -BeTrue
        $result.Contains('[System.IO.FileShare]::None') | Should -BeTrue
        $result.Contains('[int]4096') | Should -BeTrue
        $result.Contains('[System.IO.FileOptions]::None') | Should -BeTrue
        $result.Contains('[System.Security.AccessControl.FileSecurity]$security') | Should -BeTrue
        $result | Should -Match 'Start-Sleep -Seconds 2'
        $result | Should -Match 'Another WinGet bootstrap did not finish in time'
        $result.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeFalse
        $result | Should -Not -Match 'New-WinGetBootstrapMutex'
        $result | Should -Not -Match 'WaitOne'
    }

    It 'Should keep the five Reference samples on the lock file and off the old mutex name' {
        $sampleRoot = Join-Path $PSScriptRoot '../../Reference'
        foreach ($sampleName in @(
                'Detect-WinGetPackage-Sample.ps1'
                'Install-WinGetPackage-Sample.ps1'
                'Uninstall-WinGetPackage-Sample.ps1'
                'Detect-WinGetAppUpdates-Sample.ps1'
                'Remediate-WinGetAppUpdates-Sample.ps1'
            )) {
            $content = Get-Content -LiteralPath (Join-Path $sampleRoot $sampleName) -Raw
            $content.Contains('WinGetBootstrap.lock') | Should -BeTrue -Because $sampleName
            $content.Contains('$lockStream = Open-WinGetBootstrapLock -Path $lockPath') | Should -BeTrue -Because $sampleName
            $content | Should -Match 'function Assert-WinGetBootstrapPathSecure' -Because $sampleName
            $content.Contains('Assert-WinGetBootstrapPathSecure -Path $machineWingetRoot') | Should -BeTrue -Because $sampleName
            $content.Contains('Assert-WinGetBootstrapPathSecure -Path $machineWingetExe') | Should -BeTrue -Because $sampleName
            $content.Contains('[System.Security.AccessControl.FileSystemRights]$rights') | Should -BeTrue -Because $sampleName
            $content.Contains('[int]4096') | Should -BeTrue -Because $sampleName
            $content.Contains('[System.Security.AccessControl.FileSecurity]$security') | Should -BeTrue -Because $sampleName
            $content.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeFalse -Because $sampleName
            $content | Should -Not -Match 'New-WinGetBootstrapMutex' -Because $sampleName
        }
    }

    It 'Should ignore a winget.exe planted under ProgramData and use the Program Files copy as SYSTEM' {
        $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
        # The tests do not run as SYSTEM, and the stub files are not real executables.
        $fragment = $fragment.Replace("[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem", '$true')
        $fragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
        # File access rules need Windows. This test checks path selection, so stub the ACL checks.
        $assertFunction = [regex]::Match($fragment, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
        $assertFunction | Should -Not -BeNullOrEmpty
        $fragment = $fragment.Replace($assertFunction, @'
    function Assert-WinGetBootstrapPathSecure {
        param([string]$Path)
    }
'@)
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

    It 'Should not execute a machine winget.exe as SYSTEM when a path check fails' {
        $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
        $fragment = $fragment.Replace("[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem", '$true')
        $fragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$script:ExecutedWinGet = $true; $global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
        $assertFunction = [regex]::Match($fragment, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
        $assertFunction | Should -Not -BeNullOrEmpty
        $fragment = $fragment.Replace($assertFunction, @'
    function Assert-WinGetBootstrapPathSecure {
        param([string]$Path)
        throw "The WinGet bootstrap path '$Path' can be written by 'S-1-5-32-545'."
    }
'@)
        . ([scriptblock]::Create($fragment))

        $saved = @{ ProgramW6432 = $env:ProgramW6432 }
        try {
            $script:ExecutedWinGet = $false
            $env:ProgramW6432 = Join-Path $TestDrive 'InsecureProgramFiles'
            $trusted = Join-Path $env:ProgramW6432 'IntuneHydrationKit' 'WinGet'
            $null = New-Item -Path $trusted -ItemType Directory -Force
            Set-Content -Path (Join-Path $trusted 'winget.exe') -Value 'stub'

            { Get-WinGetExecutablePath } | Should -Throw '*can be written by*'
            $script:ExecutedWinGet | Should -BeFalse
        } finally {
            $env:ProgramW6432 = $saved.ProgramW6432
        }
    }

    It 'Should still run the machine WinGet copy in user context without the SYSTEM path checks' {
        $fragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
        $fragment = $fragment.Replace("[System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem", '$false')
        $fragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
        $assertFunction = [regex]::Match($fragment, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
        $assertFunction | Should -Not -BeNullOrEmpty
        $fragment = $fragment.Replace($assertFunction, @'
    function Assert-WinGetBootstrapPathSecure {
        param([string]$Path)
        throw "SYSTEM path checks must not run in user context for '$Path'."
    }
'@)
        . ([scriptblock]::Create($fragment))

        $saved = @{
            ProgramW6432 = $env:ProgramW6432
            LocalAppData = $env:LOCALAPPDATA
            ProgramFiles = $env:ProgramFiles
        }
        try {
            $env:ProgramW6432 = Join-Path $TestDrive 'UserProgramFiles'
            $env:LOCALAPPDATA = Join-Path $TestDrive 'UserLocalAppData'
            $env:ProgramFiles = $env:ProgramW6432
            $trusted = Join-Path $env:ProgramW6432 'IntuneHydrationKit' 'WinGet'
            $null = New-Item -Path $trusted -ItemType Directory -Force
            $null = New-Item -Path $env:LOCALAPPDATA -ItemType Directory -Force
            Set-Content -Path (Join-Path $trusted 'winget.exe') -Value 'stub'
            Mock Get-Command { $null }

            Get-WinGetExecutablePath | Should -Be (Join-Path $trusted 'winget.exe')
        } finally {
            $env:ProgramW6432 = $saved.ProgramW6432
            $env:LOCALAPPDATA = $saved.LocalAppData
            $env:ProgramFiles = $saved.ProgramFiles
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

            $assertFunction = [regex]::Match($fragment, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
            $assertFunction | Should -Not -BeNullOrEmpty
            $fragment = $fragment.Replace($assertFunction, @'
    function Assert-WinGetBootstrapPathSecure {
        param([string]$Path)
    }
'@)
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
            # File access rules need Windows. The bootstrap tests stub the path ACL checks.
            $assertFunction = [regex]::Match($fragment, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
            $protectFunction = [regex]::Match($fragment, '(?ms)^        function Protect-WinGetBootstrapPath \{.*?^        \}').Value
            $assertFunction | Should -Not -BeNullOrEmpty
            $protectFunction | Should -Not -BeNullOrEmpty
            $fragment = $fragment.Replace($assertFunction, @'
    function Assert-WinGetBootstrapPathSecure {
        param([string]$Path)
        $script:Events.Add("assert $Path")
    }
'@)
            $fragment = $fragment.Replace($protectFunction, @'
        function Protect-WinGetBootstrapPath {
            param([string]$Path)
            if ((Split-Path -Path $Path -Leaf) -eq 'WinGetBootstrap.lock') {
                $script:Events.Add('protect lock')
            } else {
                $script:Events.Add('protect directory')
            }
        }
'@)
            $script:SystemFragment = $fragment.Replace('$versionOutput = & $Path --version 2>&1', '$script:Events.Add(''execute winget''); $global:LASTEXITCODE = 0; $versionOutput = ''v1.0''')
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

        It 'Should assert machine WinGet paths before executing an existing winget.exe as SYSTEM' {
            $null = New-Item -Path (Split-Path $WinGetExe) -ItemType Directory -Force
            Set-Content -Path $WinGetExe -Value 'stub'

            Get-WinGetExecutablePath | Should -Be $WinGetExe

            $machineWingetRoot = Split-Path $WinGetExe
            @($Events | Where-Object { $_ -notlike 'log *' }) | Should -Be @(
                "assert $($env:ProgramW6432)", "assert $Root", "assert $machineWingetRoot", "assert $WinGetExe"
                'execute winget'
            )
            $Events | Where-Object { $_ -like 'download *' } | Should -BeNullOrEmpty
        }

        It 'Should check both signatures before use and remove the staging folder' {
            Get-WinGetExecutablePath | Should -Be $WinGetExe

            $programFilesRoot = $env:ProgramW6432
            $machineWingetRoot = Join-Path $Root 'WinGet'
            @($Events | Where-Object { $_ -notlike 'log *' }) | Should -Be @(
                "assert $programFilesRoot", "assert $Root", "assert $machineWingetRoot", "assert $WinGetExe"
                "assert $programFilesRoot", "assert $Root", "assert $(Join-Path $Root 'WinGetBootstrap.lock')"
                'protect lock', "assert $(Join-Path $Root 'WinGetBootstrap.lock')"
                "assert $programFilesRoot", "assert $Root", "assert $machineWingetRoot", "assert $WinGetExe"
                'download vc_redist.x64.exe', 'signature vc_redist.x64.exe', 'run vc_redist.x64.exe'
                'download Microsoft.DesktopAppInstaller.msixbundle', 'signature Microsoft.DesktopAppInstaller.msixbundle'
                'signature AppInstaller_x64.msix'
                "assert $programFilesRoot", "assert $Root", "assert $machineWingetRoot", "assert $WinGetExe"
                'execute winget'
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
            $null = New-Item -Path (Split-Path $WinGetExe) -ItemType Directory -Force
            $script:OtherLock = [System.IO.File]::Open((Join-Path $Root 'WinGetBootstrap.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
            function Start-Sleep {
                param($Seconds)
                $script:Events.Add('wait')
                Set-Content -Path $script:WinGetExe -Value 'stub'
                $script:OtherLock.Dispose()
            }

            try {
                Get-WinGetExecutablePath | Should -Be $WinGetExe
            } finally {
                $script:OtherLock.Dispose()
            }
            $Events | Should -Contain 'wait'
            $Events | Should -Contain 'protect lock'
            $Events | Where-Object { $_ -like 'download *' } | Should -BeNullOrEmpty
        }

        It 'Should let only SYSTEM and Administrators open the lock file' -Skip:(-not ($IsWindows -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators'))) {
            $generated = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
            $body = [regex]::Match($generated, '(?ms)^        function Protect-WinGetBootstrapPath \{.*?^        \}').Value
            $file = Join-Path $TestDrive 'lock.ps1'
            $lock = Join-Path $TestDrive 'WinGetBootstrap.lock'
            Set-Content -Path $file -Value @"
`$ErrorActionPreference = 'Stop'
`$env:OS = 'Windows_NT'
$body
`$stream = [System.IO.File]::Open('$lock', 'OpenOrCreate', 'ReadWrite', 'None')
Protect-WinGetBootstrapPath -Path '$lock'
`$stream.Dispose()
[System.IO.File]::Open('$lock', 'OpenOrCreate', 'ReadWrite', 'None').Dispose()
"@
            # Intune runs the scripts in Windows PowerShell 5.1.
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $file 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0 -Because $output

            $acl = Get-Acl -Path $lock
            $acl.AreAccessRulesProtected | Should -BeTrue
            $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]).IdentityReference.Value |
                Sort-Object | Should -Be @('S-1-5-18', 'S-1-5-32-544')
        }

        It 'Should leave the hydration directory readable so users can run the machine WinGet copy' {
            $generated = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'

            $generated | Should -Not -Match 'Protect-WinGetBootstrapPath -Path \$hydrationRoot'
            $generated | Should -Match 'Protect-WinGetBootstrapPath -Path \$lockPath'
        }

        It 'Should refuse a bootstrap path that a standard user can write' {
            $generated = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-TestLog' -BootstrapMessage 'Bootstrapping WinGet for tests.'
            $sidFunction = [regex]::Match($generated, '(?ms)^    function Test-WinGetBootstrapPrivilegedSid \{.*?^    \}').Value
            $assertFunction = [regex]::Match($generated, '(?ms)^    function Assert-WinGetBootstrapPathSecure \{.*?^    \}').Value
            . ([scriptblock]::Create($sidFunction))
            . ([scriptblock]::Create($assertFunction))

            $path = Join-Path $TestDrive 'writable-bootstrap'
            $null = New-Item -Path $path -ItemType Directory -Force
            $savedOs = $env:OS
            try {
                $env:OS = 'Windows_NT'
                if (-not (Get-Command -Name Get-Acl -ErrorAction SilentlyContinue)) {
                    function Get-Acl {
                        param($Path)
                    }
                }
                Mock Test-Path { $true }
                Mock Get-Item { [pscustomobject]@{ PSIsContainer = $true } }
                $script:MockRights = [System.Security.AccessControl.FileSystemRights]::Modify
                $script:MockPropagation = [System.Security.AccessControl.PropagationFlags]::None
                Mock Get-Acl {
                    $acl = [pscustomobject]@{}
                    $acl | Add-Member -MemberType ScriptMethod -Name GetOwner -Value {
                        param($Type)
                        [pscustomobject]@{ Value = 'S-1-5-18' }
                    }
                    $acl | Add-Member -MemberType ScriptMethod -Name GetAccessRules -Value {
                        param($IncludeExplicit, $IncludeInherited, $Type)
                        @(
                            [pscustomobject]@{
                                AccessControlType = [System.Security.AccessControl.AccessControlType]::Allow
                                PropagationFlags  = $script:MockPropagation
                                IdentityReference = [pscustomobject]@{ Value = 'S-1-5-32-545' }
                                FileSystemRights  = $script:MockRights
                            }
                        )
                    }
                    return $acl
                }

                { Assert-WinGetBootstrapPathSecure -Path $path } | Should -Throw '*can be written by*'

                # GENERIC_WRITE (0x40000000) and GENERIC_ALL (0x10000000) grant write access without the specific bits.
                foreach ($genericRights in @([int]0x40000000, [int]0x10000000)) {
                    $script:MockRights = $genericRights
                    $script:MockPropagation = [System.Security.AccessControl.PropagationFlags]::None
                    { Assert-WinGetBootstrapPathSecure -Path $path } | Should -Throw '*can be written by*'
                }

                # An inherit-only write grant on a directory reaches a child created afterwards.
                $script:MockRights = [System.Security.AccessControl.FileSystemRights]::Modify
                $script:MockPropagation = [System.Security.AccessControl.PropagationFlags]::InheritOnly
                { Assert-WinGetBootstrapPathSecure -Path $path } | Should -Throw '*can be written by*'
            } finally {
                $env:OS = $savedOs
            }
        }

        It 'Should release the lock after a failure' {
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
            $content.Contains('Global\IntuneHydrationKit-WinGetBootstrap') | Should -BeFalse
            $content | Should -Not -Match 'System\.Threading\.Mutex'
            $content | Should -Match 'function Assert-WinGetBootstrapPathSecure'
            $content.Contains('$lockPath = Join-Path -Path $hydrationRoot -ChildPath ''WinGetBootstrap.lock''') | Should -BeTrue
            $content | Should -Match 'if \(\$lockStream\) \{\r?\n\s+Remove-Item -Path \$stagingRoot'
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
