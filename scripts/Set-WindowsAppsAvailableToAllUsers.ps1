#Requires -Version 7.0

<#
.SYNOPSIS
    Assigns Intune Windows apps as available to all users.

.DESCRIPTION
    Queries Microsoft Intune mobile apps, filters to Windows app types, preserves any
    existing assignments, and adds an Available assignment for All Users when the app
    does not already have an All Users assignment. This is intended as a development
    helper for quickly enabling user-available Windows apps in a test tenant.

.PARAMETER WindowsAppTypes
    Windows mobile app @odata.type values to include.

.EXAMPLE
    ./scripts/Set-WindowsAppsAvailableToAllUsers.ps1

.EXAMPLE
    ./scripts/Set-WindowsAppsAvailableToAllUsers.ps1 -WhatIf
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string[]]$WindowsAppTypes = @(
        '#microsoft.graph.win32LobApp',
        '#microsoft.graph.winGetApp',
        '#microsoft.graph.microsoftStoreForBusinessApp',
        '#microsoft.graph.officeSuiteApp',
        '#microsoft.graph.windowsMicrosoftEdgeApp',
        '#microsoft.graph.windowsUniversalAppX'
    )
)

. (Join-Path -Path $PSScriptRoot -ChildPath 'AssignmentHelpers.ps1')

function Set-MobileAppAvailability {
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
    $allUsersAssignment = @(
        $existingAssignments | Where-Object {
            $_.target.'@odata.type' -eq '#microsoft.graph.allLicensedUsersAssignmentTarget'
        }
    )

    if ($allUsersAssignment.Count -gt 0) {
        return [PSCustomObject]@{
            Name   = $AppName
            Type   = $MobileAppType
            Status = 'Skipped'
            Reason = 'Already has an All Users assignment'
        }
    }

    $assignmentPayload = [System.Collections.Generic.List[object]]::new()
    foreach ($assignment in $existingAssignments) {
        $assignmentPayload.Add((ConvertTo-MobileAppAssignmentPayload -Assignment $assignment))
    }

    $assignmentPayload.Add(@{
            '@odata.type' = '#microsoft.graph.mobileAppAssignment'
            intent        = 'available'
            target        = @{
                '@odata.type' = '#microsoft.graph.allLicensedUsersAssignmentTarget'
            }
            settings      = Get-MobileAppAssignmentSetting -MobileAppType $MobileAppType -Intent 'available' -ExistingAssignments $existingAssignments
        })

    if (-not $PSCmdlet.ShouldProcess($AppName, 'Assign as Available to All Users')) {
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

if ($MyInvocation.InvocationName -ne '.') {
    Connect-AssignmentGraph

    $windowsApps = Get-IntuneMobileAppByType -IncludedTypes $WindowsAppTypes
    if ($windowsApps.Count -eq 0) {
        Write-Warning 'No Windows apps were found in Intune.'
        return
    }

    $results = foreach ($app in $windowsApps) {
        try {
            Set-MobileAppAvailability -AppId $app.id -AppName $app.displayName -MobileAppType $app.'@odata.type'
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
