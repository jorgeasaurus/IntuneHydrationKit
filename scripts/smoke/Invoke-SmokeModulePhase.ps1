#Requires -Version 7.0

<#
.SYNOPSIS
    Runs one phase of one slice with the module and writes its smoke-results.v1 file.
.DESCRIPTION
    1. Writes the settings file with New-SmokeSettings.ps1.
    2. Calls Invoke-IntuneHydration -SettingsPath <file> -AccessToken <token>, with -WhatIf in dry-run mode
       and in the delete-plan phase. It calls the module function, not the root wrapper script: the wrapper
       re-imports the module with -Force, which would drop the fake Graph of the offline run.
    3. A pre-flight abort (error id Prerequisite*) is run once more after -RetryDelaySeconds.
    4. Copies the module log files of the phase to <OutDir>/module/<slice>/<phase>/logs.
    5. Writes <OutDir>/results/smoke-results.module.<slice>.<phase>.json with ConvertTo-SmokeResult.ps1.
       A throw or a missing report gives an aborted file whose message ends with the log tail. A report the
       module wrote before it threw still gives its items.
    6. Create phase: writes <OutDir>/created-ids.module.<slice>.json, the created items that have an id,
       with objectType the collection that holds the object when its type lives in one collection. It is
       null for baseline, CIS, app protection and compliance policies, whose collection depends on each
       template's @odata.type, and for macOS DEP profiles, which live under their DEP token; the sweeper
       finds those in its listings only.

    Exit 0 when the run went to the end (item failures are in the results), 1 when it aborted or threw.
.PARAMETER AccessToken
    Graph token (SecureString). Never written anywhere.
.PARAMETER TenantId
    Tenant ID for the settings file. The module checks that the token's tid equals it.
.PARAMETER Category
    Optional import keys, for a small run.
.PARAMETER ToolSha
    Commit of the module under test.
.PARAMETER RetryDelaySeconds
    Wait before the one re-run of a pre-flight abort.
.EXAMPLE
    ./scripts/smoke/Invoke-SmokeModulePhase.ps1 -Slice core -Phase create -Mode live -OutDir ./smoke-out -AccessToken $token -TenantId $env:EXPECTED_TENANT_ID -ToolSha $env:GITHUB_SHA
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('core', 'apps', 'cis')]
    [string]$Slice,

    [Parameter(Mandatory)]
    [ValidateSet('create', 'delete-plan', 'delete')]
    [string]$Phase,

    [Parameter(Mandatory)]
    [ValidateSet('offline', 'dry-run', 'live')]
    [string]$Mode,

    [Parameter(Mandatory)]
    [string]$OutDir,

    [Parameter(Mandatory)]
    [securestring]$AccessToken,

    [Parameter(Mandatory)]
    [string]$TenantId,

    [Parameter()]
    [string[]]$Category,

    [Parameter()]
    [string]$ToolSha,

    [Parameter()]
    [ValidateRange(0, 600)]
    [int]$RetryDelaySeconds = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')
if (-not (Get-Module -Name IntuneHydrationKit)) {
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../IntuneHydrationKit.psd1')
}

$prefix = '[smokeps] '
$outRoot = [System.IO.Path]::GetFullPath($OutDir)
$reportDir = Join-Path -Path $outRoot -ChildPath "module/$Slice/$Phase"
$reportPath = Join-Path -Path $reportDir -ChildPath 'Hydration-Summary.json'
$resultsPath = Join-Path -Path $outRoot -ChildPath "results/smoke-results.module.$Slice.$Phase.json"
$logSource = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'IntuneHydrationKit/Logs'
$whatIf = $Mode -eq 'dry-run' -or $Phase -eq 'delete-plan'

$settingsPath = & (Join-Path -Path $PSScriptRoot -ChildPath 'New-SmokeSettings.ps1') -Slice $Slice -Phase $Phase -Mode $Mode -OutDir $outRoot -TenantId $TenantId -Category $Category
Get-ChildItem -Path $reportDir -Filter 'Hydration-Summary.*' -ErrorAction SilentlyContinue | Remove-Item -Force
$started = Get-Date

