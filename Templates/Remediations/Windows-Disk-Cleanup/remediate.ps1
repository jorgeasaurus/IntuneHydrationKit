$ErrorActionPreference = 'Stop'

$staleDays = 7
$cutoffUtc = (Get-Date).ToUniversalTime().AddDays(-$staleDays)

function Test-ReparsePoint {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $attributes = [System.IO.File]::GetAttributes($Path)
    return (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Test-PathChainSafe {
    param(
        [Parameter(Mandatory)]
        [string]$RootPath,

        [Parameter(Mandatory)]
        [string]$TargetPath
    )

    $normalizedRoot = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/')
    $normalizedTarget = [System.IO.Path]::GetFullPath($TargetPath).TrimEnd('\', '/')

    if (Test-ReparsePoint -Path $normalizedRoot) {
        return $false
    }

    if ([string]::Equals($normalizedTarget, $normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }

    $rootPrefix = $normalizedRoot + [System.IO.Path]::DirectorySeparatorChar
    if (-not $normalizedTarget.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $current = $normalizedTarget
    while (-not [string]::Equals($current, $normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        if (Test-ReparsePoint -Path $current) {
            return $false
        }

        $parent = [System.IO.Path]::GetDirectoryName($current)
        if ([string]::IsNullOrWhiteSpace($parent) -or [string]::Equals($parent, $current, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
        $current = $parent
    }

    return $true
}

function Clear-StaleDirectoryContent {
    param(
        [Parameter(Mandatory)]
        [string]$DirectoryPath,

        [Parameter(Mandatory)]
        [datetime]$OlderThanUtc,

        [Parameter()]
        [switch]$Recurse
    )

    $removedFiles = 0
    $skippedLocked = 0

    if (-not [System.IO.Directory]::Exists($DirectoryPath)) {
        return [pscustomobject]@{
            RemovedFiles  = $removedFiles
            SkippedLocked = $skippedLocked
        }
    }

    if (Test-ReparsePoint -Path $DirectoryPath) {
        return [pscustomobject]@{
            RemovedFiles  = $removedFiles
            SkippedLocked = $skippedLocked
        }
    }

    $pendingDirectories = [System.Collections.Generic.Stack[string]]::new()
    $visitedSubdirectories = [System.Collections.Generic.List[string]]::new()
    $pendingDirectories.Push($DirectoryPath)

    while ($pendingDirectories.Count -gt 0) {
        $currentDir = $pendingDirectories.Pop()

        try {
            if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $currentDir)) {
                continue
            }

            $childFiles = [System.IO.Directory]::GetFiles($currentDir)
        } catch {
            $skippedLocked++
            continue
        }

        foreach ($filePath in $childFiles) {
            try {
                if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $filePath)) {
                    continue
                }

                $fileInfo = [System.IO.FileInfo]::new($filePath)
                if ($fileInfo.LastWriteTimeUtc -lt $OlderThanUtc) {
                    if ($fileInfo.IsReadOnly) {
                        $fileInfo.IsReadOnly = $false
                    }
                    if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $filePath)) {
                        continue
                    }
                    [System.IO.File]::Delete($filePath)
                    $removedFiles++
                }
            } catch {
                $skippedLocked++
            }
        }

        if (-not $Recurse) {
            continue
        }

        try {
            if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $currentDir)) {
                continue
            }

            $childDirectories = [System.IO.Directory]::GetDirectories($currentDir)
        } catch {
            $skippedLocked++
            continue
        }

        foreach ($subDir in $childDirectories) {
            try {
                if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $subDir)) {
                    continue
                }

                $pendingDirectories.Push($subDir)
                $visitedSubdirectories.Add($subDir)
            } catch {
                $skippedLocked++
            }
        }
    }

    for ($index = $visitedSubdirectories.Count - 1; $index -ge 0; $index--) {
        $subDir = $visitedSubdirectories[$index]
        try {
            if (-not (Test-PathChainSafe -RootPath $DirectoryPath -TargetPath $subDir)) {
                continue
            }

            if ([System.IO.Directory]::GetFileSystemEntries($subDir).Length -eq 0) {
                [System.IO.Directory]::Delete($subDir, $false)
            }
        } catch {
            $skippedLocked++
        }
    }

    return [pscustomobject]@{
        RemovedFiles  = $removedFiles
        SkippedLocked = $skippedLocked
    }
}

