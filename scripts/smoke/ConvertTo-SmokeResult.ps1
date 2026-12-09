#Requires -Version 7.0

<#
.SYNOPSIS
    Turns the module's Hydration-Summary.json into a smoke-results.v1 file.
.DESCRIPTION
    No Graph and no tenant access. Each entry of the report's Results becomes one item:

    category      ImportKey
    templatePath  TemplatePath, or null
    name          Name with the smoke tag removed ('<tag> X' and 'X - <tag>' give 'X')
    rawName       Name
    objectType    Type, or null
    outcome       from Action and, for Skipped, from Status (see below)
    graphStatus   HttpStatus, or null
    graphCode     ErrorCode, or null
    subCode       leading numeric code of Status ('1267: Cannot...' gives '1267'), also after the
                  'HTTP <status> - ' prefix and label of a single-request failure ('HTTP 400 - Invalid
                  request - 1267: Cannot...' gives '1267', for any status), the Graph code of a
                  known skip reason, as in the web app ('Requires a Microsoft Agent 365 or Microsoft 365 E7
                  license' gives '1267', the retired 'AllAgentIdUsers' condition reason gives '1342', and
                  'Requires tenant authorization for Microsoft Graph private preview feature: <feature>'
                  gives '1101'), or null. The module's pre-flight 'Requires private preview: <feature>' has
                  no Graph code and gives null.
    message       Status, or null
    id            Id, or null
    attempts      Attempts, only when it is more than 0 (a WinGet Win32 app create: the apps it made,
                  the last one included). Other items leave it out.

    Action                    outcome
    Created / Updated         created / updated
    Deleted                   deleted
    WouldCreate, WouldUpdate  would-create
    WouldDelete               would-delete
    Failed                    failed
    Skipped                   the first Status rule that matches, ignoring case:

    Status matches                                                  outcome         Status texts in the module
    already (exists|current)                                        skipped-exists  Already exists; Already exists (race condition);
                                                                                    Already exists (legacy name); Group already exists;
                                                                                    Group already exists (race condition);
                                                                                    Group already exists with correct owner; Already current
    licen[cs]e, private preview, FeatureUnavailable,                skipped-gated   Requires Premium P2 license; Requires private preview: <feature>;
    InsufficientPermissions, No DEP token,                                          Requires a Microsoft Agent 365 or Microsoft 365 E7 license;
    'AllAgentIdUsers' users condition                                               Requires tenant authorization for Microsoft Graph private
                                                                                    preview feature: <feature>;
                                                                                    Microsoft Graph no longer accepts the 'AllAgentIdUsers' users
                                                                                    condition that this template uses, ...;
                                                                                    Missing Windows Driver Update license (...);
                                                                                    FeatureUnavailable; InsufficientPermissions; No DEP token configured
    must be disabled, in use, existing assignments,                 skipped-inuse   Not deleted: policy is <state> (must be disabled)
    used by one or more assignments                                                 Not deleted: in use by a compliance policy;
                                                                                    Device filter is used by one or more assignments. ...
    anything else                                                   skipped-other   Already deleted; Group exists after indeterminate creation response;
                                                                                    No packages; Unsupported @odata.type: <type>; Missing @odata.type;
                                                                                    Unknown @odata.type: <type>; No endpoint mapping for <folder>;
                                                                                    No Windows enrollment templates found; ...;
                                                                                    No macOS enrollment templates found; ...

    'Group exists after indeterminate creation response' is skipped-other, not skipped-exists: the
    group most likely exists because the run's own create succeeded, so it is not a collision.

    An entry of Results without an Action is not a hydration result and is skipped with a warning.
    The module puts some Graph responses there, for example the localized messages that
    Import-IntuneNotificationTemplate creates.

    A missing report gives a file with aborted = true, the abort message and no items. -AbortMessage marks
    the file aborted too, and keeps the items of a report that exists. The script
    throws when the prefix is not a smoke prefix, when the report is not JSON, and when a result
    has no ImportKey, no name or an Action it does not know.
.PARAMETER ReportPath
    Path to Hydration-Summary.json. The file may be missing.
.PARAMETER Slice
    Slice of the run: core, apps or cis.
.PARAMETER Phase
    Phase of the run: create, delete-plan or delete.
.PARAMETER Mode
    Mode of the run: offline, dry-run or live.
.PARAMETER Prefix
    Name prefix of the run, for example '[smokeps] '.
.PARAMETER ToolSha
    Commit of the module under test. It is also the catalogSha.
.PARAMETER OutFile
    Path of the smoke-results.v1 file.
.PARAMETER AbortMessage
    Marks the file aborted with this message, for a run that threw. The items of an existing report are kept.
.EXAMPLE
    ./scripts/smoke/ConvertTo-SmokeResult.ps1 -ReportPath smoke-out/module/core/create/Hydration-Summary.json -Slice core -Phase create -Mode live -Prefix '[smokeps] ' -ToolSha $env:GITHUB_SHA -OutFile smoke-out/module.core.create.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ReportPath,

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
    [string]$Prefix,

    [Parameter()]
    [string]$ToolSha,

    [Parameter(Mandatory)]
    [string]$OutFile,

    [Parameter()]
    [string]$AbortMessage
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$actionOutcomes = @{
    'Created'     = 'created'
    'Updated'     = 'updated'
    'Deleted'     = 'deleted'
    'WouldCreate' = 'would-create'
    'WouldUpdate' = 'would-create'
    'WouldDelete' = 'would-delete'
    'Failed'      = 'failed'
}

# Rules for Skipped results, tried in order against Status. No match gives skipped-other.
$skippedOutcomes = [ordered]@{
    'already (exists|current)'                                                                                             = 'skipped-exists'
    "licen[cs]e|private preview|FeatureUnavailable|InsufficientPermissions|No DEP token|'AllAgentIdUsers' users condition" = 'skipped-gated'
    'must be disabled|\bin use\b|existing assignments|used by one or more assignments'                                     = 'skipped-inuse'
}

function Get-SmokeOutcome {
    # Returns the smoke outcome of one module result.
    param([string]$Action, [string]$Status)

    if ($actionOutcomes.ContainsKey($Action)) {
        return $actionOutcomes[$Action]
    }
    if ($Action -ne 'Skipped') {
        throw "Unknown result Action '$Action'."
    }
    foreach ($pattern in $skippedOutcomes.Keys) {
        if ($Status -match $pattern) {
            return $skippedOutcomes[$pattern]
        }
    }

    return 'skipped-other'
}

$null = Get-SmokeTag -Prefix $Prefix
$toolVersion = (Import-PowerShellDataFile -Path (Join-Path -Path $PSScriptRoot -ChildPath '../../IntuneHydrationKit.psd1')).ModuleVersion
$sha = if ($ToolSha) { $ToolSha } else { $null }
$items = [System.Collections.Generic.List[object]]::new()
$reportExists = Test-Path -LiteralPath $ReportPath -PathType Leaf

if ($reportExists) {
    $report = Read-SmokeJson -Path $ReportPath
    $index = -1
    $notResults = 0
    foreach ($result in $report['Results']) {
        $index++
        if ($result -isnot [System.Collections.IDictionary] -or -not $result['Action']) {
            $notResults++
            continue
        }
        $rawName = "$($result['Name'])"
        $name = Remove-SmokeTag -Name $rawName -Tag $Prefix
        if (-not $result['ImportKey'] -or -not $name) {
            throw "Result $index ('$rawName') in '$ReportPath' has no ImportKey or no name."
        }
        $status = "$($result['Status'])"
        $item = [ordered]@{
            category     = $result['ImportKey']
            templatePath = if ($result['TemplatePath']) { $result['TemplatePath'] } else { $null }
            name         = $name
            rawName      = $rawName
            objectType   = if ($result['Type']) { $result['Type'] } else { $null }
            outcome      = Get-SmokeOutcome -Action $result['Action'] -Status $status
            graphStatus  = if ($result['HttpStatus']) { [int]$result['HttpStatus'] } else { $null }
            graphCode    = if ($result['ErrorCode']) { $result['ErrorCode'] } else { $null }
            subCode      = Get-SmokeSubCode -Message $status
            message      = if ($status) { $status } else { $null }
            id           = if ($result['Id']) { $result['Id'] } else { $null }
        }
        if ($result['Attempts'] -gt 0) {
            $item.attempts = [int]$result['Attempts']
        }
        $items.Add($item)
    }
    if ($notResults) {
        Write-Warning "Skipped $notResults entries of Results in '$ReportPath' that have no Action and are not hydration results."
    }
}

Write-SmokeJson -Path $OutFile -InputObject ([ordered]@{
        schema       = 'smoke-results.v1'
        tool         = 'module'
        toolVersion  = $toolVersion
        toolSha      = $sha
        catalogSha   = $sha
        slice        = $Slice.ToLowerInvariant()
        phase        = $Phase.ToLowerInvariant()
        mode         = $Mode.ToLowerInvariant()
        prefix       = $Prefix
        aborted      = -not $reportExists -or [bool]$AbortMessage
        abortMessage = if ($AbortMessage) { $AbortMessage } elseif (-not $reportExists) { "The module wrote no report at '$ReportPath'." } else { $null }
        items        = $items.ToArray()
    })
