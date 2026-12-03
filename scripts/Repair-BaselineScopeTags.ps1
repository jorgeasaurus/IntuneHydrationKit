#Requires -Version 7.0

<#
.SYNOPSIS
    Repairs Intune Hydration Kit Settings Catalog policies that reference a scope tag missing from the tenant.

.DESCRIPTION
    IntuneHydrationKit 1.4.1 and earlier imported the 80 CISv3 Edge L1 policies with the source tenant's
    scope tag ID (2). In a tenant without that tag the Intune admin center shows "Scope tag deleted".
    Updating the module does not repair them because existing policies are skipped on import.

    This script finds Settings Catalog policies created by the kit (hydration marker in the description)
    whose roleScopeTagIds reference an ID that does not exist in the tenant, removes the missing IDs, and
    falls back to the built-in Default scope tag (0) when no valid ID remains. Only roleScopeTagIds is
    changed; settings and assignments are untouched.

    A scope tag ID that exists in the tenant is left alone by default, because the script cannot tell a
    deliberate tag from a coincidental match. Use -StaleScopeTagId to also remove specific existing IDs.

.PARAMETER PolicyId
    Limit the repair to these policy IDs. Explicitly listed policies are repaired even without the
    hydration marker.

.PARAMETER StaleScopeTagId
    Scope tag IDs to remove even though they exist in the tenant. Use when the tenant has its own scope
    tag with the same ID as the one carried by the templates (2). The Default scope tag (0) is never removed.

.PARAMETER IncludeUnmanaged
    Also repair Settings Catalog policies that do not carry the hydration marker.

.EXAMPLE
    ./scripts/Repair-BaselineScopeTags.ps1 -WhatIf

.EXAMPLE
    ./scripts/Repair-BaselineScopeTags.ps1

.EXAMPLE
    ./scripts/Repair-BaselineScopeTags.ps1 -StaleScopeTagId 2 -WhatIf
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string[]]$PolicyId,

    [Parameter()]
    [ValidatePattern('^\d+$')]
    [string[]]$StaleScopeTagId,

    [Parameter()]
    [switch]$IncludeUnmanaged
)

$script:RepairHydrationMarkers = @('Imported by Intune Hydration Kit', 'Imported by Intune-Hydration-Kit')
$script:RepairDefaultScopeTagId = '0'

function Connect-ScopeTagRepairGraph {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string[]]$RequiredScope = @('DeviceManagementConfiguration.ReadWrite.All', 'DeviceManagementRBAC.Read.All')
    )

    $context = Get-MgContext
    if (-not $context) {
        Connect-MgGraph -Scopes $RequiredScope -NoWelcome | Out-Null
        return
    }

    $missingScopes = @($RequiredScope | Where-Object { $context.Scopes -notcontains $_ })
    if ($missingScopes.Count -eq 0) {
        return
    }

    # Reconnect to the same tenant and cloud. A bare reconnect signs a guest administrator into
    # their home tenant, and this script would then write to the wrong tenant.
    if ([string]::IsNullOrWhiteSpace($context.TenantId)) {
        throw "The current Graph session is missing scopes ($($missingScopes -join ', ')) and has no tenant ID to reconnect to. Run Connect-MgGraph -TenantId <tenant> -Scopes $($RequiredScope -join ', ') and retry."
    }

    $connectParams = @{
        Scopes    = $RequiredScope
        TenantId  = [string]$context.TenantId
        NoWelcome = $true
    }
    if (-not [string]::IsNullOrWhiteSpace($context.Environment)) {
        $connectParams.Environment = [string]$context.Environment
    }

    Disconnect-MgGraph | Out-Null
    Connect-MgGraph @connectParams | Out-Null
}

function Get-TenantScopeTagId {
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $ids = [System.Collections.Generic.List[string]]::new()
    $uri = 'beta/deviceManagement/roleScopeTags?$select=id,displayName'

    do {
        $response = Invoke-MgGraphRequest -Method GET -Uri $uri -ErrorAction Stop
        foreach ($tag in @($response.value)) {
            $ids.Add([string]$tag.id)
        }

        $uri = $response.'@odata.nextLink'
    } while ($uri)

    # Fail closed: an empty or Default-less list means the read did not return the tenant's real tags.
    if ($ids -notcontains $script:RepairDefaultScopeTagId) {
        throw 'The tenant scope tag list does not contain the built-in Default scope tag (0). Refusing to repair policies from an incomplete list.'
    }

    return [string[]]$ids.ToArray()
}

function Test-ScopeTagRepairManagedPolicy {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Description
    )

    foreach ($marker in $script:RepairHydrationMarkers) {
        if ($Description -like "*$marker*") {
            return $true
        }
    }

    return $false
}

