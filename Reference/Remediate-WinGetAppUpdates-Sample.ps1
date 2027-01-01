# Sample proactive remediation script generated from current IntuneHydrationKit logic.
# Replace packageIdentifiers as needed for your environment.
$ErrorActionPreference = 'Stop'
$packageIdentifiers = @('7zip.7zip', 'Microsoft.PowerToys', 'PuTTY.PuTTY')
$scope = 'machine'
$scopeLabel = 'System'

function Get-IntuneManagementExtensionLogDirectory {
    [CmdletBinding()]
    param()

    $programDataPath = if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) {
        $env:ProgramData
    } else {
        'C:\ProgramData'
    }

    $logDirectory = Join-Path -Path $programDataPath -ChildPath 'Microsoft\IntuneManagementExtension\Logs'
    if (-not (Test-Path -Path $logDirectory)) {
        $null = New-Item -Path $logDirectory -ItemType Directory -Force
    }

    return $logDirectory
}

function Write-RemediationLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
    $entry = "[$timestamp] [$Level] $Message"
    Add-Content -Path $script:logPath -Value $entry
    Write-Output $entry
}

$logDirectory = Get-IntuneManagementExtensionLogDirectory
$script:logPath = Join-Path -Path $logDirectory -ChildPath "IntuneHydrationKit-WinGet-Remediation-System-Remediate.log"

Write-RemediationLog -Message "Starting WinGet proactive remediation for $scopeLabel scope."
Write-RemediationLog -Message "Allowlist contains $($packageIdentifiers.Count) package identifier(s)."

