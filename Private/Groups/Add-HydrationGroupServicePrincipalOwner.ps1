function Add-HydrationGroupServicePrincipalOwner {
    <#
    .SYNOPSIS
        Adds a service principal as an owner of a group.
    .DESCRIPTION
        POSTs the owner reference to the group. A 400 "already exist" answer counts as
        done, because an earlier attempt can have added the owner. Graph can answer 404 for a
        group it created a moment ago, so 404, 429 and 5xx are retried after each delay in
        -RetryDelaySeconds; any other error stops at once. With -CheckExisting the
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
    .PARAMETER RetryDelaySeconds
        Seconds to wait before each retry of the owner add. Defaults to 1, 2 and 4.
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
        [switch]$CheckExisting,

        [Parameter()]
        [int[]]$RetryDelaySeconds = @(1, 2, 4)
    )

    if ($CheckExisting) {
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            # Graph v1.0 does not list service principals as group owners; beta does.
            $owners = Invoke-MgGraphRequest -Method GET -Uri "beta/groups/$GroupId/owners?`$select=id" -ErrorAction Stop
            if (@($owners.value | Where-Object { $_.id -eq $ServicePrincipalId }).Count -gt 0) {
                return $null
            }
        } catch {
            Write-Verbose "Could not read the owners of group $GroupId; adding the owner: $_"
        }
    }

    $ownerRef = @{ '@odata.id' = "$GraphBaseUri/v1.0/servicePrincipals/$ServicePrincipalId" }
    $ownerError = $null
    foreach ($delaySeconds in @(0) + $RetryDelaySeconds) {
        if ($delaySeconds -gt 0) {
            Write-Verbose "Owner add for group $GroupId failed. Retrying in $delaySeconds second(s)."
            Start-Sleep -Seconds $delaySeconds
        }
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            Invoke-MgGraphRequest -Method POST -Uri "v1.0/groups/$GroupId/owners/`$ref" -Body $ownerRef -ErrorAction Stop | Out-Null
            return $null
        } catch {
            $ownerError = $_
            $ownerStatus = Get-GraphStatusCode -ErrorRecord $_
            $rawMessage = "$($_.ErrorDetails.Message) $($_.Exception.Message)"
            if ($ownerStatus -eq 400 -and $rawMessage -match 'already exist') {
                return $null
            }
            if (-not (Test-GraphResourceNotFound -ErrorRecord $_) -and $ownerStatus -ne 429 -and -not ($ownerStatus -ge 500 -and $ownerStatus -lt 600)) {
                break
            }
        }
    }

    return Get-GraphErrorMessage -ErrorRecord $ownerError
}
