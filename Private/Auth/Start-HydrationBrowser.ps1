function Start-HydrationBrowser {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Uri,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'Linux')]
        [string]$Platform
    )

    if (-not $Platform) {
        # Windows PowerShell 5.1 has no $IsWindows/$IsMacOS/$IsLinux automatic variables.
        if ($PSVersionTable.PSVersion.Major -lt 6) {
            $Platform = 'Windows'
        } elseif ($IsMacOS) {
            $Platform = 'macOS'
        } elseif ($IsLinux) {
            $Platform = 'Linux'
        } else {
            $Platform = 'Windows'
        }
    }

    switch ($Platform) {
        'Windows' {
            Start-Process -FilePath $Uri -WhatIf:$false -Confirm:$false -ErrorAction Stop | Out-Null
        }
        'macOS' {
            $launcher = 'open'
        }
        'Linux' {
            $launcher = 'xdg-open'
        }
    }

    if ($Platform -eq 'Windows') {
        return
    }

    # open and xdg-open can stay running until the browser exits, so do not wait forever.
    # A short bounded check still catches a launcher that starts and then fails immediately.
    $process = Start-Process -FilePath $launcher -ArgumentList $Uri -PassThru -WhatIf:$false -Confirm:$false -ErrorAction Stop
    if ($null -eq $process -or -not $process.PSObject.Methods['WaitForExit']) {
        return
    }

    $launcherExitCheckTimeoutMs = 2000
    $exited = $false
    try {
        $exited = [bool]$process.WaitForExit($launcherExitCheckTimeoutMs)
    } catch {
        Write-Verbose "Could not wait for browser launcher '$launcher' exit status: $($_.Exception.Message)"
        return
    }

    if ($exited -and $null -ne $process.ExitCode -and [int]$process.ExitCode -ne 0) {
        throw "$launcher exited with code $($process.ExitCode)."
    }
}
