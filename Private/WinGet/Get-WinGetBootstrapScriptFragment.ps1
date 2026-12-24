function Get-WinGetBootstrapScriptFragment {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogFunctionName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$BootstrapMessage
    )

    $escapedBootstrapMessage = $BootstrapMessage -replace "'", "''"

    return @"
function Get-WinGetExecutablePath {
    [CmdletBinding()]
    param()

    # SYSTEM runs winget.exe and the VC++ installer from here, so the folder must not be writable by
    # standard users. ProgramData and Windows\Temp let them create folders; Program Files does not.
    # ProgramW6432 is the 64-bit Program Files when a 32-bit host runs the script.
    `$programFilesRoot = @(`$env:ProgramW6432, `$env:ProgramFiles, 'C:\Program Files') |
        Where-Object { -not [string]::IsNullOrWhiteSpace(`$_) } |
        Select-Object -First 1
    `$hydrationRoot = Join-Path -Path `$programFilesRoot -ChildPath 'IntuneHydrationKit'
    `$machineWingetRoot = Join-Path -Path `$hydrationRoot -ChildPath 'WinGet'
    `$machineWingetExe = Join-Path -Path `$machineWingetRoot -ChildPath 'winget.exe'
    `$isSystem = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name -eq 'NT AUTHORITY\SYSTEM'

    function Test-WinGetExecutable {
        param(
            [Parameter(Mandatory)]
            [string]`$Path
        )

        if (-not (Test-Path -Path `$Path -PathType Leaf)) {
            return `$false
        }

        try {
            `$versionOutput = & `$Path --version 2>&1
            return `$LASTEXITCODE -eq 0 -or `$versionOutput -match 'v?\d+\.\d+'
        } catch {
            return `$false
        }
    }

    function Get-UserWinGetExecutablePath {
        [CmdletBinding()]
        param()

        `$command = Get-Command -Name 'winget.exe' -ErrorAction SilentlyContinue
        if (`$command -and -not [string]::IsNullOrWhiteSpace(`$command.Source) -and (Test-WinGetExecutable -Path `$command.Source)) {
            return `$command.Source
        }

        `$searchPatterns = [System.Collections.Generic.List[string]]::new()

        if (-not [string]::IsNullOrWhiteSpace(`$env:LOCALAPPDATA)) {
            `$searchPatterns.Add((Join-Path -Path `$env:LOCALAPPDATA -ChildPath 'Microsoft\WindowsApps\winget.exe'))
        }

        if (-not [string]::IsNullOrWhiteSpace(`$env:ProgramFiles)) {
            `$searchPatterns.Add((Join-Path -Path `$env:ProgramFiles -ChildPath 'WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe'))
        }

        if (-not [string]::IsNullOrWhiteSpace(`${env:ProgramFiles(x86)})) {
            `$searchPatterns.Add((Join-Path -Path `${env:ProgramFiles(x86)} -ChildPath 'WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe'))
        }

        foreach (`$pattern in `$searchPatterns) {
            if ([string]::IsNullOrWhiteSpace(`$pattern)) {
                continue
            }

            `$candidateFiles = @(Get-ChildItem -Path `$pattern -File -ErrorAction SilentlyContinue | Sort-Object -Property FullName -Descending)
            if (`$candidateFiles.Count -gt 0 -and (Test-WinGetExecutable -Path `$candidateFiles[0].FullName)) {
                return `$candidateFiles[0].FullName
            }
        }

        return `$null
    }

    function Install-WinGetSystemBootstrap {
        [CmdletBinding()]
        param()

        function Get-AppInstallerMsixPath {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]`$Path
            )

            foreach (`$filter in @('AppInstaller*_x64*.msix', 'AppInstaller*.msix')) {
                `$msixPath = Get-ChildItem -Path `$Path -Filter `$filter -File -ErrorAction SilentlyContinue |
                    Sort-Object -Property Name -Descending |
                    Select-Object -First 1

                if (`$msixPath) {
                    return `$msixPath
                }
            }

            throw 'Unable to locate App Installer MSIX payload inside the downloaded bundle.'
        }

        function Invoke-WinGetBootstrapDownload {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]`$Uri,

                [Parameter(Mandatory)]
                [string]`$OutFile
            )

            `$downloadParams = @{
                Uri        = `$Uri
                OutFile    = `$OutFile
                TimeoutSec = 120
            }

            if (`$PSVersionTable.PSVersion.Major -lt 6) {
                `$downloadParams.UseBasicParsing = `$true
            }

            Invoke-WebRequest @downloadParams
        }

        `$stagingRoot = Join-Path -Path `$hydrationRoot -ChildPath 'WinGetBootstrap'
        `$bundlePath = Join-Path -Path `$stagingRoot -ChildPath 'Microsoft.DesktopAppInstaller.msixbundle'
        `$bundleExtractPath = Join-Path -Path `$stagingRoot -ChildPath 'bundle'
        `$msixExtractPath = Join-Path -Path `$stagingRoot -ChildPath 'appinstaller'
        `$vcRedistPath = Join-Path -Path `$stagingRoot -ChildPath 'vc_redist.x64.exe'

        `$null = $LogFunctionName -Message '$escapedBootstrapMessage'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        if (Test-Path -Path `$stagingRoot) {
            Remove-Item -Path `$stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        foreach (`$directoryPath in @(`$stagingRoot, `$bundleExtractPath, `$msixExtractPath)) {
            `$null = New-Item -Path `$directoryPath -ItemType Directory -Force
        }

        try {
            Invoke-WinGetBootstrapDownload -Uri 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -OutFile `$vcRedistPath
            `$vcRedist = Start-Process -FilePath `$vcRedistPath -ArgumentList '/q /norestart' -Wait -PassThru
            `$null = $LogFunctionName -Message "VC++ bootstrap exited with code `$(`$vcRedist.ExitCode)."
        } catch {
            `$null = $LogFunctionName -Message "VC++ bootstrap failed: `$(`$_.Exception.Message)" -Level 'WARN'
        }

        Invoke-WinGetBootstrapDownload -Uri 'https://aka.ms/getwinget' -OutFile `$bundlePath
        [System.IO.Compression.ZipFile]::ExtractToDirectory(`$bundlePath, `$bundleExtractPath)
        `$msixPath = Get-AppInstallerMsixPath -Path `$bundleExtractPath

        if (Test-Path -Path `$machineWingetRoot) {
            Remove-Item -Path `$machineWingetRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        `$null = New-Item -Path `$machineWingetRoot -ItemType Directory -Force
        [System.IO.Compression.ZipFile]::ExtractToDirectory(`$msixPath.FullName, `$msixExtractPath)
        Copy-Item -Path (Join-Path -Path `$msixExtractPath -ChildPath '*') -Destination `$machineWingetRoot -Recurse -Force
        `$null = $LogFunctionName -Message "Bootstrapped WinGet to '`$machineWingetRoot'."
    }

    if (-not `$isSystem) {
        `$userWingetExe = Get-UserWinGetExecutablePath
        if (-not [string]::IsNullOrWhiteSpace(`$userWingetExe)) {
            return `$userWingetExe
        }

        if (Test-WinGetExecutable -Path `$machineWingetExe) {
            return `$machineWingetExe
        }

        throw 'winget.exe could not be located for this user context. Ensure App Installer is installed for the signed-in user or pre-bootstrap WinGet in SYSTEM context.'
    }

    if (Test-WinGetExecutable -Path `$machineWingetExe) {
        return `$machineWingetExe
    }

    `$null = Install-WinGetSystemBootstrap
    if (Test-WinGetExecutable -Path `$machineWingetExe) {
        return `$machineWingetExe
    }

    throw 'winget.exe could not be located or bootstrapped successfully for this context.'
}
"@
}
