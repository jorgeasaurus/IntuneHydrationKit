function Get-HydrationLicenseFeatureSpec {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'WindowsDriverUpdate',
            'WindowsAutopatch',
            'DefenderForEndpoint',
            'EndpointPrivilegeManagement',
            'WindowsRemediation',
            'CloudPki'
        )]
        [string]$Feature
    )

    $specs = @{
        WindowsDriverUpdate         = @{
            DisplayName          = 'Windows Driver Update'
            FoundMessagePrefix   = 'Found Windows Driver Update compatible license'
            MissingMessage       = 'No Windows Driver Update compatible license found in tenant'
            ErrorWarningPrefix   = 'Failed to check Windows Driver Update license'
            FailOpen             = $true
            IncludeUnprovisioned = $false
            ReturnDetailed       = $false
            ServicePlans         = @(
                'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE',
                'WIN10_PRO_ENT_SUB', 'WIN10_ENT_A3_GOV', 'WIN10_ENT_A5_GOV', 'WINE5_GCC_COMPAT',
                'WIN10_VDA_E3', 'WIN10_VDA_E5', 'WINDOWS_STORE',
                'SPE_E3', 'SPE_E5', 'SPE_E3_GOV', 'SPE_E5_GOV', 'SPE_E3_RPA1', 'M365_E3', 'M365_E5',
                'M365EDU_A3_FACULTY', 'M365EDU_A3_STUDENT', 'M365EDU_A5_FACULTY', 'M365EDU_A5_STUDENT',
                'SPE_E3_USGOV_GCCHIGH', 'SPE_E5_USGOV_GCCHIGH',
                'SPB', 'SMB_BUSINESS_PREMIUM', 'O365_BUSINESS_PREMIUM',
                'CPC_E_2C_4GB_64GB', 'CPC_E_2C_8GB_128GB', 'CPC_E_4C_16GB_128GB', 'CPC_E_4C_16GB_256GB',
                'CPC_E_8C_32GB_128GB', 'CPC_E_8C_32GB_256GB', 'CPC_E_8C_32GB_512GB',
                'INTUNE_SUITE'
            )
            SkuPartNumbers       = @()
        }
        WindowsAutopatch            = @{
            DisplayName          = 'Windows Autopatch'
            FoundMessagePrefix   = 'Found Windows Autopatch compatible license'
            MissingMessage       = 'No Windows Autopatch compatible license found in tenant'
            ErrorWarningPrefix   = 'Failed to check Windows Autopatch license'
            FailOpen             = $true
            IncludeUnprovisioned = $false
            ReturnDetailed       = $false
            ServicePlans         = @(
                'WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE',
                'WIN10_PRO_ENT_SUB', 'WIN10_ENT_A3_GOV', 'WIN10_ENT_A5_GOV', 'WINE5_GCC_COMPAT', 'WIN10_ENT_F3',
                'WINBIZ', 'SPB', 'SMB_BUSINESS_PREMIUM', 'O365_BUSINESS_PREMIUM',
                'WIN10_VDA_E3', 'WIN10_VDA_E5',
                'SPE_E3', 'SPE_E5', 'SPE_E3_GOV', 'SPE_E5_GOV', 'SPE_E3_RPA1',
                'SPE_E3_USGOV_GCCHIGH', 'SPE_E5_USGOV_GCCHIGH', 'M365_E3', 'M365_E5',
                'SPE_F1', 'M365_F3',
                'M365EDU_A3_FACULTY', 'M365EDU_A3_STUDENT', 'M365EDU_A5_FACULTY', 'M365EDU_A5_STUDENT',
                'CPC_E_2C_4GB_64GB', 'CPC_E_2C_8GB_128GB', 'CPC_E_4C_16GB_128GB', 'CPC_E_4C_16GB_256GB',
                'CPC_E_8C_32GB_128GB', 'CPC_E_8C_32GB_256GB', 'CPC_E_8C_32GB_512GB'
            )
            SkuPartNumbers       = @()
        }
        DefenderForEndpoint         = @{
            DisplayName          = 'Microsoft Defender for Endpoint'
            FoundMessagePrefix   = 'Found Microsoft Defender for Endpoint license'
            MissingMessage       = 'No Microsoft Defender for Endpoint license found in tenant'
            ErrorWarningPrefix   = 'Failed to check Microsoft Defender for Endpoint license'
            FailOpen             = $true
            IncludeUnprovisioned = $false
            ReturnDetailed       = $false
            ServicePlans         = @('WINDEFATP', 'MDE_LITE', 'MDE_SMB')
            SkuPartNumbers       = @()
        }
        EndpointPrivilegeManagement = @{
            DisplayName          = 'Endpoint Privilege Management'
            FoundMessagePrefix   = 'Found Endpoint Privilege Management compatible license'
            MissingMessage       = 'No Endpoint Privilege Management compatible license found in tenant'
            ErrorWarningPrefix   = 'Failed to check Endpoint Privilege Management license'
            FailOpen             = $true
            IncludeUnprovisioned = $true
            ReturnDetailed       = $false
            ServicePlans         = @('Intune-EPM')
            SkuPartNumbers       = @(
                'Microsoft_Intune_Suite', 'SPE_E5', 'SPE_E5_NOPSTNCONF', 'SPE_E5_CALLINGMINUTES',
                'Microsoft_365_E5', 'Microsoft_365_E5_(no_Teams)',
                'Microsoft_365_E5_without_Audio_Conferencing'
            )
        }
        WindowsRemediation          = @{
            DisplayName          = 'Windows Remediations'
            FoundMessagePrefix   = 'Found Windows Remediations compatible license'
            MissingMessage       = 'No Windows Remediations compatible license found in tenant'
            ErrorWarningPrefix   = 'Failed to check Windows Remediations license'
            FailOpen             = $true
            IncludeUnprovisioned = $false
            ReturnDetailed       = $false
            ServicePlans         = @(
                'WIN10_PRO_ENT_SUB', 'WIN10_ENT_E3', 'WIN10_ENT_E5', 'WIN_ENT_E3', 'WIN_ENT_E5',
                'WIN10_ENT_A3_GOV', 'WIN10_ENT_A5_GOV', 'WINE5_GCC_COMPAT',
                'WIN10_EDU_A3', 'WIN10_EDU_A5', 'WIN10_VDA_E3', 'WIN10_VDA_E5',
                'WIN10_ENT_LOC_F1',
                'SPE_E3', 'SPE_E5', 'SPE_F1', 'SPE_E3_GOV', 'SPE_E5_GOV', 'SPE_E3_RPA1',
                'SPE_E3_USGOV_GCCHIGH', 'SPE_E5_USGOV_GCCHIGH', 'M365_E3', 'M365_E5', 'M365_F3',
                'M365EDU_A3_FACULTY', 'M365EDU_A3_STUDENT', 'M365EDU_A5_FACULTY', 'M365EDU_A5_STUDENT'
            )
            SkuPartNumbers       = @()
        }
        CloudPki                    = @{
            DisplayName          = 'Microsoft Cloud PKI'
            FoundMessagePrefix   = 'Found Microsoft Cloud PKI service plan'
            MissingMessage       = 'No Microsoft Cloud PKI service plan found in tenant'
            ErrorWarningPrefix   = 'Could not read tenant service plans for the Cloud PKI license check'
            FailOpen             = $false
            IncludeUnprovisioned = $false
            ReturnDetailed       = $true
            ServicePlans         = @('CLOUD_PKI')
            SkuPartNumbers       = @()
        }
    }

    return $specs[$Feature]
}

