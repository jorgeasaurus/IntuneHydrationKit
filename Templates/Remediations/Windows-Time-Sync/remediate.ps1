$ErrorActionPreference = 'Stop'

function Invoke-W32Tm {
    param(
        [Parameter(Mandatory)]
        [string]$ExecutablePath,

        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = (& $ExecutablePath @Arguments 2>&1 | Out-String).Trim()
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $output
    }
}

try {
    $systemRoot = if ([string]::IsNullOrWhiteSpace($env:SystemRoot)) { 'C:\Windows' } else { $env:SystemRoot }
    $w32tmPath = Join-Path -Path $systemRoot -ChildPath 'System32\w32tm.exe'
    if (-not (Test-Path -LiteralPath $w32tmPath -PathType Leaf)) {
        Write-Output "w32tm.exe not found at $w32tmPath."
        exit 1
    }

    $service = Get-Service -Name 'W32Time' -ErrorAction Stop
    if ($service.StartType -ne [System.ServiceProcess.ServiceStartMode]::Automatic) {
        Set-Service -Name 'W32Time' -StartupType Automatic -ErrorAction Stop
    }

    if ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
        Start-Service -Name 'W32Time' -ErrorAction Stop
        $service.Refresh()
        $service.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(15))
    }

    $w32TimeParamsPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
    $timeType = if (Test-Path -LiteralPath $w32TimeParamsPath) {
        [string](Get-ItemProperty -LiteralPath $w32TimeParamsPath -Name 'Type' -ErrorAction SilentlyContinue).Type
    } else {
        ''
    }

    if ([string]::IsNullOrWhiteSpace($timeType) -or [string]::Equals($timeType, 'NoSync', [System.StringComparison]::OrdinalIgnoreCase)) {
        $computerSystem = Get-CimInstance -ClassName 'Win32_ComputerSystem' -ErrorAction Stop
        $configArgs = if ($computerSystem.PartOfDomain) {
            @('/config', '/syncfromflags:domhier', '/update')
        } else {
            @('/config', '/manualpeerlist:time.windows.com,0x9', '/syncfromflags:manual', '/reliable:no', '/update')
        }

        $configResult = Invoke-W32Tm -ExecutablePath $w32tmPath -Arguments $configArgs
        if ($configResult.ExitCode -ne 0) {
            Write-Output "Failed to configure Windows Time synchronization (exit code $($configResult.ExitCode)): $($configResult.Output)"
            exit 1
        }
    }

    $resyncResult = Invoke-W32Tm -ExecutablePath $w32tmPath -Arguments @('/resync', '/force')
    if ($resyncResult.ExitCode -ne 0) {
        $resyncResult = Invoke-W32Tm -ExecutablePath $w32tmPath -Arguments @('/resync', '/rediscover')
    }

    if ($resyncResult.ExitCode -ne 0) {
        Write-Output "Windows Time resynchronization failed (exit code $($resyncResult.ExitCode)): $($resyncResult.Output)"
        exit 1
    }

    $statusResult = Invoke-W32Tm -ExecutablePath $w32tmPath -Arguments @('/query', '/status')
    if ($statusResult.ExitCode -ne 0) {
        Write-Output "Windows Time status verification failed (exit code $($statusResult.ExitCode)): $($statusResult.Output)"
        exit 1
    }

    Write-Output 'Windows Time service (W32Time) is running and time resynchronization succeeded.'
    exit 0
} catch {
    Write-Output "Time synchronization remediation failed: $($_.Exception.Message)"
    exit 1
}
