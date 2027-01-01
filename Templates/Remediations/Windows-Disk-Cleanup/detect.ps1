$ErrorActionPreference = 'Stop'

$minimumFreeSpaceGB = 15
$minimumFreePercent = 10

try {
    $systemDrive = if ([string]::IsNullOrWhiteSpace($env:SystemDrive)) { 'C:' } else { $env:SystemDrive.TrimEnd('\') }
    $drive = [System.IO.DriveInfo]::new($systemDrive)

    if (-not $drive.IsReady -or $drive.TotalSize -le 0) {
        Write-Output "System drive $systemDrive is not ready or reported zero capacity."
        exit 0
    }

    $freeSpaceGB = [math]::Round($drive.AvailableFreeSpace / 1GB, 2)
    $freePercent = [math]::Round(($drive.AvailableFreeSpace / $drive.TotalSize) * 100, 1)

    if ($freeSpaceGB -lt $minimumFreeSpaceGB -or $freePercent -lt $minimumFreePercent) {
        Write-Output "Low disk space on $systemDrive - $freeSpaceGB GB free ($freePercent% free; threshold: $minimumFreeSpaceGB GB or $minimumFreePercent%). Remediation required."
        exit 1
    }

    Write-Output "Disk space healthy on $systemDrive - $freeSpaceGB GB free ($freePercent% free)."
    exit 0
} catch {
    Write-Output "Disk space check failed: $($_.Exception.Message)"
    exit 0
}
