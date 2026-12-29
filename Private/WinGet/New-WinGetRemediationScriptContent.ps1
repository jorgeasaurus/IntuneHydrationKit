function New-WinGetRemediationScriptContent {
    param(
        [Parameter(Mandatory)]
        [string[]]$PackageIdentifiers,

        [Parameter(Mandatory)]
        [ValidateSet('system', 'user')]
        [string]$Scope,

        [Parameter(Mandatory)]
        [ValidateSet('Detection', 'Remediation')]
        [string]$ScriptType
    )

    $escapedPackageIdentifiers = @(
        $PackageIdentifiers |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Sort-Object -Unique |
            ForEach-Object { "'{0}'" -f (($_ -replace "'", "''")) }
    )

    $allowListLiteral = if ($escapedPackageIdentifiers.Count -gt 0) {
        "@({0})" -f ($escapedPackageIdentifiers -join ', ')
    } else {
        '@()'
    }

    $wingetScope = if ($Scope -eq 'system') { 'machine' } else { 'user' }
    $scopeLabel = if ($Scope -eq 'system') { 'System' } else { 'User' }
    $logOperation = if ($ScriptType -eq 'Detection') { 'Detect' } else { 'Remediate' }
    $bootstrapFragment = Get-WinGetBootstrapScriptFragment -LogFunctionName 'Write-RemediationLog' -BootstrapMessage 'Bootstrapping WinGet for proactive remediation.'
    $logDirectoryFragment = Get-WinGetLogDirectoryScriptFragment
    $scriptSuffix = if ($ScriptType -eq 'Detection') {
        @"
`$pendingUpgrades = [System.Collections.Generic.List[string]]::new()
foreach (`$packageIdentifier in `$packageIdentifiers) {
    if (Test-WinGetUpgradeAvailable -PackageIdentifier `$packageIdentifier) {
        Write-RemediationLog -Message "Upgrade available for `$packageIdentifier."
        `$pendingUpgrades.Add(`$packageIdentifier)
    }
}

if (`$pendingUpgrades.Count -gt 0) {
    Write-RemediationLog -Message "Pending upgrades: `$(`$pendingUpgrades -join ', ')"
    exit 1
}

Write-RemediationLog -Message 'No upgrades needed.'
exit 0
"@
    } else {
        @"
`$completedUpgrades = [System.Collections.Generic.List[string]]::new()
`$failedUpgrades = [System.Collections.Generic.List[string]]::new()
foreach (`$packageIdentifier in `$packageIdentifiers) {
    if (-not (Test-WinGetUpgradeAvailable -PackageIdentifier `$packageIdentifier)) {
        continue
    }

    Write-RemediationLog -Message "Upgrade available for `$packageIdentifier. Starting remediation."
    `$previousErrorAction = `$ErrorActionPreference
    try {
        `$ErrorActionPreference = 'Continue'
        & `$wingetPath upgrade --id "`$packageIdentifier" --exact --silent --force --scope `$scope --accept-package-agreements --accept-source-agreements 2>&1 | Out-String | ForEach-Object {
            if (-not [string]::IsNullOrWhiteSpace(`$_)) {
                Write-RemediationLog -Message `$_
            }
        }
        `$exitCode = `$LASTEXITCODE
    } finally {
        `$ErrorActionPreference = `$previousErrorAction
    }
    if (`$exitCode -eq 0 -or `$exitCode -eq -1978335189) {
        `$completedUpgrades.Add(`$packageIdentifier)
        Write-RemediationLog -Message "Upgrade completed for `$packageIdentifier with exit code `$exitCode."
    } elseif (`$exitCode -eq -1978335212) {
        Write-RemediationLog -Message "No applicable upgrade found for `$packageIdentifier (exit code `$exitCode)."
    } else {
        `$failedUpgrades.Add("`$packageIdentifier (`$exitCode)")
        Write-RemediationLog -Message "Upgrade failed for `$packageIdentifier with exit code `$exitCode." -Level 'WARN'
    }
}

if (`$failedUpgrades.Count -gt 0) {
    Write-RemediationLog -Message "Failed upgrades: `$(`$failedUpgrades -join ', ')" -Level 'ERROR'
    exit 1
}

if (`$completedUpgrades.Count -gt 0) {
    Write-RemediationLog -Message "Completed upgrades: `$(`$completedUpgrades -join ', ')"
} else {
    Write-RemediationLog -Message 'No upgrades were applicable during remediation.'
}

exit 0
"@
    }

    return @"
`$ErrorActionPreference = 'Stop'
`$packageIdentifiers = $allowListLiteral
`$scope = '$wingetScope'
`$scopeLabel = '$scopeLabel'

$logDirectoryFragment

function Write-RemediationLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]`$Message,

        [Parameter()]
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]`$Level = 'INFO'
    )

    `$timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'
    `$entry = "[`$timestamp] [`$Level] `$Message"
    Add-Content -Path `$script:logPath -Value `$entry
    Write-Output `$entry
}

`$logDirectory = Get-HydrationWinGetLogDirectory
`$script:logPath = Join-Path -Path `$logDirectory -ChildPath "IntuneHydrationKit-WinGet-Remediation-$scopeLabel-$logOperation.log"

Write-RemediationLog -Message "Starting WinGet proactive remediation $ScriptType for `$scopeLabel scope."
Write-RemediationLog -Message "Allowlist contains `$(`$packageIdentifiers.Count) package identifier(s)."

$bootstrapFragment

`$wingetPath = Get-WinGetExecutablePath
Write-RemediationLog -Message "Resolved winget executable: `$wingetPath"

function Get-WinGetPackageMatch {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]`$PackageIdentifier,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]`$Table
    )

    if (`$Table -match "(?m)(?:^|\s)`$([regex]::Escape(`$PackageIdentifier))(?:\s|`$)") {
        return 'Exact'
    }

    # WinGet cuts a long value and adds an ellipsis. The ellipsis can be decoded as other characters
    # outside ASCII, so look for any of those after the start of the identifier.
    foreach (`$cutValue in [regex]::Matches(`$Table, '(?:^|\s)([!-~]+)[^\x00-\x7F]')) {
        if (`$PackageIdentifier.StartsWith(`$cutValue.Groups[1].Value, [System.StringComparison]::OrdinalIgnoreCase)) {
            return 'Truncated'
        }
    }

    return 'None'
}