function Get-WinGetExecutablePath {
    [CmdletBinding()]
    param()

    # SYSTEM runs winget.exe and the VC++ installer from here, so the folder must not be writable by
    # standard users. ProgramData and Windows\Temp let them create folders; Program Files does not.
    # ProgramW6432 is the 64-bit Program Files when a 32-bit host runs the script.
    $programFilesRoot = @($env:ProgramW6432, $env:ProgramFiles, 'C:\Program Files') |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -First 1
    $hydrationRoot = Join-Path -Path $programFilesRoot -ChildPath 'IntuneHydrationKit'
    $machineWingetRoot = Join-Path -Path $hydrationRoot -ChildPath 'WinGet'
    $machineWingetExe = Join-Path -Path $machineWingetRoot -ChildPath 'winget.exe'
    $isSystem = [System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem

    function Test-WinGetExecutable {
        param(
            [Parameter(Mandatory)]
            [string]$Path
        )

        if (-not (Test-Path -Path $Path -PathType Leaf)) {
            return $false
        }

        try {
            $versionOutput = & $Path --version 2>&1
            return $LASTEXITCODE -eq 0 -or $versionOutput -match 'v?\d+\.\d+'
        } catch {
            return $false
        }
    }

    function Get-UserWinGetExecutablePath {
        [CmdletBinding()]
        param()

        $command = Get-Command -Name 'winget.exe' -ErrorAction SilentlyContinue
        if ($command -and -not [string]::IsNullOrWhiteSpace($command.Source) -and (Test-WinGetExecutable -Path $command.Source)) {
            return $command.Source
        }

        $searchPatterns = [System.Collections.Generic.List[string]]::new()

        if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            $searchPatterns.Add((Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Microsoft\WindowsApps\winget.exe'))
        }

        if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
            $searchPatterns.Add((Join-Path -Path $env:ProgramFiles -ChildPath 'WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe'))
        }

        if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) {
            $searchPatterns.Add((Join-Path -Path ${env:ProgramFiles(x86)} -ChildPath 'WindowsApps\Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe\winget.exe'))
        }

        foreach ($pattern in $searchPatterns) {
            if ([string]::IsNullOrWhiteSpace($pattern)) {
                continue
            }

            $candidateFiles = @(Get-ChildItem -Path $pattern -File -ErrorAction SilentlyContinue | Sort-Object -Property FullName -Descending)
            if ($candidateFiles.Count -gt 0 -and (Test-WinGetExecutable -Path $candidateFiles[0].FullName)) {
                return $candidateFiles[0].FullName
            }
        }

        return $null
    }

    function Test-WinGetBootstrapPrivilegedSid {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Sid
        )

        # SYSTEM, Administrators, and TrustedInstaller. Program Files is owned by TrustedInstaller.
        return $Sid -in @(
            'S-1-5-18',
            'S-1-5-32-544',
            'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
        )
    }

    function Assert-WinGetBootstrapPathSecure {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]$Path
        )

        # A named mutex can be created by a standard user. The lock lives under Program Files,
        # so refuse to use a directory or file that a non-admin can write or that they own.
        if ($env:OS -ne 'Windows_NT') {
            return
        }

        if (-not (Test-Path -Path $Path)) {
            return
        }

        $isDirectory = (Get-Item -Path $Path -Force).PSIsContainer
        $acl = Get-Acl -Path $Path
        $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        if (-not (Test-WinGetBootstrapPrivilegedSid -Sid $ownerSid)) {
            throw "The WinGet bootstrap path '$Path' is owned by '$ownerSid'. Only SYSTEM and Administrators may own it."
        }

        $writeRights = [int64](
            [System.Security.AccessControl.FileSystemRights]::Write -bor
            [System.Security.AccessControl.FileSystemRights]::Delete -bor
            0x40000000 -bor # GENERIC_WRITE
            0x10000000 -bor # GENERIC_ALL
            [System.Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
            [System.Security.AccessControl.FileSystemRights]::ChangePermissions -bor
            [System.Security.AccessControl.FileSystemRights]::TakeOwnership
        )
        foreach ($rule in $acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) {
                continue
            }

            # An inherit-only ACE does not apply to this path, but a directory passes it to new children.
            $inheritOnly = ($rule.PropagationFlags -band [System.Security.AccessControl.PropagationFlags]::InheritOnly) -ne 0
            if ($inheritOnly -and -not $isDirectory) {
                continue
            }

            $identitySid = $rule.IdentityReference.Value
            if (Test-WinGetBootstrapPrivilegedSid -Sid $identitySid) {
                continue
            }

            # CREATOR OWNER and OWNER RIGHTS resolve to the owner, which was already checked.
            if ($identitySid -in @('S-1-3-0', 'S-1-3-4')) {
                continue
            }

            if (([int64]$rule.FileSystemRights -band $writeRights) -ne 0) {
                throw "The WinGet bootstrap path '$Path' can be written by '$($rule.IdentityReference.Value)'."
            }
        }
    }

    function Install-WinGetSystemBootstrap {
        [CmdletBinding()]
        param()

        function Get-AppInstallerMsixPath {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Path,

                [Parameter(Mandatory)]
                [string]$Architecture
            )

            # An ARM64 device can run the x64 package under emulation, so it is the fallback there.
            $filters = if ($Architecture -eq 'arm64') {
                @('AppInstaller*_arm64*.msix', 'AppInstaller*_x64*.msix', 'AppInstaller*.msix')
            } else {
                @('AppInstaller*_x64*.msix', 'AppInstaller*.msix')
            }

            foreach ($filter in $filters) {
                $msixPath = Get-ChildItem -Path $Path -Filter $filter -File -ErrorAction SilentlyContinue |
                    Sort-Object -Property Name -Descending |
                    Select-Object -First 1

                if ($msixPath) {
                    return $msixPath
                }
            }

            throw 'Unable to locate App Installer MSIX payload inside the downloaded bundle.'
        }

        function Invoke-WinGetBootstrapDownload {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Uri,

                [Parameter(Mandatory)]
                [string]$OutFile
            )

            # Windows PowerShell 5.1 redraws its progress bar for each block, which slows a large download a lot.
            $ProgressPreference = 'SilentlyContinue'
            $downloadParams = @{
                Uri        = $Uri
                OutFile    = $OutFile
                TimeoutSec = 120
            }

            if ($PSVersionTable.PSVersion.Major -lt 6) {
                $downloadParams.UseBasicParsing = $true
            }

            Invoke-WebRequest @downloadParams
        }

        function Assert-MicrosoftSignature {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Path
            )

            $signature = Get-AuthenticodeSignature -FilePath $Path
            $signer = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { 'none' }
            if ("$($signature.Status)" -ne 'Valid' -or $signer -notmatch '(?:^|, )O=Microsoft Corporation(?:,|$)') {
                throw "'$(Split-Path -Path $Path -Leaf)' does not have a valid Microsoft signature (status: $($signature.Status), signer: $signer)."
            }
        }

        function Install-VCRedist {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Architecture
            )

            $vcRedistFileName = "vc_redist.$Architecture.exe"
            $vcRedistPath = Join-Path -Path $stagingRoot -ChildPath $vcRedistFileName
            try {
                Invoke-WinGetBootstrapDownload -Uri "https://aka.ms/vs/17/release/$vcRedistFileName" -OutFile $vcRedistPath
                Assert-MicrosoftSignature -Path $vcRedistPath
                $vcRedist = Start-Process -FilePath $vcRedistPath -ArgumentList '/q /norestart' -Wait -PassThru
                $null = Write-RemediationLog -Message "VC++ bootstrap exited with code $($vcRedist.ExitCode)."
            } catch {
                $null = Write-RemediationLog -Message "VC++ bootstrap failed: $($_.Exception.Message)" -Level 'WARN'
            }
        }

        $stagingRoot = Join-Path -Path $hydrationRoot -ChildPath 'WinGetBootstrap'
        $bundlePath = Join-Path -Path $stagingRoot -ChildPath 'Microsoft.DesktopAppInstaller.msixbundle'
        $bundleExtractPath = Join-Path -Path $stagingRoot -ChildPath 'bundle'
        $msixExtractPath = Join-Path -Path $stagingRoot -ChildPath 'appinstaller'
        # A 32-bit host on ARM64 reports x86 in PROCESSOR_ARCHITECTURE and the OS architecture in PROCESSOR_ARCHITEW6432.
        $osArchitecture = @($env:PROCESSOR_ARCHITEW6432, $env:PROCESSOR_ARCHITECTURE) |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Select-Object -First 1
        $bootstrapArchitecture = if ($osArchitecture -eq 'ARM64') { 'arm64' } else { 'x64' }

        function Protect-WinGetBootstrapPath {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Path
            )

            # Standard users can read Program Files, and an open handle of theirs would block the lock.
            # Only SYSTEM and Administrators keep access.
            if ($env:OS -ne 'Windows_NT') {
                return
            }

            $item = Get-Item -Path $Path -Force
            if ($item.PSIsContainer) {
                $security = New-Object -TypeName System.Security.AccessControl.DirectorySecurity
                $sddl = 'D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
            } else {
                $security = New-Object -TypeName System.Security.AccessControl.FileSecurity
                $sddl = 'D:P(A;;FA;;;SY)(A;;FA;;;BA)'
            }

            $security.SetSecurityDescriptorSddlForm($sddl, [System.Security.AccessControl.AccessControlSections]::Access)
            Set-Acl -Path $Path -AclObject $security
        }

        function Open-WinGetBootstrapLock {
            [CmdletBinding()]
            param(
                [Parameter(Mandatory)]
                [string]$Path
            )

            if ($env:OS -ne 'Windows_NT') {
                return [System.IO.File]::Open($Path, 'OpenOrCreate', 'ReadWrite', 'None')
            }

            # A lock left by an earlier run can still be readable by standard users. Limit it before opening it.
            if (Test-Path -Path $Path) {
                Protect-WinGetBootstrapPath -Path $Path
                return [System.IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
            }

            # Create a new lock with the SYSTEM/Administrators DACL, so it is never readable by standard users.
            $security = New-Object -TypeName System.Security.AccessControl.FileSecurity
            $security.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)', [System.Security.AccessControl.AccessControlSections]::Access)
            $rights = [System.Security.AccessControl.FileSystemRights](
                [System.Security.AccessControl.FileSystemRights]::Read -bor
                [System.Security.AccessControl.FileSystemRights]::Write
            )

            # Windows PowerShell 5.1 can pass FileSecurity to the FileStream constructor. PowerShell 7 uses FileSystemAclExtensions.
            $securityConstructor = [System.IO.FileStream].GetConstructor(@(
                    [string],
                    [System.IO.FileMode],
                    [System.Security.AccessControl.FileSystemRights],
                    [System.IO.FileShare],
                    [int],
                    [System.IO.FileOptions],
                    [System.Security.AccessControl.FileSecurity]
                ))
            if ($null -ne $securityConstructor) {
                return $securityConstructor.Invoke(@(
                        [string]$Path,
                        [System.IO.FileMode]::CreateNew,
                        [System.Security.AccessControl.FileSystemRights]$rights,
                        [System.IO.FileShare]::None,
                        [int]4096,
                        [System.IO.FileOptions]::None,
                        [System.Security.AccessControl.FileSecurity]$security
                    ))
            }

            $aclExtensions = 'System.IO.FileSystemAclExtensions' -as [type]
            if ($null -eq $aclExtensions) {
                try {
                    $null = Add-Type -AssemblyName System.IO.FileSystem.AccessControl -ErrorAction Stop
                } catch {
                    $aclExtensions = $null
                }
                $aclExtensions = 'System.IO.FileSystemAclExtensions' -as [type]
            }
            if ($null -eq $aclExtensions) {
                throw 'The WinGet bootstrap lock file security API is not available.'
            }

            $fileInfo = New-Object -TypeName System.IO.FileInfo -ArgumentList $Path
            return $aclExtensions::Create(
                $fileInfo,
                [System.IO.FileMode]::CreateNew,
                [System.Security.AccessControl.FileSystemRights]$rights,
                [System.IO.FileShare]::None,
                [int]4096,
                [System.IO.FileOptions]::None,
                [System.Security.AccessControl.FileSecurity]$security
            )
        }

        # Intune can run two scripts at the same time, and both use these folders.
        # An exclusive open of this Program Files lock serializes those runs. A named global mutex is
        # not used, because a standard user can create that mutex first and block SYSTEM.
        $lockPath = Join-Path -Path $hydrationRoot -ChildPath 'WinGetBootstrap.lock'
        Assert-WinGetBootstrapPathSecure -Path $programFilesRoot
        Assert-WinGetBootstrapPathSecure -Path $hydrationRoot
        Assert-WinGetBootstrapPathSecure -Path $lockPath
        $null = New-Item -Path $hydrationRoot -ItemType Directory -Force

        $lockDeadline = (Get-Date).AddMinutes(10)
        $lockStream = $null
        while (-not $lockStream) {
            try {
                $lockStream = Open-WinGetBootstrapLock -Path $lockPath
            } catch {
                # The FileStream constructor is invoked by reflection, which wraps its IOException.
                $openError = $_.Exception
                while ($openError -and -not ($openError -is [System.IO.IOException])) {
                    $openError = $openError.InnerException
                }
                if (-not ($openError -is [System.IO.IOException])) {
                    throw
                }
                if ((Get-Date) -ge $lockDeadline) {
                    throw "Another WinGet bootstrap did not finish in time: $($openError.Message)"
                }
                Start-Sleep -Seconds 2
            }
        }

        try {
            # The lock is held, so nobody else can open the file before its access is limited.
            Protect-WinGetBootstrapPath -Path $lockPath
            Assert-WinGetBootstrapPathSecure -Path $lockPath
            # Another run may have installed WinGet while this process waited for the lock.
            Assert-WinGetBootstrapPathSecure -Path $programFilesRoot
            Assert-WinGetBootstrapPathSecure -Path $hydrationRoot
            Assert-WinGetBootstrapPathSecure -Path $machineWingetRoot
            Assert-WinGetBootstrapPathSecure -Path $machineWingetExe

            if (Test-WinGetExecutable -Path $machineWingetExe) {
                return
            }

            $null = Write-RemediationLog -Message 'Bootstrapping WinGet for proactive remediation.'
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            Add-Type -AssemblyName System.IO.Compression.FileSystem

            if (Test-Path -Path $stagingRoot) {
                Remove-Item -Path $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
            }

            foreach ($directoryPath in @($stagingRoot, $bundleExtractPath, $msixExtractPath)) {
                $null = New-Item -Path $directoryPath -ItemType Directory -Force
            }

            $null = Install-VCRedist -Architecture $bootstrapArchitecture

            Invoke-WinGetBootstrapDownload -Uri 'https://aka.ms/getwinget' -OutFile $bundlePath
            Assert-MicrosoftSignature -Path $bundlePath
            [System.IO.Compression.ZipFile]::ExtractToDirectory($bundlePath, $bundleExtractPath)
            $msixPath = Get-AppInstallerMsixPath -Path $bundleExtractPath -Architecture $bootstrapArchitecture
            Assert-MicrosoftSignature -Path $msixPath.FullName
            if ($bootstrapArchitecture -eq 'arm64' -and $msixPath.Name -notlike '*_arm64*') {
                # The emulated x64 winget.exe needs the x64 VC++ runtime.
                $null = Install-VCRedist -Architecture 'x64'
            }

            if (Test-Path -Path $machineWingetRoot) {
                Remove-Item -Path $machineWingetRoot -Recurse -Force -ErrorAction SilentlyContinue
            }

            $null = New-Item -Path $machineWingetRoot -ItemType Directory -Force
            [System.IO.Compression.ZipFile]::ExtractToDirectory($msixPath.FullName, $msixExtractPath)
            Copy-Item -Path (Join-Path -Path $msixExtractPath -ChildPath '*') -Destination $machineWingetRoot -Recurse -Force
            $null = Write-RemediationLog -Message "Bootstrapped WinGet ($($msixPath.Name)) to '$machineWingetRoot'."
        } finally {
            if ($lockStream) {
                Remove-Item -Path $stagingRoot -Recurse -Force -ErrorAction SilentlyContinue
                $lockStream.Dispose()
            }
        }
    }

    if (-not $isSystem) {
        $userWingetExe = Get-UserWinGetExecutablePath
        if (-not [string]::IsNullOrWhiteSpace($userWingetExe)) {
            return $userWingetExe
        }

        if (Test-WinGetExecutable -Path $machineWingetExe) {
            return $machineWingetExe
        }

        throw 'winget.exe could not be located for this user context. Ensure App Installer is installed for the signed-in user or pre-bootstrap WinGet in SYSTEM context.'
    }

    # SYSTEM must not execute a machine winget.exe until these paths are trusted.
    # Missing paths return immediately, so a first bootstrap can still create them.
    Assert-WinGetBootstrapPathSecure -Path $programFilesRoot
    Assert-WinGetBootstrapPathSecure -Path $hydrationRoot
    Assert-WinGetBootstrapPathSecure -Path $machineWingetRoot
    Assert-WinGetBootstrapPathSecure -Path $machineWingetExe
    if (Test-WinGetExecutable -Path $machineWingetExe) {
        return $machineWingetExe
    }

    $null = Install-WinGetSystemBootstrap
    Assert-WinGetBootstrapPathSecure -Path $programFilesRoot
    Assert-WinGetBootstrapPathSecure -Path $hydrationRoot
    Assert-WinGetBootstrapPathSecure -Path $machineWingetRoot
    Assert-WinGetBootstrapPathSecure -Path $machineWingetExe
    if (Test-WinGetExecutable -Path $machineWingetExe) {
        return $machineWingetExe
    }

    throw 'winget.exe could not be located or bootstrapped successfully for this context.'
}

