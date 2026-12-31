function Test-DefenderForEndpointLicense {
    <#
    .SYNOPSIS
        Checks if the tenant has a Microsoft Defender for Endpoint license
    .DESCRIPTION
        The Microsoft Defender for Endpoint security baseline requires Microsoft Defender for Endpoint.
        This function checks the tenant's subscribed SKUs for an enabled Defender for Endpoint service plan:
        - WINDEFATP: Defender for Endpoint Plan 2 (standalone, Windows E5, Microsoft 365 E5/A5/G5, Defender Suite)
        - MDE_LITE: Defender for Endpoint Plan 1 (standalone, Microsoft 365 E3/A3/G3)
        - MDE_SMB: Microsoft Defender for Business (standalone, Microsoft 365 Business Premium)
    .EXAMPLE
        Test-DefenderForEndpointLicense
        Returns $true if a Defender for Endpoint license is found, $false otherwise
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Reference: https://learn.microsoft.com/entra/identity/users/licensing-service-plan-reference
    $defenderServicePlans = @(
        'WINDEFATP',
        'MDE_LITE',
        'MDE_SMB'
    )

    try {
        $enabledPlans = Get-HydrationEnabledServicePlan

        foreach ($plan in $enabledPlans) {
            if ($plan.ServicePlanName -in $defenderServicePlans) {
                Write-Verbose "Found Microsoft Defender for Endpoint license: $($plan.ServicePlanName) in SKU $($plan.SkuPartNumber)"
                return $true
            }
        }

        Write-Verbose "No Microsoft Defender for Endpoint license found in tenant"
        return $false
    } catch {
        Write-Warning "Failed to check Microsoft Defender for Endpoint license: $_"
        # Return $true to allow the attempt (Graph rejects the policy if the tenant is truly not licensed)
        return $true
    }
}
