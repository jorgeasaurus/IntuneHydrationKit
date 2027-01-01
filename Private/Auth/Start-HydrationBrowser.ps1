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
            $process = Start-Process -FilePath 'open' -ArgumentList $Uri -Wait -PassThru -WhatIf:$false -Confirm:$false -ErrorAction Stop
            if ($null -ne $process -and $process.ExitCode -ne 0) {
                throw "open exited with code $($process.ExitCode)."
            }
        }
        'Linux' {
            $process = Start-Process -FilePath 'xdg-open' -ArgumentList $Uri -Wait -PassThru -WhatIf:$false -Confirm:$false -ErrorAction Stop
            if ($null -ne $process -and $process.ExitCode -ne 0) {
                throw "xdg-open exited with code $($process.ExitCode)."
            }
        }
    }
}
