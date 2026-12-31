$ErrorActionPreference = 'Stop'

try {
    $service = Get-Service -Name 'W32Time' -ErrorAction Stop
    if ($service.StartType -eq [System.ServiceProcess.ServiceStartMode]::Disabled) {
        Write-Output 'Windows Time service (W32Time) startup type is Disabled. Remediation required.'
        exit 1
    }

    if ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
        Write-Output "Windows Time service (W32Time) is $($service.Status). Remediation required."
        exit 1
    }

    $w32TimeParamsPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
    if (Test-Path -LiteralPath $w32TimeParamsPath) {
        $timeType = (Get-ItemProperty -LiteralPath $w32TimeParamsPath -Name 'Type' -ErrorAction SilentlyContinue).Type
        if ([string]::Equals([string]$timeType, 'NoSync', [System.StringComparison]::OrdinalIgnoreCase)) {
            Write-Output 'Windows Time service synchronization type is set to NoSync. Remediation required.'
            exit 1
        }
    }

    $systemRoot = if ([string]::IsNullOrWhiteSpace($env:SystemRoot)) { 'C:\Windows' } else { $env:SystemRoot }
    $w32tmPath = Join-Path -Path $systemRoot -ChildPath 'System32\w32tm.exe'
    if (-not (Test-Path -LiteralPath $w32tmPath -PathType Leaf)) {
        Write-Output "w32tm.exe not found at $w32tmPath."
        exit 1
    }

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $statusOutput = (& $w32tmPath /query /status 2>&1 | Out-String).Trim()
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }

    if ($exitCode -ne 0) {
        Write-Output "w32tm status query failed with exit code $exitCode. Remediation required."
        exit 1
    }

    # Parse locale-independent fields from w32tm /query /status:
    # - Line 0: Leap Indicator digit (3 = RFC 5905 alarm / not synchronized)
    # - Line 1: Stratum digit (0 or >= 16 = unspecified / unsynchronized)
    # - ReferenceId hex: 0x4C4F434C ('LOCL' local CMOS/free-running clock) or 0x00000000 (unspecified)
    $statusLines = @($statusOutput -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($statusLines.Count -lt 2) {
        Write-Output 'w32tm status output was incomplete. Remediation required.'
        exit 1
    }

    if ($statusLines[0] -match '[:\uFF1A]\s*(\d+)\s*\(') {
        if ([int]$Matches[1] -eq 3) {
            Write-Output 'Windows Time service reports Leap Indicator 3 (not synchronized). Remediation required.'
            exit 1
        }
    } else {
        Write-Output 'Could not parse Leap Indicator from w32tm status output. Remediation required.'
        exit 1
    }

    if ($statusLines[1] -match '[:\uFF1A]\s*(\d+)\s*\(') {
        $stratum = [int]$Matches[1]
        if ($stratum -eq 0 -or $stratum -ge 16) {
            Write-Output "Windows Time service reports unsynchronized Stratum $stratum. Remediation required."
            exit 1
        }
    } else {
        Write-Output 'Could not parse Stratum from w32tm status output. Remediation required.'
        exit 1
    }

    $refIdMatch = [regex]::Match($statusOutput, '(?i)\b0x([0-9a-f]{8})\b')
    if (-not $refIdMatch.Success) {
        Write-Output 'Could not parse ReferenceId from w32tm status output. Remediation required.'
        exit 1
    }

    $refIdHex = $refIdMatch.Groups[1].Value.ToUpperInvariant()
    if ($refIdHex -eq '4C4F434C' -or $refIdHex -eq '00000000') {
        Write-Output "Windows Time service reports local/unspecified ReferenceId (0x$refIdHex). Remediation required."
        exit 1
    }

    Write-Output 'Windows Time service (W32Time) is running and synchronized.'
    exit 0
} catch {
    Write-Output "Time synchronization check failed: $($_.Exception.Message)"
    exit 1
}