$wingetPath = Get-WinGetExecutablePath
Write-RemediationLog -Message "Resolved winget executable: $wingetPath"

function Test-WinGetUpgradeAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageIdentifier
    )

    # Query this package only. A full "winget upgrade" table cuts long IDs, and "winget upgrade --id"
    # would install the upgrade. "winget list --upgrade-available" only reads.
    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $packageOutput = & $wingetPath list --id $PackageIdentifier --exact --upgrade-available --scope $scope --accept-source-agreements 2>&1 | Out-String
        $listExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }

    # APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE and APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND
    if ($listExitCode -eq -1978335189 -or $listExitCode -eq -1978335212) {
        return $false
    }

    if ($listExitCode -ne 0) {
        throw "Upgrade lookup for $PackageIdentifier failed with exit code $listExitCode."
    }

    # A successful list prints a header, a long dash separator, and one or more package rows.
    # Ignore spinner frames such as a lone '-', and do not match localized status text or a cut ID.
    $packageLines = @($packageOutput -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    for ($lineIndex = 1; $lineIndex -lt ($packageLines.Count - 1); $lineIndex++) {
        $separator = $packageLines[$lineIndex].Trim()
        if ($separator -notmatch '^-{8,}(?:\s+-{3,})*$') {
            continue
        }
        # Headers are localized, so do not require ASCII letters on the previous line.
        if ([string]::IsNullOrWhiteSpace($packageLines[$lineIndex - 1])) {
            continue
        }
        if ($packageLines[$lineIndex + 1] -match '^[\-\s]+$') {
            continue
        }

        return $true
    }

    return $false
}

