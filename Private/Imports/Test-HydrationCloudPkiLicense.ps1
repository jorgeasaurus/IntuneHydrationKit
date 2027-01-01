function Test-HydrationCloudPkiLicense {
    <#
    .SYNOPSIS
        Checks whether the tenant has an enabled Microsoft Cloud PKI service plan
    .DESCRIPTION
        Microsoft Cloud PKI requires the Cloud PKI add-on or a suite that includes it, such as
        Microsoft 365 E5. Every such SKU carries the CLOUD_PKI service plan, so the check looks
        for that plan in the enabled tenant service plans.

        A certification authority cannot be deleted without revoking it, so the check fails closed:
        when the subscribed SKUs cannot be read, IsLicensed is $false and Error holds the reason.
    .OUTPUTS
        PSCustomObject with IsLicensed (bool), SkuPartNumber and Error.
    .LINK
        https://learn.microsoft.com/en-us/intune/cloud-pki/
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    try {
        $enabledPlans = Get-HydrationEnabledServicePlan
    } catch {
        Write-Verbose "Could not read tenant service plans for the Cloud PKI license check: $_"
        return [pscustomobject]@{ IsLicensed = $false; SkuPartNumber = $null; Error = (Get-GraphErrorMessage -ErrorRecord $_) }
    }

    foreach ($plan in @($enabledPlans)) {
        if ($plan.ServicePlanName -eq 'CLOUD_PKI') {
            Write-Verbose "Found Microsoft Cloud PKI service plan in SKU $($plan.SkuPartNumber)"
            return [pscustomobject]@{ IsLicensed = $true; SkuPartNumber = $plan.SkuPartNumber; Error = $null }
        }
    }

    return [pscustomobject]@{ IsLicensed = $false; SkuPartNumber = $null; Error = $null }
}
