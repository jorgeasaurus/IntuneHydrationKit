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
            # open and xdg-open can stay running until the browser exits. Do not wait, or the
            # callback listener never starts and the OAuth redirect is left unanswered.
            Start-Process -FilePath 'open' -ArgumentList $Uri -WhatIf:$false -Confirm:$false -ErrorAction Stop | Out-Null
        }
        'Linux' {
            Start-Process -FilePath 'xdg-open' -ArgumentList $Uri -WhatIf:$false -Confirm:$false -ErrorAction Stop | Out-Null
        }
    }
}
