function New-IntuneStaticGroup {
    <#
    .SYNOPSIS
        Creates a static Azure AD security group for Intune
    .DESCRIPTION
        Creates a static (assigned) security group. If a group with the same name exists, returns the existing group.
        For Autopilot device preparation groups, adds the Intune Provisioning Client as owner.
    .PARAMETER DisplayName
        The display name for the group
    .PARAMETER Description
        Description of the group
    .PARAMETER RequiresServicePrincipalOwner
        If set, adds the Intune Provisioning Client service principal as owner (required for Autopilot device preparation).
        The owner add is retried after a 404, 429 or 5xx answer. When it still fails, a new group is reported as
        Created with a warning, and an existing group as Failed.
    .EXAMPLE
        New-IntuneStaticGroup -DisplayName "Intune - Update Ring Pilot Users" -Description "Users for pilot ring"
    .EXAMPLE
        New-IntuneStaticGroup -DisplayName "Windows Autopilot device preparation" -RequiresServicePrincipalOwner
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DisplayName,

        [Parameter()]
        [string]$Description = "",

        [Parameter()]
        [switch]$RequiresServicePrincipalOwner
    )

    # Intune Provisioning Client app ID (required for Autopilot device preparation)
    $intuneProvisioningClientAppId = "f1346770-5b25-470b-88bd-d5744ab7952c"

    try {
        # If this group requires the service principal owner, ensure it exists first
        $servicePrincipalId = $null
        if ($RequiresServicePrincipalOwner) {
            # The owner reference names the tenant's Graph host. Without a Graph context the service principal
            # lookup below fails and no owner is added, so the Global default only fills that gap.
            $graphEnvironment = (Get-MgContext).Environment
            $graphBaseUri = (Get-HydrationGraphEnvironmentInfo -Environment ($graphEnvironment ? $graphEnvironment : 'Global')).Endpoint

            Write-Verbose "Checking for Intune Provisioning Client service principal..."
            try {
                if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                    $null = Update-HydrationGraphTokenIfNeeded
                }
                $spResponse = Invoke-MgGraphRequest -Method GET -Uri "v1.0/servicePrincipals?`$filter=appId eq '$intuneProvisioningClientAppId'" -ErrorAction Stop
                $existingSP = $spResponse.value | Select-Object -First 1

                if ($existingSP) {
                    $servicePrincipalId = $existingSP.id
                    Write-Verbose "Found existing service principal: $servicePrincipalId"
                } else {
                    # Create the service principal
                    Write-Verbose "Service principal not found, creating..."
                    if ($PSCmdlet.ShouldProcess("Intune Provisioning Client", "Create service principal")) {
                        $newSP = Invoke-HydrationGraphPost -Uri "v1.0/servicePrincipals" -Body @{ appId = $intuneProvisioningClientAppId } -ErrorAction Stop
                        $servicePrincipalId = $newSP.id
                        Write-Verbose "Created service principal: $servicePrincipalId"
                    }
                }
            } catch {
                $spError = $_.Exception.Message
                Write-HydrationLog -Message "  Warning: Could not get/create service principal: $spError" -Level Warning
                # Continue without the service principal - group can still be created
            }
        }

        # Check if group already exists — look for both prefixed and unprefixed names (backward compat);
        # strict prefix mode looks for the prefixed name only
        $finalDisplayName = "$($script:ImportPrefix)$DisplayName"
        $safeFinalName = $finalDisplayName -replace "'", "''"
        $safeOrigName = $DisplayName -replace "'", "''"
        $nameFilter = "displayName eq '$safeFinalName'"
        if ($script:StrictImportPrefix -ne $true) {
            $nameFilter += " or displayName eq '$safeOrigName'"
        }
        $encodedFilter = [System.Uri]::EscapeDataString($nameFilter)
        $allMatches = Get-GraphPagedResults -Uri "v1.0/groups?`$select=id,displayName,description&`$filter=$encodedFilter"
        if ($script:StrictImportPrefix -eq $true) {
            # Graph matches names without case; a strict run owns only the exact prefixed name.
            $allMatches = @($allMatches | Where-Object { $_.displayName -ceq $finalDisplayName })
        }

        # Prefer prefixed+tagged match, then any tagged match, then exact prefixed name (to avoid duplicates)
        $existingGroup = $null
        if ($allMatches) {
            foreach ($match in $allMatches) {
                $isTagged = Test-HydrationKitObject -Description $match.description -ObjectName $match.displayName
                if ($match.displayName -eq $finalDisplayName -and $isTagged) {
                    $existingGroup = $match
                    break
                }
                if ($isTagged -and -not $existingGroup) {
                    $existingGroup = $match
                }
            }
            # Fallback: if no tagged match, still skip exact prefixed name to avoid duplicates
            if (-not $existingGroup) {
                $existingGroup = $allMatches | Where-Object { $_.displayName -eq $finalDisplayName } | Select-Object -First 1
            }
        }

        if ($existingGroup) {
            # If service principal owner is required, ensure it's an owner
            if ($RequiresServicePrincipalOwner -and $servicePrincipalId) {
                if ($PSCmdlet.ShouldProcess($DisplayName, "Ensure Intune Provisioning Client is owner")) {
                    # Read the owners first: the helper returns $null both when it adds the owner and when the
                    # owner is already there, and only the read tells the two apart.
                    try {
                        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                            $null = Update-HydrationGraphTokenIfNeeded
                        }
                        # Graph v1.0 does not list service principals as group owners; beta does.
                        $owners = Invoke-MgGraphRequest -Method GET -Uri "beta/groups/$($existingGroup.id)/owners?`$select=id" -ErrorAction Stop
                        if (@($owners.value | Where-Object { $_.id -eq $servicePrincipalId }).Count -gt 0) {
                            Write-Verbose "Service principal is already an owner of $DisplayName"
                            return New-HydrationResult -Name $existingGroup.displayName -Id $existingGroup.id -Type 'StaticGroup' -Action 'Skipped' -Status 'Group already exists with correct owner'
                        }
                    } catch {
                        Write-Verbose "Could not read the owners of $DisplayName; adding the owner: $_"
                    }

                    $ownerError = Add-HydrationGroupServicePrincipalOwner -GroupId $existingGroup.id -ServicePrincipalId $servicePrincipalId -GraphBaseUri $graphBaseUri
                    if ($ownerError) {
                        Write-HydrationLog -Message "  Failed: $DisplayName - $ownerError" -Level Warning
                        return New-HydrationResult -Name $DisplayName -Type 'StaticGroup' -Action 'Failed' -Status $ownerError
                    }
                    return New-HydrationResult -Name $existingGroup.displayName -Id $existingGroup.id -Type 'StaticGroup' -Action 'Updated' -Status 'Added service principal owner'
                }
            }
            return New-HydrationResult -Name $existingGroup.displayName -Id $existingGroup.id -Type 'StaticGroup' -Action 'Skipped' -Status 'Group already exists'
        }

        # Create new static group
        if ($PSCmdlet.ShouldProcess($finalDisplayName, "Create static group")) {
            $fullDescription = New-HydrationDescription -ExistingText $Description

            $groupBody = @{
                displayName     = $finalDisplayName
                description     = $fullDescription
                mailEnabled     = $false
                mailNickname    = New-HydrationGroupMailNickname -DisplayName $DisplayName
                securityEnabled = $true
            }

            Write-Verbose "Creating group with body: $($groupBody | ConvertTo-Json -Compress)"
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $newGroup = Invoke-HydrationGraphCreate -Uri "v1.0/groups" -Body $groupBody -ErrorAction Stop

            # Add service principal as owner if required
            if ($RequiresServicePrincipalOwner -and $servicePrincipalId) {
                # The group exists from here on, so a failed owner add never makes the result Failed.
                $ownerError = Add-HydrationGroupServicePrincipalOwner -GroupId $newGroup.id -ServicePrincipalId $servicePrincipalId -GraphBaseUri $graphBaseUri
                if ($ownerError) {
                    Write-HydrationLog -Message "  Created: $($newGroup.displayName), but the service principal owner was not added - $ownerError" -Level Warning
                    return New-HydrationResult -Name $newGroup.displayName -Id $newGroup.id -Type 'StaticGroup' -Action 'Created' -Status "Created, but the service principal owner was not added: $ownerError"
                }
                return New-HydrationResult -Name $newGroup.displayName -Id $newGroup.id -Type 'StaticGroup' -Action 'Created' -Status 'Created with service principal owner'
            }

            return New-HydrationResult -Name $newGroup.displayName -Id $newGroup.id -Type 'StaticGroup' -Action 'Created' -Status 'New group created'
        } else {
            return New-HydrationResult -Name $DisplayName -Type 'StaticGroup' -Action 'WouldCreate' -Status 'DryRun'
        }
    } catch {
        $errMessage = Get-GraphErrorMessage -ErrorRecord $_
        Write-HydrationLog -Message "  Failed: $DisplayName - $errMessage" -Level Warning
        return New-HydrationResult -Name $DisplayName -Type 'StaticGroup' -Action 'Failed' -Status $errMessage
    }
}
