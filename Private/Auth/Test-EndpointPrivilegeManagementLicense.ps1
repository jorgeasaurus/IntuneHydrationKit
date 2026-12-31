function Test-EndpointPrivilegeManagementLicense {
    <#
    .SYNOPSIS
        Checks if the tenant has a license that supports Endpoint Privilege Management
    .DESCRIPTION
        Endpoint Privilege Management (EPM) policies require one of the following licenses:
        - Microsoft Intune Endpoint Privilege Management add-on
        - Microsoft Intune Suite
        - Microsoft 365 E5

        The add-on and Intune Suite carry the Intune-EPM service plan. Microsoft 365 E5 SKUs
        are matched by SKU part number, because the published service plan list for E5 does
        not include Intune-EPM.
    .EXAMPLE
        Test-EndpointPrivilegeManagementLicense
        Returns $true if a compatible license is found, $false otherwise
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Reference: https://learn.microsoft.com/entra/identity/users/licensing-service-plan-reference
    $epmServicePlans = @(
        'Intune-EPM'                                  # Intune Endpoint Privilege Management (add-on and Intune Suite)
    )

    $epmSkuPartNumbers = @(
        'Microsoft_Intune_Suite',                     # Microsoft Intune Suite
        'SPE_E5',                                     # Microsoft 365 E5
        'SPE_E5_NOPSTNCONF',                          # Microsoft 365 E5 without Audio Conferencing
        'SPE_E5_CALLINGMINUTES',                      # Microsoft 365 E5 with Calling Minutes
        'Microsoft_365_E5',                           # Microsoft 365 E5 (500 seats min)
        'Microsoft_365_E5_(no_Teams)',                # Microsoft 365 E5 (no Teams)
        'Microsoft_365_E5_without_Audio_Conferencing' # Microsoft 365 E5 without Audio Conferencing (500 seats min)
    )

    try {
        $enabledPlans = Get-HydrationEnabledServicePlan

        foreach ($plan in $enabledPlans) {
            if ($plan.ServicePlanName -in $epmServicePlans -or $plan.SkuPartNumber -in $epmSkuPartNumbers) {
                Write-Verbose "Found Endpoint Privilege Management compatible license: $($plan.ServicePlanName) in SKU $($plan.SkuPartNumber)"
                return $true
            }
        }

        Write-Verbose "No Endpoint Privilege Management compatible license found in tenant"
        return $false
    } catch {
        Write-Warning "Failed to check Endpoint Privilege Management license: $_"
        # Return $true to allow the attempt (will fail with 403 if truly not licensed)
        return $true
    }
}
