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

function Clear-StaleDirectoryContent {
    param(
        [Parameter(Mandatory)]
        [string]$DirectoryPath,

        [Parameter(Mandatory)]
        [datetime]$OlderThanUtc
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
            $childFiles = [System.IO.Directory]::GetFiles($currentDir)
        } catch {
            $skippedLocked++
            continue
        }

        foreach ($filePath in $childFiles) {
            try {
                if (Test-ReparsePoint -Path $filePath) {
                    continue
                }

                $fileInfo = [System.IO.FileInfo]::new($filePath)
                if ($fileInfo.LastWriteTimeUtc -lt $OlderThanUtc) {
                    if ($fileInfo.IsReadOnly) {
                        $fileInfo.IsReadOnly = $false
                    }
                    [System.IO.File]::Delete($filePath)
                    $removedFiles++
                }
            } catch {
                $skippedLocked++
            }
        }

        try {
            $childDirectories = [System.IO.Directory]::GetDirectories($currentDir)
        } catch {
            $skippedLocked++
            continue
        }

        foreach ($subDir in $childDirectories) {
            try {
                if (Test-ReparsePoint -Path $subDir) {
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
            if (Test-ReparsePoint -Path $subDir) {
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

    $windowsTempPath = Join-Path -Path $systemRoot -ChildPath 'Temp'
    $tempSummary = Clear-StaleDirectoryContent -DirectoryPath $windowsTempPath -OlderThanUtc $cutoffUtc
    $totalRemovedFiles += $tempSummary.RemovedFiles
    $totalSkippedLocked += $tempSummary.SkippedLocked

    $wuDownloadPath = Join-Path -Path $systemRoot -ChildPath 'SoftwareDistribution\Download'
    if ([System.IO.Directory]::Exists($wuDownloadPath)) {
        $wuService = Get-Service -Name 'wuauserv' -ErrorAction SilentlyContinue
        $wuWasRunning = $null -ne $wuService -and $wuService.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running
        try {
            if ($wuWasRunning) {
                Stop-Service -Name 'wuauserv' -Force -ErrorAction SilentlyContinue
            }

            $wuSummary = Clear-StaleDirectoryContent -DirectoryPath $wuDownloadPath -OlderThanUtc $cutoffUtc
            $totalRemovedFiles += $wuSummary.RemovedFiles
            $totalSkippedLocked += $wuSummary.SkippedLocked
        } finally {
            if ($wuWasRunning) {
                Start-Service -Name 'wuauserv' -ErrorAction SilentlyContinue
            }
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
