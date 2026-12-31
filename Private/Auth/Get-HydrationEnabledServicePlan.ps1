function Get-HydrationEnabledServicePlan {
    <#
    .SYNOPSIS
        Returns enabled and provisioned service plans from tenant subscribed SKUs.
    .DESCRIPTION
        Queries beta/subscribedSkus and returns one object per active service plan where
        the parent SKU has capabilityStatus 'Enabled' or 'Warning' (grace period) and the
        plan has provisioningStatus 'Success'.
    .PARAMETER IncludeUnprovisioned
        Also return plans on active SKUs whose provisioningStatus is not 'Success'
        (for example Disabled or PendingActivation), so callers can tell a disabled plan
        apart from a plan the SKU does not carry.
    .OUTPUTS
        PSCustomObject[] with ServicePlanName, SkuPartNumber, and ProvisioningStatus properties.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [switch]$IncludeUnprovisioned
    )

    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
        $null = Update-HydrationGraphTokenIfNeeded
    }
    $subscribedSkus = Invoke-MgGraphRequest -Method GET -Uri "beta/subscribedSkus?`$select=id,skuPartNumber,capabilityStatus,servicePlans" -ErrorAction Stop
    $enabledPlans = [System.Collections.Generic.List[object]]::new()

    foreach ($sku in @($subscribedSkus.value)) {
        if ($sku.capabilityStatus -notin @('Enabled', 'Warning')) {
            continue
        }

        foreach ($plan in @($sku.servicePlans)) {
            if ([string]::IsNullOrWhiteSpace([string]$plan.servicePlanName)) {
                continue
            }

            if ($IncludeUnprovisioned -or $plan.provisioningStatus -eq 'Success') {
                $enabledPlans.Add([PSCustomObject]@{
                        ServicePlanName    = [string]$plan.servicePlanName
                        SkuPartNumber      = [string]$sku.skuPartNumber
                        ProvisioningStatus = [string]$plan.provisioningStatus
                    })
            }
        }
    }

    return , $enabledPlans.ToArray()
}
