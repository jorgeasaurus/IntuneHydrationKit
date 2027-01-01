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
`$failedLookups = [System.Collections.Generic.List[string]]::new()
foreach (`$packageIdentifier in `$packageIdentifiers) {
    try {
        if (Test-WinGetUpgradeAvailable -PackageIdentifier `$packageIdentifier) {
            Write-RemediationLog -Message "Upgrade available for `$packageIdentifier."
            `$pendingUpgrades.Add(`$packageIdentifier)
        }
    } catch {
        `$failedLookups.Add(`$packageIdentifier)
        Write-RemediationLog -Message "Upgrade lookup failed for `${packageIdentifier}: `$(`$_.Exception.Message)" -Level 'ERROR'
    }
}

if (`$failedLookups.Count -gt 0) {
    Write-RemediationLog -Message "Upgrade lookup failed for: `$(`$failedLookups -join ', ')" -Level 'ERROR'
    exit 1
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
    `$upgradeAvailable = `$false
    try {
        `$upgradeAvailable = Test-WinGetUpgradeAvailable -PackageIdentifier `$packageIdentifier
    } catch {
        `$failedUpgrades.Add("`$packageIdentifier (lookup)")
        Write-RemediationLog -Message "Upgrade lookup failed for `${packageIdentifier}: `$(`$_.Exception.Message)" -Level 'ERROR'
        continue
    }
    if (-not `$upgradeAvailable) {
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

function Test-WinGetUpgradeAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]`$PackageIdentifier
    )

    # Query this package only. A full "winget upgrade" table cuts long IDs, and "winget upgrade --id"
    # would install the upgrade. "winget list --upgrade-available" only reads.
    `$previousErrorAction = `$ErrorActionPreference
    try {
        `$ErrorActionPreference = 'Continue'
        `$packageOutput = & `$wingetPath list --id `$PackageIdentifier --exact --upgrade-available --scope `$scope --accept-source-agreements 2>&1 | Out-String
        `$listExitCode = `$LASTEXITCODE
    } finally {
        `$ErrorActionPreference = `$previousErrorAction
    }

    # APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE and APPINSTALLER_CLI_ERROR_NO_APPLICATIONS_FOUND
    if (`$listExitCode -eq -1978335189 -or `$listExitCode -eq -1978335212) {
        return `$false
    }

    if (`$listExitCode -ne 0) {
        throw "Upgrade lookup for `$PackageIdentifier failed with exit code `$listExitCode."
    }

    # A successful list prints a header, a long dash separator, and one or more package rows.
    # Ignore spinner frames such as a lone '-', and do not match localized status text or a cut ID.
    `$packageLines = @(`$packageOutput -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace(`$_) })
    for (`$lineIndex = 1; `$lineIndex -lt (`$packageLines.Count - 1); `$lineIndex++) {
        `$separator = `$packageLines[`$lineIndex].Trim()
        if (`$separator -notmatch '^-{8,}(?:\s+-{3,})*`$') {
            continue
        }
        # Headers are localized, so do not require ASCII letters on the previous line.
        if ([string]::IsNullOrWhiteSpace(`$packageLines[`$lineIndex - 1])) {
            continue
        }
        if (`$packageLines[`$lineIndex + 1] -match '^[\-\s]+`$') {
            continue
        }

        return `$true
    }

    return `$false
}

Write-RemediationLog -Message "Checking allowlisted packages for upgrades in `$scopeLabel scope."
"@ + [Environment]::NewLine + $scriptSuffix
}
