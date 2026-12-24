function New-HydrationCodeChallenge {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Verifier
    )

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Verifier))
    } finally {
        $sha256.Dispose()
    }
    return [Convert]::ToBase64String($hash).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}