Write-RemediationLog -Message "Checking allowlisted packages for upgrades in $scopeLabel scope."
$completedUpgrades = [System.Collections.Generic.List[string]]::new()
$failedUpgrades = [System.Collections.Generic.List[string]]::new()
foreach ($packageIdentifier in $packageIdentifiers) {
    $upgradeAvailable = $false
    try {
        $upgradeAvailable = Test-WinGetUpgradeAvailable -PackageIdentifier $packageIdentifier
    } catch {
        $failedUpgrades.Add("$packageIdentifier (lookup)")
        Write-RemediationLog -Message "Upgrade lookup failed for ${packageIdentifier}: $($_.Exception.Message)" -Level 'ERROR'
        continue
    }
    if (-not $upgradeAvailable) {
        continue
    }

    Write-RemediationLog -Message "Upgrade available for $packageIdentifier. Starting remediation."
    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $wingetPath upgrade --id "$packageIdentifier" --exact --silent --force --scope $scope --accept-package-agreements --accept-source-agreements 2>&1 | Out-String | ForEach-Object {
            if (-not [string]::IsNullOrWhiteSpace($_)) {
                Write-RemediationLog -Message $_
            }
        }
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    if ($exitCode -eq 0 -or $exitCode -eq -1978335189) {
        $completedUpgrades.Add($packageIdentifier)
        Write-RemediationLog -Message "Upgrade completed for $packageIdentifier with exit code $exitCode."
    } elseif ($exitCode -eq -1978335212) {
        Write-RemediationLog -Message "No applicable upgrade found for $packageIdentifier (exit code $exitCode)."
    } else {
        $failedUpgrades.Add("$packageIdentifier ($exitCode)")
        Write-RemediationLog -Message "Upgrade failed for $packageIdentifier with exit code $exitCode." -Level 'WARN'
    }
}

if ($failedUpgrades.Count -gt 0) {
    Write-RemediationLog -Message "Failed upgrades: $($failedUpgrades -join ', ')" -Level 'ERROR'
    exit 1
}

if ($completedUpgrades.Count -gt 0) {
    Write-RemediationLog -Message "Completed upgrades: $($completedUpgrades -join ', ')"
} else {
    Write-RemediationLog -Message 'No upgrades were applicable during remediation.'
}

exit 0
