#Requires -Version 7.0

<#
.SYNOPSIS
    Shared helpers for the app assignment scripts.

.DESCRIPTION
    Dot-sourced by Set-AllAppsRequiredOnAllDevices.ps1 and
    Set-WindowsAppsAvailableToAllUsers.ps1.
#>

function Connect-AssignmentGraph {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$RequiredScope = 'DeviceManagementApps.ReadWrite.All'
    )

    $context = Get-MgContext
    if (-not $context) {
        Connect-MgGraph -Scopes $RequiredScope -NoWelcome | Out-Null
        return
    }

    if ($context.Scopes -notcontains $RequiredScope) {
        Disconnect-MgGraph | Out-Null
        Connect-MgGraph -Scopes $RequiredScope -NoWelcome | Out-Null
    }
}

function ConvertTo-PlainValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$InputObject,

        [Parameter()]
        [System.Collections.Generic.HashSet[object]]$Seen = [System.Collections.Generic.HashSet[object]]::new()
    )

    if ($null -eq $InputObject) {
        return $null
    }

    $type = $InputObject.GetType()
    if ($type.IsValueType -or $InputObject -is [string]) {
        return $InputObject
    }

    if ($Seen.Contains($InputObject)) {
        return $null
    }
    $null = $Seen.Add($InputObject)

    try {
        if ($InputObject -is [System.Collections.IDictionary]) {
            $hash = @{}
            foreach ($key in $InputObject.Keys) {
                $hash[$key] = ConvertTo-PlainValue -InputObject $InputObject[$key] -Seen $Seen
            }
            return $hash
        }

        if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
            $hash = @{}
            foreach ($prop in $InputObject.PSObject.Properties) {
                $hash[$prop.Name] = ConvertTo-PlainValue -InputObject $prop.Value -Seen $Seen
            }
            return $hash
        }

        if ($InputObject -is [System.Collections.IEnumerable]) {
            $list = [System.Collections.Generic.List[object]]::new()
            foreach ($item in $InputObject) {
                $list.Add((ConvertTo-PlainValue -InputObject $item -Seen $Seen))
            }
            return [object[]]$list.ToArray()
        }

        return $InputObject
    } finally {
        $null = $Seen.Remove($InputObject)
    }
}

function Get-IntuneMobileAppByType {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$IncludedTypes
    )

    $apps = [System.Collections.Generic.List[object]]::new()
    $uri = 'beta/deviceAppManagement/mobileApps'

    do {
        $response = Invoke-MgGraphRequest -Method GET -Uri $uri -ErrorAction Stop
        if ($null -ne $response.value) {
            foreach ($app in @($response.value)) {
                if ($null -ne $app -and $app.'@odata.type' -in $IncludedTypes) {
                    $apps.Add($app)
                }
            }
        }

        $uri = $response.'@odata.nextLink'
    } while ($uri)

    return , $apps.ToArray()
}

function Get-MobileAppAssignment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$AppId
    )

    $assignments = [System.Collections.Generic.List[object]]::new()
    $uri = "beta/deviceAppManagement/mobileApps/$AppId/assignments"

    do {
        $response = Invoke-MgGraphRequest -Method GET -Uri $uri -ErrorAction Stop
        if ($null -ne $response.value) {
            foreach ($assignment in @($response.value)) {
                if ($null -ne $assignment) {
                    $assignments.Add($assignment)
                }
            }
        }

        $uri = $response.'@odata.nextLink'
    } while ($uri)

    return , $assignments.ToArray()
}

function ConvertTo-WritableAssignmentSetting {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Settings
    )

    $writableSettings = ConvertTo-PlainValue -InputObject $Settings
    if ($writableSettings -is [System.Collections.IDictionary]) {
        foreach ($readOnlyKey in @('id', 'lastModifiedDateTime')) {
            if ($writableSettings.Contains($readOnlyKey)) {
                $null = $writableSettings.Remove($readOnlyKey)
            }
        }
    }

    return $writableSettings
}

function Get-MobileAppAssignmentSetting {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$MobileAppType,

        [Parameter(Mandatory)]
        [ValidateSet('required', 'available')]
        [string]$Intent,

        [Parameter()]
        [AllowNull()]
        [object[]]$ExistingAssignments
    )

    $matchingAssignment = @($ExistingAssignments | Where-Object { $_.intent -eq $Intent } | Select-Object -First 1)
    if ($matchingAssignment.Count -gt 0 -and $null -ne $matchingAssignment[0].settings) {
        return ConvertTo-WritableAssignmentSetting -Settings $matchingAssignment[0].settings
    }

    switch ($MobileAppType) {
        '#microsoft.graph.win32LobApp' {
            return @{
                '@odata.type'                = '#microsoft.graph.win32LobAppAssignmentSettings'
                notifications                = 'showAll'
                deliveryOptimizationPriority = 'notConfigured'
                installTimeSettings          = $null
                restartSettings              = $null
            }
        }
        default {
            return $null
        }
    }
}

function ConvertTo-MobileAppAssignmentPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [object]$Assignment
    )

    process {
        @{
            '@odata.type' = '#microsoft.graph.mobileAppAssignment'
            intent        = [string]$Assignment.intent
            target        = ConvertTo-PlainValue -InputObject $Assignment.target
            settings      = ConvertTo-WritableAssignmentSetting -Settings $Assignment.settings
        }
    }
}
