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

    if ($statusOutput -match '(?i)(Local CMOS Clock|Free-running System Clock|\bunspecified\b)') {
        Write-Output 'Windows Time service is using an unsynchronized local clock source. Remediation required.'
        exit 1
    }

    Write-Output 'Windows Time service (W32Time) is running and synchronized.'
    exit 0
} catch {
    Write-Output "Time synchronization check failed: $($_.Exception.Message)"
    exit 1
}