function Find-HydrationMatchingLicensePlan {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Plans,

        [Parameter(Mandatory)]
        [hashtable]$Spec
    )

    if ($null -eq $Plans -or $Plans.Count -eq 0) {
        return $null
    }

    $provisionedPlans = if ($Spec.IncludeUnprovisioned) {
        @($Plans | Where-Object { $_.ProvisioningStatus -eq 'Success' })
    } else {
        @($Plans)
    }

    foreach ($plan in $provisionedPlans) {
        if ($plan.ServicePlanName -in $Spec.ServicePlans) {
            return [pscustomobject]@{
                MatchedBy       = 'ServicePlan'
                ServicePlanName = $plan.ServicePlanName
                SkuPartNumber   = $plan.SkuPartNumber
            }
        }
    }

    if (@($Spec.SkuPartNumbers).Count -eq 0) {
        return $null
    }

    # Exclude SKUs that carry a matching service plan in a non-provisioned state (Disabled, PendingActivation, ...)
    $skusWithInactivePlan = @(
        $Plans |
            Where-Object { $_.ServicePlanName -in $Spec.ServicePlans -and $_.ProvisioningStatus -ne 'Success' } |
            ForEach-Object { $_.SkuPartNumber }
    )

    foreach ($plan in $provisionedPlans) {
        if ($plan.SkuPartNumber -in $Spec.SkuPartNumbers -and $plan.SkuPartNumber -notin $skusWithInactivePlan) {
            return [pscustomobject]@{
                MatchedBy       = 'SkuPartNumber'
                ServicePlanName = $null
                SkuPartNumber   = $plan.SkuPartNumber
            }
        }
    }

    return $null
}

