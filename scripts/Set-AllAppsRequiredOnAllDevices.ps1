#Requires -Version 7.0

<#
.SYNOPSIS
    Assigns all Intune apps as required on all devices.

.DESCRIPTION
    Queries Microsoft Intune mobile apps, preserves any existing assignments, and adds
    a Required assignment targeting All Devices when one does not already exist.
    Supports -WhatIf for dry-run validation.

.PARAMETER AppTypes
    Mobile app @odata.type values to include. Defaults to common deployable app types.

.EXAMPLE
    ./scripts/Set-AllAppsRequiredOnAllDevices.ps1 -WhatIf

.EXAMPLE
    ./scripts/Set-AllAppsRequiredOnAllDevices.ps1
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string[]]$AppTypes = @(
        '#microsoft.graph.win32LobApp',
        '#microsoft.graph.winGetApp',
        '#microsoft.graph.microsoftStoreForBusinessApp',
        '#microsoft.graph.officeSuiteApp',
        '#microsoft.graph.windowsMicrosoftEdgeApp',
        '#microsoft.graph.windowsUniversalAppX',
        '#microsoft.graph.iosStoreApp',
        '#microsoft.graph.iosLobApp',
        '#microsoft.graph.managedIOSStoreApp',
        '#microsoft.graph.androidStoreApp',
        '#microsoft.graph.androidLobApp',
        '#microsoft.graph.managedAndroidStoreApp',
        '#microsoft.graph.macOSLobApp',
        '#microsoft.graph.macOSDmgApp',
        '#microsoft.graph.macOSPkgApp'
    )
)

. (Join-Path -Path $PSScriptRoot -ChildPath 'AssignmentHelpers.ps1')

function Set-AppRequiredAssignment {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$AppId,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$AppName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$MobileAppType
    )

    $existingAssignments = Get-MobileAppAssignment -AppId $AppId

    # Skip if already has a Required assignment targeting All Devices
    $existingRequired = @(
        $existingAssignments | Where-Object {
            $_.intent -eq 'required' -and
            $_.target.'@odata.type' -eq '#microsoft.graph.allDevicesAssignmentTarget'
        }
    )

    if ($existingRequired.Count -gt 0) {
        return [PSCustomObject]@{
            Name   = $AppName
            Type   = $MobileAppType
            Status = 'Skipped'
            Reason = 'Already required on All Devices'
        }
    }

    # Build the assignment list: preserve existing + add the new required assignment
    $assignmentPayload = [System.Collections.Generic.List[object]]::new()
    foreach ($assignment in $existingAssignments) {
        $assignmentPayload.Add((ConvertTo-MobileAppAssignmentPayload -Assignment $assignment))
    }

    $assignmentPayload.Add(@{
            '@odata.type' = '#microsoft.graph.mobileAppAssignment'
            intent        = 'required'
            target        = @{
                '@odata.type' = '#microsoft.graph.allDevicesAssignmentTarget'
            }
            settings      = Get-MobileAppAssignmentSetting -MobileAppType $MobileAppType -Intent 'required' -ExistingAssignments $existingAssignments
        })

    if (-not $PSCmdlet.ShouldProcess($AppName, 'Assign as Required on All Devices')) {
        return [PSCustomObject]@{
            Name   = $AppName
            Type   = $MobileAppType
            Status = 'WhatIf'
            Reason = $null
        }
    }

    $bodyJson = @{
        mobileAppAssignments = @($assignmentPayload)
    } | ConvertTo-Json -Depth 30

    Invoke-MgGraphRequest -Method POST -Uri "beta/deviceAppManagement/mobileApps/$AppId/assign" -Body $bodyJson -ContentType 'application/json' -ErrorAction Stop | Out-Null

    return [PSCustomObject]@{
        Name   = $AppName
        Type   = $MobileAppType
        Status = 'Assigned'
        Reason = $null
    }
}

# --- Main ---

if ($MyInvocation.InvocationName -ne '.') {
    Connect-AssignmentGraph

    $apps = Get-IntuneMobileAppByType -IncludedTypes $AppTypes
    if ($apps.Count -eq 0) {
        Write-Warning 'No matching apps were found in Intune.'
        return
    }

    $results = foreach ($app in $apps) {
        try {
            Set-AppRequiredAssignment -AppId $app.id -AppName $app.displayName -MobileAppType $app.'@odata.type'
        } catch {
            [PSCustomObject]@{
                Name   = [string]$app.displayName
                Type   = [string]$app.'@odata.type'
                Status = 'Failed'
                Reason = $_.Exception.Message
            }
        }
    }

    $results
}
