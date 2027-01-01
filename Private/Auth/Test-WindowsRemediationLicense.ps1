function Test-WindowsRemediationLicense {
    <#
    .SYNOPSIS
        Checks if the tenant has a license that supports Intune Remediations (device health scripts)
    .DESCRIPTION
        Microsoft Intune Remediations require one of the following qualifying licenses:
        - Windows 10/11 Enterprise E3 or E5 (standalone or in Microsoft 365 F3, E3, or E5)
        - Windows 10/11 Education A3 or A5 (standalone or in Microsoft 365 A3 or A5)
        - Windows Virtual Desktop Access (VDA) E3 or E5

        This function checks the tenant's enabled subscribed SKUs for qualifying service plans.
        Standalone Intune Plan 1, Entra ID P1/P2, and Microsoft 365 Business Premium do not
        satisfy the Windows Remediations licensing requirement.
    .EXAMPLE
        Test-WindowsRemediationLicense
        Returns $true if a qualifying license is found, $false otherwise
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Service plan names that grant Windows Enterprise / Education / VDA rights for Intune Remediations.
    # Reference: https://learn.microsoft.com/en-us/intune/intune-service/fundamentals/remediations
    $remediationServicePlans = @(
        # Windows Enterprise E3/E5 (standalone and bundled in M365 F3/E3/E5)
        'WIN10_PRO_ENT_SUB',
        'WIN10_ENT_E3',
        'WIN10_ENT_E5',
        'WIN_ENT_E3',
        'WIN_ENT_E5',
        'WIN10_ENT_A3_GOV',
        'WIN10_ENT_A5_GOV',
        'WINE5_GCC_COMPAT',
        # Windows Education A3/A5
        'WIN10_EDU_A3',
        'WIN10_EDU_A5',
        # Windows Virtual Desktop Access (VDA) E3/E5
        'WIN10_VDA_E3',
        'WIN10_VDA_E5',
        # Microsoft 365 F3 carries Windows Enterprise as the local-only plan
        'WIN10_ENT_LOC_F1',
        # Microsoft 365 E3/E5/F3 (include Windows Enterprise)
        'SPE_E3',
        'SPE_E5',
        'SPE_F1',
        'SPE_E3_GOV',
        'SPE_E5_GOV',
        'SPE_E3_RPA1',
        'SPE_E3_USGOV_GCCHIGH',
        'SPE_E5_USGOV_GCCHIGH',
        'M365_E3',
        'M365_E5',
        'M365_F3',
        # Microsoft 365 Education A3/A5
        'M365EDU_A3_FACULTY',
        'M365EDU_A3_STUDENT',
        'M365EDU_A5_FACULTY',
        'M365EDU_A5_STUDENT'
    )

    try {
        $enabledPlans = Get-HydrationEnabledServicePlan

        foreach ($plan in $enabledPlans) {
            if ($plan.ServicePlanName -in $remediationServicePlans) {
                Write-Verbose "Found Windows Remediations compatible license: $($plan.ServicePlanName) in SKU $($plan.SkuPartNumber)"
                return $true
            }
        }

        Write-Verbose 'No Windows Remediations compatible license found in tenant'
        return $false
    } catch {
        Write-Warning "Failed to check Windows Remediations license: $_"
        # Allow the attempt so the Graph availability probe can report 403/404 if truly unlicensed
        return $true
    }
}