function Test-HydrationLicenseEntitlement {
    <#
    .SYNOPSIS
        Evaluates tenant subscribed SKUs against a declarative feature license specification.
    .DESCRIPTION
        Centralized license entitlement checker backing Windows Driver Updates, Windows Autopatch,
        Microsoft Defender for Endpoint, Endpoint Privilege Management, Windows Remediations,
        and Microsoft Cloud PKI (fail-closed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'WindowsDriverUpdate',
            'WindowsAutopatch',
            'DefenderForEndpoint',
            'EndpointPrivilegeManagement',
            'WindowsRemediation',
            'CloudPki'
        )]
        [string]$Feature,

        [Parameter()]
        [AllowEmptyCollection()]
        [object[]]$EnabledPlans
    )

    $spec = Get-HydrationLicenseFeatureSpec -Feature $Feature

    try {
        $plansToCheck = if ($PSBoundParameters.ContainsKey('EnabledPlans')) {
            @($EnabledPlans)
        } else {
            @(Get-HydrationEnabledServicePlan -IncludeUnprovisioned:$spec.IncludeUnprovisioned)
        }
    } catch {
        if ($spec.FailOpen) {
            Write-Warning "$($spec.ErrorWarningPrefix): $_"
            return $true
        }

        Write-Verbose "$($spec.ErrorWarningPrefix): $_"
        return [pscustomobject]@{
            IsLicensed    = $false
            SkuPartNumber = $null
            Error         = (Get-GraphErrorMessage -ErrorRecord $_)
        }
    }

    $match = Find-HydrationMatchingLicensePlan -Plans $plansToCheck -Spec $spec
    if ($null -ne $match) {
        $detail = if ($match.ServicePlanName) {
            "$($match.ServicePlanName) in SKU $($match.SkuPartNumber)"
        } else {
            "SKU $($match.SkuPartNumber)"
        }
        Write-Verbose "$($spec.FoundMessagePrefix): $detail"

        if ($spec.ReturnDetailed) {
            return [pscustomobject]@{ IsLicensed = $true; SkuPartNumber = $match.SkuPartNumber; Error = $null }
        }
        return $true
    }

    Write-Verbose $spec.MissingMessage
    if ($spec.ReturnDetailed) {
        return [pscustomobject]@{ IsLicensed = $false; SkuPartNumber = $null; Error = $null }
    }
    return $false
}

function Test-WindowsDriverUpdateLicense {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (Test-HydrationLicenseEntitlement -Feature 'WindowsDriverUpdate')
}

function Test-WindowsAutopatchLicense {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [object[]]$EnabledPlans
    )

    if ($PSBoundParameters.ContainsKey('EnabledPlans')) {
        return (Test-HydrationLicenseEntitlement -Feature 'WindowsAutopatch' -EnabledPlans $EnabledPlans)
    }

    return (Test-HydrationLicenseEntitlement -Feature 'WindowsAutopatch')
}

function Test-DefenderForEndpointLicense {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (Test-HydrationLicenseEntitlement -Feature 'DefenderForEndpoint')
}

function Test-EndpointPrivilegeManagementLicense {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (Test-HydrationLicenseEntitlement -Feature 'EndpointPrivilegeManagement')
}

function Test-WindowsRemediationLicense {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (Test-HydrationLicenseEntitlement -Feature 'WindowsRemediation')
}

function Test-HydrationCloudPkiLicense {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    return (Test-HydrationLicenseEntitlement -Feature 'CloudPki')
}
