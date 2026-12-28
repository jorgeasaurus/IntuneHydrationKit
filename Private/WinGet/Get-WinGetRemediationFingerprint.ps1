function Get-WinGetRemediationFingerprint {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string[]]$PackageIdentifiers,

        [Parameter(Mandatory)]
        [ValidateSet('system', 'user')]
        [string]$Scope
    )

    # Hash the scripts, not only the package list, so a fix to the scripts reaches remediations that
    # already exist. Line endings follow the checkout and must not change the result.
    $scripts = foreach ($scriptType in 'Detection', 'Remediation') {
        New-WinGetRemediationScriptContent -PackageIdentifiers $PackageIdentifiers -Scope $Scope -ScriptType $scriptType
    }
    $content = ($scripts -join "`n").Replace("`r`n", "`n")
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($content))
    } finally {
        $sha256.Dispose()
    }

    return ([System.BitConverter]::ToString($hashBytes)).Replace('-', '').Substring(0, 16)
}