function Test-WinGetUpgradeAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]`$PackageIdentifier
    )

    `$packageMatch = Get-WinGetPackageMatch -PackageIdentifier `$PackageIdentifier -Table `$upgradeOutput
    if (`$packageMatch -ne 'Truncated') {
        return `$packageMatch -eq 'Exact'
    }

    # More than one package can start with the cut identifier, so ask for this one only. "winget upgrade --id"
    # would install the upgrade; "winget list" only reads. Its exit code can be 0 with no upgrade, so look for a row.
    `$previousErrorAction = `$ErrorActionPreference
    try {
        `$ErrorActionPreference = 'Continue'
        `$packageOutput = & `$wingetPath list --id `$PackageIdentifier --exact --upgrade-available --scope `$scope --accept-source-agreements 2>&1 | Out-String
        `$listExitCode = `$LASTEXITCODE
    } finally {
        `$ErrorActionPreference = `$previousErrorAction
    }
    if (`$listExitCode -ne 0) {
        `$null = Write-RemediationLog -Message "Upgrade lookup for `$PackageIdentifier failed with exit code `$listExitCode." -Level 'WARN'
        return `$false
    }

    return (Get-WinGetPackageMatch -PackageIdentifier `$PackageIdentifier -Table `$packageOutput) -ne 'None'
}

`$previousErrorAction = `$ErrorActionPreference
try {
    `$ErrorActionPreference = 'Continue'
    `$upgradeOutput = & `$wingetPath upgrade --scope `$scope --accept-source-agreements 2>&1 | Out-String
    `$scanExitCode = `$LASTEXITCODE
} finally {
    `$ErrorActionPreference = `$previousErrorAction
}
if (`$scanExitCode -ne 0 -and `$scanExitCode -ne -1978335189 -and `$scanExitCode -ne -1978335212) {
    Write-RemediationLog -Message "Upgrade scan failed for `$scopeLabel scope with exit code `$scanExitCode." -Level 'ERROR'
    exit 1
}
Write-RemediationLog -Message "Upgrade scan completed for `$scopeLabel scope."
"@ + [Environment]::NewLine + $scriptSuffix
}
