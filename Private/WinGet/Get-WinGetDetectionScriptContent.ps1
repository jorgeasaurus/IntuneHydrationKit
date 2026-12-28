function Get-WinGetDetectionScriptContent {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$PackageIdentifier,

        [Parameter()]
        [string]$DisplayName,

        [Parameter()]
        [string]$Publisher,

        # Names in the uninstall registry, for an app that installs under another name than DisplayName
        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$RegistryDisplayNames = @()
    )

    $escapedPackageIdentifier = $PackageIdentifier -replace "'", "''"
    $escapedPackageIdentifierPattern = [regex]::Escape($PackageIdentifier) -replace "'", "''"
    $escapedDisplayName = $DisplayName -replace "'", "''"
    $escapedPublisher = $Publisher -replace "'", "''"
    $registryNameList = @($RegistryDisplayNames | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { "'$($_ -replace "'", "''")'" }) -join ', '
    $bootstrapFragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-WinGetDetectionLog' -BootstrapMessage 'Bootstrapping WinGet for detection.'

    return @"
`$PackageIdentifier = '$escapedPackageIdentifier'
`$PackageIdentifierPattern = '$escapedPackageIdentifierPattern'
`$DisplayName = '$escapedDisplayName'
`$Publisher = '$escapedPublisher'
`$RegistryDisplayNames = @($registryNameList)

function Write-WinGetDetectionLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]`$Message,

        [Parameter()]
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]`$Level = 'INFO'
    )

    Write-Verbose "[`$Level] `$Message"
}

$bootstrapFragment

function Test-InstalledApplicationRegistry {
    [CmdletBinding()]
    param()

    function Test-ApplicationPublisher {
        [CmdletBinding()]
        param(
            [Parameter()]
            [string]`$InstalledPublisher
        )

        if ([string]::IsNullOrWhiteSpace(`$Publisher)) {
            return `$true
        }

        if ([string]::IsNullOrWhiteSpace(`$InstalledPublisher)) {
            return `$false
        }

        return `$InstalledPublisher.IndexOf(`$Publisher, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
    }

    function Test-ApplicationDisplayName {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)]
            [string]`$InstalledDisplayName
        )

        `$namePatterns = @(`$PackageIdentifier)
        if (-not [string]::IsNullOrWhiteSpace(`$DisplayName)) {
            `$namePatterns += `$DisplayName
        }
        `$namePatterns += `$RegistryDisplayNames

        `$normalizedInstalledName = `$InstalledDisplayName.Trim()

        foreach (`$namePattern in `$namePatterns) {
            if ([string]::IsNullOrWhiteSpace(`$namePattern)) {
                continue
            }

            `$normalizedPattern = `$namePattern.Trim()

            if (`$normalizedInstalledName.Equals(`$normalizedPattern, [System.StringComparison]::OrdinalIgnoreCase)) {
                return `$true
            }

            if (`$normalizedInstalledName.StartsWith(`$normalizedPattern, [System.StringComparison]::OrdinalIgnoreCase)) {
                `$suffix = `$normalizedInstalledName.Substring(`$normalizedPattern.Length)
                if (`$suffix -match '^(?:\s+\(|\s+(?:v|ver(?:sion)?|release)?\s*\d|\s+-\s+(?:v?\d|x64|x86|arm64|64-bit|32-bit)\b|\s+(?:x64|x86|arm64|64-bit|32-bit)\s*`$)') {
                    return `$true
                }
            }
        }

        return `$false
    }

    `$registryPaths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )

    foreach (`$registryPath in `$registryPaths) {
        `$applications = Get-ItemProperty -Path `$registryPath -ErrorAction SilentlyContinue
        foreach (`$application in `$applications) {
            if ([string]::IsNullOrWhiteSpace(`$application.DisplayName)) {
                continue
            }

            if (-not (Test-ApplicationPublisher -InstalledPublisher `$application.Publisher)) {
                continue
            }

            if (Test-ApplicationDisplayName -InstalledDisplayName `$application.DisplayName) {
                Write-WinGetDetectionLog -Message "Detected '`$(`$application.DisplayName)' from uninstall registry."
                return `$true
            }
        }
    }

    return `$false
}

`$wingetDetected = `$false
try {
    `$Winget = Get-WinGetExecutablePath
    if (-not [string]::IsNullOrWhiteSpace(`$Winget)) {
        `$installed = & `$Winget list --id "`$PackageIdentifier" --exact --accept-source-agreements 2>&1
        if (`$LASTEXITCODE -eq 0 -and (`$installed -match "(?:^|\s)`$PackageIdentifierPattern(?:\s|`$)")) {
            `$wingetDetected = `$true
        }
    }
} catch {
    Write-WinGetDetectionLog -Message "WinGet detection unavailable (`$(`$_.Exception.Message)); falling back to uninstall registry." -Level 'WARN'
}

if (`$wingetDetected) {
    Write-Output "`$PackageIdentifier is installed"
    exit 0
} elseif (Test-InstalledApplicationRegistry) {
    Write-Output "`$PackageIdentifier is installed"
    exit 0
} else {
    Write-Output "`$PackageIdentifier is not installed"
    exit 1
}
"@
}
