function Get-HydrationEnabledServicePlan {
    <#
    .SYNOPSIS
        Returns enabled and provisioned service plans from tenant subscribed SKUs.
    .DESCRIPTION
        Queries beta/subscribedSkus and returns one object per active service plan where
        the parent SKU has capabilityStatus 'Enabled' or 'Warning' (grace period) and the
        plan has provisioningStatus 'Success'.
    .OUTPUTS
        PSCustomObject[] with ServicePlanName and SkuPartNumber properties.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()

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
            if ($plan.provisioningStatus -eq 'Success' -and -not [string]::IsNullOrWhiteSpace([string]$plan.servicePlanName)) {
                $enabledPlans.Add([PSCustomObject]@{
                        ServicePlanName = [string]$plan.servicePlanName
                        SkuPartNumber   = [string]$sku.skuPartNumber
                    })
            }
        }
    }

    return , $enabledPlans.ToArray()
}
