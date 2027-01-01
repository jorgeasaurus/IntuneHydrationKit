function New-HydrationServicePrincipalOwnerGroup {
    <#
    .SYNOPSIS
        Creates static security groups that require the Intune Provisioning Client service principal as owner.
    .DESCRIPTION
        Ensures the Intune Provisioning Client service principal exists, then creates each group
        sequentially with owners@odata.bind set at creation time (falling back to post-create
        Add-HydrationGroupServicePrincipalOwner if Graph refuses owners@odata.bind or if the
        create response was indeterminate and recovered).
    .PARAMETER GroupDefinitions
        Prefixed static group definitions requiring a service principal owner.
    .PARAMETER Environment
        Microsoft Graph cloud environment name from Get-MgContext.
    .PARAMETER ResultTypeName
        Result type label used in New-HydrationResult (for example, 'StaticGroup').
    .PARAMETER ConfirmCreateServicePrincipal
        Optional scriptblock returning true when creating the Intune Provisioning Client service principal is confirmed.
    .OUTPUTS
        PSCustomObject[]
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [array]$GroupDefinitions,

        [Parameter()]
        [string]$Environment = 'Global',

        [Parameter(Mandatory)]
        [string]$ResultTypeName,

        [Parameter(Mandatory)]
        [scriptblock]$ConfirmCreateServicePrincipal
    )

    function Resolve-ProvisioningServicePrincipalId {
        param([Parameter(Mandatory)][scriptblock]$ConfirmCreate)

        $intuneProvisioningClientAppId = 'f1346770-5b25-470b-88bd-d5744ab7952c'
        try {
            $encodedFilter = [System.Uri]::EscapeDataString("appId eq '$intuneProvisioningClientAppId'")
            $spResponse = Invoke-HydrationGraphRequest -Method GET -Uri "v1.0/servicePrincipals?`$filter=$encodedFilter" -NoRetry -ErrorAction Stop
            $existingSP = $spResponse.value | Select-Object -First 1
            if ($existingSP) {
                Write-Verbose "Found existing Intune Provisioning Client service principal: $($existingSP.id)"
                return [string]$existingSP.id
            }
            if (& $ConfirmCreate) {
                Write-Verbose 'Creating Intune Provisioning Client service principal...'
                $newSP = Invoke-HydrationGraphPost -Uri 'v1.0/servicePrincipals' -Body @{ appId = $intuneProvisioningClientAppId } -ErrorAction Stop
                Write-Verbose "Created service principal: $($newSP.id)"
                return [string]$newSP.id
            }
        } catch {
            Write-Warning "Could not get/create Intune Provisioning Client service principal: $_"
        }
        return $null
    }

    function New-SingleGroupWithOptionalOwner {
        param(
            [Parameter(Mandatory)][object]$GroupDefinition,
            [Parameter()][string]$OwnerODataId
        )

        $groupBody = ConvertTo-HydrationGroupBody -GroupDefinition $GroupDefinition -GroupType 'Static'
        $recovered = $false
        if (-not $OwnerODataId) {
            $created = Invoke-HydrationGraphCreate -Uri 'v1.0/groups' -Body $groupBody -Recovered ([ref]$recovered) -ErrorAction Stop
            return [pscustomobject]@{ GroupId = [string]$created.id; OwnerSetAtCreate = $false; Recovered = $recovered }
        }

        $bodyWithOwner = $groupBody.Clone()
        $bodyWithOwner['owners@odata.bind'] = @($OwnerODataId)
        try {
            $created = Invoke-HydrationGraphCreate -Uri 'v1.0/groups' -Body $bodyWithOwner -Recovered ([ref]$recovered) -ErrorAction Stop
            return [pscustomobject]@{ GroupId = [string]$created.id; OwnerSetAtCreate = (-not $recovered); Recovered = $recovered }
        } catch {
            $createStatus = Get-GraphStatusCode -ErrorRecord $_
            if ($createStatus -ne 400 -and $createStatus -ne 403 -and -not (Test-GraphResourceNotFound -ErrorRecord $_)) { throw }
            Write-Verbose "  Create with owner for '$($GroupDefinition.displayName)' failed ($createStatus). Creating it without the owner and adding the owner afterwards."
            $created = Invoke-HydrationGraphCreate -Uri 'v1.0/groups' -Body $groupBody -Recovered ([ref]$recovered) -ErrorAction Stop
            return [pscustomobject]@{ GroupId = [string]$created.id; OwnerSetAtCreate = $false; Recovered = $recovered }
        }
    }

    function Resolve-PostCreateOwnerResult {
        param(
            [Parameter(Mandatory)][object]$GroupDefinition,
            [Parameter(Mandatory)][string]$GroupId,
            [Parameter()][string]$ServicePrincipalId,
            [Parameter(Mandatory)][string]$GraphBaseUri,
            [Parameter(Mandatory)][bool]$OwnerSetAtCreate,
            [Parameter(Mandatory)][bool]$Recovered
        )

        if (-not $ServicePrincipalId) {
            Write-Verbose "  Created: $($GroupDefinition.displayName) (SP owner unavailable)"
            return New-HydrationResult -Type $ResultTypeName -Name $GroupDefinition.displayName -TemplatePath $GroupDefinition.TemplatePath -Id $GroupId -Action 'Created' -Status 'Created (SP owner not available)'
        }
        if ($OwnerSetAtCreate) {
            Write-Verbose "  Created: $($GroupDefinition.displayName) (with SP owner set at creation)"
            return New-HydrationResult -Type $ResultTypeName -Name $GroupDefinition.displayName -TemplatePath $GroupDefinition.TemplatePath -Id $GroupId -Action 'Created' -Status 'Created with service principal owner'
        }

        $ownerError = Add-HydrationGroupServicePrincipalOwner -GroupId $GroupId -ServicePrincipalId $ServicePrincipalId -GraphBaseUri $GraphBaseUri -CheckExisting:$Recovered
        $status = if ($ownerError) {
            Write-HydrationLog -Message "  Created: $($GroupDefinition.displayName), but the service principal owner was not added - $ownerError" -Level Warning
            "Created, but the service principal owner was not added: $ownerError"
        } elseif ($Recovered) {
            'Created with service principal owner (found after indeterminate creation response)'
        } else {
            'Created with service principal owner'
        }
        Write-Verbose "  Created: $($GroupDefinition.displayName) - $status"
        return New-HydrationResult -Type $ResultTypeName -Name $GroupDefinition.displayName -TemplatePath $GroupDefinition.TemplatePath -Id $GroupId -Action 'Created' -Status $status
    }

    if ($GroupDefinitions.Count -eq 0) { return @() }

    Write-Verbose "Creating $($GroupDefinitions.Count) groups that require service principal owner..."
    $servicePrincipalId = Resolve-ProvisioningServicePrincipalId -ConfirmCreate $ConfirmCreateServicePrincipal
    $graphBaseUri = (Get-HydrationGraphEnvironmentInfo -Environment $Environment).Endpoint
    $ownerODataId = if ($servicePrincipalId) { "$graphBaseUri/v1.0/servicePrincipals/$servicePrincipalId" } else { $null }

    $results = @()
    foreach ($groupDef in $GroupDefinitions) {
        try {
            $createOutcome = New-SingleGroupWithOptionalOwner -GroupDefinition $groupDef -OwnerODataId $ownerODataId
        } catch {
            $statusCode = Get-GraphStatusCode -ErrorRecord $_
            $errorMessage = Get-GraphErrorMessage -ErrorRecord $_
            if ($null -eq $statusCode -or $statusCode -ge 500) { $errorMessage = "Creation indeterminate: $errorMessage" }
            $results += New-HydrationResult -Type $ResultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $statusCode -Action 'Failed' -Status $errorMessage
            Write-Warning "  Failed: $($groupDef.displayName) - $errorMessage"
            continue
        }

        $results += Resolve-PostCreateOwnerResult `
            -GroupDefinition $groupDef `
            -GroupId $createOutcome.GroupId `
            -ServicePrincipalId $servicePrincipalId `
            -GraphBaseUri $graphBaseUri `
            -OwnerSetAtCreate $createOutcome.OwnerSetAtCreate `
            -Recovered $createOutcome.Recovered
    }

    return $results
}
