function Add-HydrationGroupServicePrincipalOwner {
    <#
    .SYNOPSIS
        Adds a service principal as an owner of a group.
    .DESCRIPTION
        POSTs the owner reference to the group. A 400 "already exist" answer counts as
        done, because an earlier attempt can have added the owner. With -CheckExisting the
        owners of the group are read first and nothing is sent when the service principal
        already owns it; when the owners cannot be read, the owner is added anyway.
        Returns $null when the service principal owns the group, or the error message when
        the owner could not be added.
    .PARAMETER GroupId
        Id of the group.
    .PARAMETER ServicePrincipalId
        Object id of the service principal to add as owner.
    .PARAMETER GraphBaseUri
        Graph endpoint used to build the owner reference.
    .PARAMETER CheckExisting
        Read the owners of the group before adding (used for a group found after a lost create).
    .OUTPUTS
        System.String or $null
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$GroupId,

        [Parameter(Mandatory)]
        [string]$ServicePrincipalId,

        [Parameter(Mandatory)]
        [string]$GraphBaseUri,

        [Parameter()]
        [switch]$CheckExisting
    )

    if ($CheckExisting) {
        try {
            $owners = Invoke-MgGraphRequest -Method GET -Uri "v1.0/groups/$GroupId/owners?`$select=id" -ErrorAction Stop
            if (@($owners.value | Where-Object { $_.id -eq $ServicePrincipalId }).Count -gt 0) {
                return $null
            }
        } catch {
            Write-Verbose "Could not read the owners of group $GroupId; adding the owner: $_"
        }
    }

    try {
        $ownerRef = @{ '@odata.id' = "$GraphBaseUri/v1.0/servicePrincipals/$ServicePrincipalId" }
        Invoke-MgGraphRequest -Method POST -Uri "v1.0/groups/$GroupId/owners/`$ref" -Body $ownerRef -ErrorAction Stop | Out-Null
        return $null
    } catch {
        $rawMessage = "$($_.ErrorDetails.Message) $($_.Exception.Message)"
        if ((Get-GraphStatusCode -ErrorRecord $_) -eq 400 -and $rawMessage -match 'already exist') {
            return $null
        }

        return Get-GraphErrorMessage -ErrorRecord $_
    }
}
