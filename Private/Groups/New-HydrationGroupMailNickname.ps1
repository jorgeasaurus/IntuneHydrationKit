function New-HydrationGroupMailNickname {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DisplayName
    )

    $baseName = ($DisplayName -replace '[^a-zA-Z0-9]', '')
    if ([string]::IsNullOrWhiteSpace($baseName)) {
        $baseName = 'group'
    }

    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    try {
        $hashBytes = $sha1.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($DisplayName))
    } finally {
        $sha1.Dispose()
    }
    $hash = [BitConverter]::ToString($hashBytes).Replace('-', '').Substring(0, 6).ToLowerInvariant()

    if ($baseName.Length -gt 58) {
        $baseName = $baseName.Substring(0, 58)
    }

    return "$baseName$hash"
}
