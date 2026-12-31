function Test-WindowsAutopatchLicense {
    <#
    .SYNOPSIS
        Checks if the tenant has a license that includes a Windows Autopatch entitlement
    .DESCRIPTION
        Windows feature update profiles and other Windows Autopatch-managed update policies
        require a qualifying Windows Autopatch entitlement:
        - Windows 10/11 Enterprise E3 or E5 (including Microsoft 365 E3/E5 and F3)
        - Windows 10/11 Education A3 or A5 (Microsoft 365 A3/A5)
        - Windows Virtual Desktop Access (VDA) E3 or E5
        - Microsoft 365 Business Premium

        This function inspects active tenant subscribed service plans for a qualifying entitlement.
    .PARAMETER EnabledPlans
        Optional pre-fetched service plans from Get-HydrationEnabledServicePlan.
        When omitted, service plans are queried from Microsoft Graph.
    .EXAMPLE
        Test-WindowsAutopatchLicense
        Returns $true if a qualifying Windows Autopatch license is found, $false otherwise
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [object[]]$EnabledPlans
    )

    # Service plan names that grant Windows Autopatch / WUfB deployment service entitlement
    # Reference: https://learn.microsoft.com/en-us/intune/device-updates/windows/configure-feature-update-policy
    $autopatchServicePlans = @(
        # Windows Update for Business Deployment Service (bundled across Autopatch-eligible SKUs)
        'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE',
        # Windows Enterprise E3/E5/F3
        'WIN10_PRO_ENT_SUB',        # Windows 10/11 Enterprise E3/E5
        'WIN10_ENT_A3_GOV',         # Windows 10/11 Enterprise E3 (Gov)
        'WIN10_ENT_A5_GOV',         # Windows 10/11 Enterprise E5 (Gov)
        'WINE5_GCC_COMPAT',         # Windows E5 GCC
        'WIN10_ENT_F3',             # Windows 10/11 Enterprise F3
        # Windows Business / Microsoft 365 Business Premium
        'WINBIZ',                   # Windows Business
        'SPB',                      # Microsoft 365 Business Premium
        'SMB_BUSINESS_PREMIUM',     # Microsoft 365 Business Premium (alternate)
        'O365_BUSINESS_PREMIUM',    # Microsoft 365 Business Premium (legacy)
        # Windows VDA E3/E5
        'WIN10_VDA_E3',             # Windows Virtual Desktop Access E3
        'WIN10_VDA_E5',             # Windows Virtual Desktop Access E5
        # Microsoft 365 E3/E5
        'SPE_E3',                   # Microsoft 365 E3
        'SPE_E5',                   # Microsoft 365 E5
        'SPE_E3_GOV',               # Microsoft 365 E3 (Gov)
        'SPE_E5_GOV',               # Microsoft 365 E5 (Gov)
        'SPE_E3_RPA1',              # Microsoft 365 E3 variant
        'SPE_E3_USGOV_GCCHIGH',     # Microsoft 365 E3 GCC High
        'SPE_E5_USGOV_GCCHIGH',     # Microsoft 365 E5 GCC High
        'M365_E3',                  # Microsoft 365 E3 (alternate)
        'M365_E5',                  # Microsoft 365 E5 (alternate)
        # Microsoft 365 F3
        'SPE_F1',                   # Microsoft 365 F3 SKU identifier
        'M365_F3',                  # Microsoft 365 F3 (alternate)
        # Microsoft 365 Education A3/A5
        'M365EDU_A3_FACULTY',       # Microsoft 365 A3 for Faculty
        'M365EDU_A3_STUDENT',       # Microsoft 365 A3 for Students
        'M365EDU_A5_FACULTY',       # Microsoft 365 A5 for Faculty
        'M365EDU_A5_STUDENT',       # Microsoft 365 A5 for Students
        # Windows 365 Enterprise (includes Windows Enterprise E3 entitlement)
        'CPC_E_2C_4GB_64GB',
        'CPC_E_2C_8GB_128GB',
        'CPC_E_4C_16GB_128GB',
        'CPC_E_4C_16GB_256GB',
        'CPC_E_8C_32GB_128GB',
        'CPC_E_8C_32GB_256GB',
        'CPC_E_8C_32GB_512GB'
    )

    try {
        $plansToCheck = if ($PSBoundParameters.ContainsKey('EnabledPlans')) {
            @($EnabledPlans)
        } else {
            @(Get-HydrationEnabledServicePlan)
        }

        foreach ($plan in $plansToCheck) {
            if ($plan.ServicePlanName -in $autopatchServicePlans) {
                Write-Verbose "Found Windows Autopatch compatible license: $($plan.ServicePlanName) in SKU $($plan.SkuPartNumber)"
                return $true
            }
        }

        Write-Verbose "No Windows Autopatch compatible license found in tenant"
        return $false
    } catch {
        Write-Warning "Failed to check Windows Autopatch license: $_"
        # Return $true to allow the attempt (Graph will enforce licensing if missing)
        return $true
    }
}