function Get-ScopeTagRepairCandidate {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter()]
        [string[]]$PolicyId,

        [Parameter()]
        [switch]$IncludeUnmanaged
    )

    $policies = [System.Collections.Generic.List[object]]::new()
    $uri = 'beta/deviceManagement/configurationPolicies?$select=id,name,description,roleScopeTagIds'

    do {
        $response = Invoke-MgGraphRequest -Method GET -Uri $uri -ErrorAction Stop
        foreach ($policy in @($response.value)) {
            $isExplicitPolicy = $policy.id -in $PolicyId
            $isRequestedPolicy = $PolicyId.Count -eq 0 -or $isExplicitPolicy
            $isManagedPolicy = Test-ScopeTagRepairManagedPolicy -Description ([string]$policy.description)
            if ($isRequestedPolicy -and ($isManagedPolicy -or $IncludeUnmanaged -or $isExplicitPolicy)) {
                $policies.Add($policy)
            }
        }

        $uri = $response.'@odata.nextLink'
    } while ($uri)

    return @($policies)
}

function Resolve-RepairedScopeTagId {
    <#
    .SYNOPSIS
        Returns the scope tag IDs a policy should keep, or $null when no repair is needed.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$CurrentScopeTagId,

        [Parameter(Mandatory)]
        [string[]]$TenantScopeTagId,

        [Parameter()]
        [string[]]$StaleScopeTagId
    )

    $current = @($CurrentScopeTagId | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
    $kept = @($current | Where-Object {
            $_ -eq $script:RepairDefaultScopeTagId -or ($_ -in $TenantScopeTagId -and $_ -notin $StaleScopeTagId)
        } | Select-Object -Unique)

    if ($current.Count -gt 0 -and $kept.Count -eq $current.Count) {
        return $null
    }

    # A policy with no scope tags at all is not broken; Intune treats it as Default.
    if ($current.Count -eq 0) {
        return $null
    }

    if ($kept.Count -eq 0) {
        return [string[]]@($script:RepairDefaultScopeTagId)
    }

    return [string[]]$kept
}

function Repair-ConfigurationPolicyScopeTag {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [object]$Policy,

        [Parameter(Mandatory)]
        [string[]]$TenantScopeTagId,

        [Parameter()]
        [string[]]$StaleScopeTagId
    )

    $before = @($Policy.roleScopeTagIds | ForEach-Object { [string]$_ })
    $after = Resolve-RepairedScopeTagId -CurrentScopeTagId $before -TenantScopeTagId $TenantScopeTagId -StaleScopeTagId $StaleScopeTagId
    if ($null -eq $after) {
        return
    }

    $result = [ordered]@{
        Name   = [string]$Policy.name
        Id     = [string]$Policy.id
        Before = $before -join ','
        After  = $after -join ','
        Status = 'Repaired'
        Reason = $null
    }

    if (-not $PSCmdlet.ShouldProcess([string]$Policy.name, "Set roleScopeTagIds from [$($result.Before)] to [$($result.After)]")) {
        $result.Status = if ($WhatIfPreference) { 'WouldRepair' } else { 'Skipped' }
        return [PSCustomObject]$result
    }

    $policyUri = "beta/deviceManagement/configurationPolicies/$($Policy.id)"
    $bodyJson = @{ roleScopeTagIds = @($after) } | ConvertTo-Json -Depth 5
    Invoke-MgGraphRequest -Method PATCH -Uri $policyUri -Body $bodyJson -ContentType 'application/json' -ErrorAction Stop | Out-Null

    $verified = Invoke-MgGraphRequest -Method GET -Uri "$policyUri`?`$select=id,roleScopeTagIds" -ErrorAction Stop
    $verifiedIds = @($verified.roleScopeTagIds | ForEach-Object { [string]$_ } | Sort-Object)
    if (($verifiedIds -join ',') -ne ((@($after) | Sort-Object) -join ',')) {
        throw "Policy '$($Policy.name)' reports roleScopeTagIds [$($verifiedIds -join ',')] after the update; expected [$($result.After)]."
    }

    return [PSCustomObject]$result
}

function Invoke-BaselineScopeTagRepair {
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([object[]])]
    param(
        [Parameter()]
        [string[]]$PolicyId,

        [Parameter()]
        [string[]]$StaleScopeTagId,

        [Parameter()]
        [switch]$IncludeUnmanaged
    )

    Connect-ScopeTagRepairGraph

    $tenantScopeTagIds = Get-TenantScopeTagId
    $policies = Get-ScopeTagRepairCandidate -PolicyId $PolicyId -IncludeUnmanaged:$IncludeUnmanaged
    if ($policies.Count -eq 0) {
        Write-Warning 'No matching Settings Catalog policies were found.'
        return
    }

    $results = foreach ($policy in $policies) {
        try {
            Repair-ConfigurationPolicyScopeTag -Policy $policy -TenantScopeTagId $tenantScopeTagIds -StaleScopeTagId $StaleScopeTagId -WhatIf:$WhatIfPreference
        } catch {
            [PSCustomObject]@{
                Name   = [string]$policy.name
                Id     = [string]$policy.id
                Before = @($policy.roleScopeTagIds) -join ','
                After  = $null
                Status = 'Failed'
                Reason = $_.Exception.Message
            }
        }
    }

    $results = @($results | Where-Object { $_ })
    if ($results.Count -eq 0) {
        Write-Information "Checked $($policies.Count) policies; none reference a missing scope tag." -InformationAction Continue
        return
    }

    return $results
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-BaselineScopeTagRepair -PolicyId $PolicyId -StaleScopeTagId $StaleScopeTagId -IncludeUnmanaged:$IncludeUnmanaged -WhatIf:$WhatIfPreference
}