try {
    $systemDrive = if ([string]::IsNullOrWhiteSpace($env:SystemDrive)) { 'C:' } else { $env:SystemDrive.TrimEnd('\') }
    $systemRoot = if ([string]::IsNullOrWhiteSpace($env:SystemRoot)) { "$systemDrive\Windows" } else { $env:SystemRoot }

    $driveBefore = [System.IO.DriveInfo]::new($systemDrive)
    if (-not $driveBefore.IsReady -or $driveBefore.TotalSize -le 0) {
        Write-Output "System drive $systemDrive is not ready."
        exit 1
    }

    $freeBytesBefore = $driveBefore.AvailableFreeSpace
    $totalRemovedFiles = 0
    $totalSkippedLocked = 0

    # Clean top-level stale files only under %SystemRoot%\Temp so SYSTEM never traverses user-writable subdirectories.
    $windowsTempPath = Join-Path -Path $systemRoot -ChildPath 'Temp'
    $tempSummary = Clear-StaleDirectoryContent -DirectoryPath $windowsTempPath -OlderThanUtc $cutoffUtc
    $totalRemovedFiles += $tempSummary.RemovedFiles
    $totalSkippedLocked += $tempSummary.SkippedLocked

    $wuDownloadPath = Join-Path -Path $systemRoot -ChildPath 'SoftwareDistribution\Download'
    if ([System.IO.Directory]::Exists($wuDownloadPath)) {
        $wuService = Get-Service -Name 'wuauserv' -ErrorAction SilentlyContinue
        $wuWasRunning = $null -ne $wuService -and $wuService.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running
        $wuReadyForCleanup = $true
        $wuRestartError = $null

        try {
            if ($wuWasRunning) {
                try {
                    Stop-Service -Name 'wuauserv' -Force -ErrorAction Stop
                    $wuService.Refresh()
                    $wuService.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(30))
                } catch {
                    $wuReadyForCleanup = $false
                    $totalSkippedLocked++
                }
            }

            if ($wuReadyForCleanup) {
                $wuSummary = Clear-StaleDirectoryContent -DirectoryPath $wuDownloadPath -OlderThanUtc $cutoffUtc -Recurse
                $totalRemovedFiles += $wuSummary.RemovedFiles
                $totalSkippedLocked += $wuSummary.SkippedLocked
            }
        } finally {
            if ($wuWasRunning) {
                try {
                    $currentWuService = Get-Service -Name 'wuauserv' -ErrorAction Stop
                    if ($currentWuService.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
                        Start-Service -Name 'wuauserv' -ErrorAction Stop
                        $currentWuService.Refresh()
                        $currentWuService.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
                    }
                } catch {
                    $wuRestartError = $_.Exception.Message
                }
            }
        }

        if ($wuRestartError) {
            Write-Output "Disk cleanup could not restart Windows Update service (wuauserv): $wuRestartError"
            exit 1
        }
    }

    if (Get-Command -Name 'Delete-DeliveryOptimizationCache' -ErrorAction SilentlyContinue) {
        try {
            Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue | Out-Null
        } catch {
            $totalSkippedLocked++
        }
    }

    $driveAfter = [System.IO.DriveInfo]::new($systemDrive)
    $reclaimedMB = [math]::Max(0, [math]::Round(($driveAfter.AvailableFreeSpace - $freeBytesBefore) / 1MB, 1))
    $freeSpaceGB = [math]::Round($driveAfter.AvailableFreeSpace / 1GB, 2)
    $freePercent = [math]::Round(($driveAfter.AvailableFreeSpace / $driveAfter.TotalSize) * 100, 1)

    $skippedNote = if ($totalSkippedLocked -gt 0) { "; skipped $totalSkippedLocked active/inaccessible item(s)" } else { '' }
    Write-Output "Disk cleanup completed on $systemDrive - reclaimed $reclaimedMB MB ($freeSpaceGB GB / $freePercent% free; removed $totalRemovedFiles stale file(s)$skippedNote)."
    exit 0
} catch {
    Write-Output "Disk cleanup remediation failed: $($_.Exception.Message)"
    exit 1
}