$abortMessage = $null
for ($attempt = 1; $attempt -le 2; $attempt++) {
    try {
        $null = Invoke-IntuneHydration -SettingsPath $settingsPath -AccessToken $AccessToken -WhatIf:$whatIf -ErrorAction Stop
        $abortMessage = $null
        break
    } catch {
        $abortMessage = "The module run threw: $($_.Exception.Message)"
        if ($attempt -gt 1 -or $_.FullyQualifiedErrorId -notlike 'Prerequisite*') {
            break
        }
        Write-Warning "The module pre-flight failed. Running the $Slice $Phase phase once more in $RetryDelaySeconds s."
        Start-Sleep -Seconds $RetryDelaySeconds
    }
}

$logs = @(Get-ChildItem -Path $logSource -Filter '*.log' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $started } | Sort-Object LastWriteTime)
if ($logs.Count -gt 0) {
    $logDir = Join-Path -Path $reportDir -ChildPath 'logs'
    $null = New-Item -Path $logDir -ItemType Directory -Force
    $logs | Copy-Item -Destination $logDir -Force
}

if ($abortMessage -or -not (Test-Path -LiteralPath $reportPath -PathType Leaf)) {
    $tail = if ($logs.Count -gt 0) { (Get-Content -LiteralPath $logs[-1].FullName -Tail 20) -join "`n" } else { 'No module log was written.' }
    $reason = if ($abortMessage) { $abortMessage } else { "The module wrote no report at '$reportPath'." }
    $abortMessage = "$reason`nLast log lines:`n$tail"
}

$convertParams = @{
    ReportPath = $reportPath
    Slice      = $Slice
    Phase      = $Phase
    Mode       = $Mode
    Prefix     = $prefix
    ToolSha    = $ToolSha
    OutFile    = $resultsPath
}
if ($abortMessage) {
    $convertParams['AbortMessage'] = $abortMessage
}
& (Join-Path -Path $PSScriptRoot -ChildPath 'ConvertTo-SmokeResult.ps1') @convertParams

if ($Phase -eq 'create') {
    # Collection by import key and result type, for the types that always live in one collection.
    $collectionOfType = @{
        'dynamicGroups|DynamicGroup'                    = 'groups'
        'staticGroups|StaticGroup'                      = 'groups'
        'deviceFilters|DeviceFilter'                    = 'deviceManagement/assignmentFilters'
        'conditionalAccess|ConditionalAccessPolicy'     = 'identity/conditionalAccess/policies'
        'enrollmentProfiles|AutopilotDeploymentProfile' = 'deviceManagement/windowsAutopilotDeploymentProfiles'
        'enrollmentProfiles|AutopilotDevicePreparation' = 'deviceManagement/configurationPolicies'
        'enrollmentProfiles|EnrollmentStatusPage'       = 'deviceManagement/deviceEnrollmentConfigurations'
        'mobileApps|MobileApp'                          = 'deviceAppManagement/mobileApps'
        'mobileApps|WinGetWin32App'                     = 'deviceAppManagement/mobileApps'
        'mobileApps|WinGetRemediation'                  = 'deviceManagement/deviceHealthScripts'
        'remediations|Remediation'                      = 'deviceManagement/deviceHealthScripts'
        'windowsUpdates|WindowsFeatureUpdateProfile'    = 'deviceManagement/windowsFeatureUpdateProfiles'
        'windowsUpdates|WindowsQualityUpdatePolicy'     = 'deviceManagement/windowsQualityUpdatePolicies'
    }
    $created = @((Read-SmokeJson -Path $resultsPath)['items'] | Where-Object { $_['outcome'] -eq 'created' -and $_['id'] } | ForEach-Object {
            [ordered]@{ category = $_['category']; objectType = $collectionOfType["$($_['category'])|$($_['objectType'])"]; id = $_['id']; rawName = $_['rawName']; url = $null }
        })
    Write-SmokeJson -InputObject $created -Path (Join-Path -Path $outRoot -ChildPath "created-ids.module.$Slice.json")
}

if ($abortMessage) {
    Write-Host "::error title=Module $Slice $Phase aborted::$(($abortMessage -split "`n")[0])"
    exit 1
}
exit 0
