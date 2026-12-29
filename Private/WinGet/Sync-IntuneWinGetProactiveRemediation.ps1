function Sync-IntuneWinGetProactiveRemediation {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to the caller CommandRuntime when supplied so -WhatIf, -Confirm, and No-to-All match the invoking cmdlet.')]
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(Mandatory)]
        [psobject[]]$Templates,

        [Parameter()]
        [switch]$RemoveExisting,

        [Parameter()]
        [System.Management.Automation.PSCmdlet]$CommandRuntime,

        [Parameter()]
        [bool]$WhatIfEnabled = $false
    )

    $effectiveCmdlet = if ($CommandRuntime) { $CommandRuntime } else { $PSCmdlet }
    $effectiveWhatIf = $WhatIfEnabled -or [bool]$WhatIfPreference

    function Get-ExistingRemediation {
        param(
            [Parameter(Mandatory)]
            [string]$DisplayName
        )

        $escapedDisplayName = $DisplayName.Replace("'", "''")
        $filter = [uri]::EscapeDataString("displayName eq '$escapedDisplayName'")
        $response = Invoke-HydrationGraphRequest -Method GET -Uri "beta/deviceManagement/deviceHealthScripts?`$filter=$filter"
        if ($script:StrictImportPrefix -eq $true) {
            # Ownership does not check the name, so a strict run does not rely on the server filter alone.
            return @($response.value | Where-Object { [string]$_.displayName -ceq $DisplayName })
        }
        return @($response.value)
    }

    function Test-OwnedWinGetRemediation {
        param(
            [Parameter(Mandatory)]
            [psobject]$ExistingRemediation,

            [Parameter(Mandatory)]
            [string]$Scope
        )

        return (Test-HydrationKitObject -Description ([string]$ExistingRemediation.description)) -and
        ([string]$ExistingRemediation.description -like '*Imported from WinGet*') -and
        ([string]$ExistingRemediation.description -like "*WinGetRemediationScope: $Scope*")
    }

    function Remove-OwnedWinGetRemediation {
        param(
            [Parameter(Mandatory)]
            [psobject]$Definition,

            [Parameter(Mandatory)]
            [AllowEmptyCollection()]
            [object[]]$OwnedExisting
        )

        if ($OwnedExisting.Count -eq 0) {
            return $false
        }

        if ($effectiveWhatIf) {
            foreach ($existingRemediation in $OwnedExisting) {
                $results.Add((Add-HydrationDryRunResult -Action 'WouldDelete' -Name $Definition.DisplayName -Id $existingRemediation.id -Type 'WinGetRemediation'))
            }
            return $true
        }

        foreach ($existingRemediation in $OwnedExisting) {
            if (-not $effectiveCmdlet.ShouldProcess($Definition.DisplayName, 'Delete WinGet proactive remediation')) {
                continue
            }

            try {
                Invoke-HydrationGraphRequest -Method DELETE -Uri "beta/deviceManagement/deviceHealthScripts/$($existingRemediation.id)" | Out-Null
                Write-HydrationLog -Message "  Deleted: $($Definition.DisplayName)" -Level Info
                $results.Add((New-HydrationResult -Name $Definition.DisplayName -Id $existingRemediation.id -Type 'WinGetRemediation' -Action 'Deleted' -Status 'Removed'))
            } catch {
                $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                $errorMessage = $errorDetail.Message
                Write-HydrationLog -Message "  Failed: $($Definition.DisplayName) - $errorMessage" -Level Warning
                $results.Add((New-HydrationResult -Name $Definition.DisplayName -Id $existingRemediation.id -Type 'WinGetRemediation' -Action 'Failed' -Status $errorMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode))
            }
        }

        return $true
    }

    $results = [System.Collections.Generic.List[object]]::new()
    $definitions = @(
        Get-WinGetRemediationDefinition -Scope 'system' -TemplateSet $Templates
        Get-WinGetRemediationDefinition -Scope 'user' -TemplateSet $Templates
    )

    try {
        $availability = Get-IntuneProactiveRemediationAvailability
    } catch {
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errorMessage = $errorDetail.Message
        Write-HydrationLog -Message "  Failed: WinGet proactive remediations - $errorMessage" -Level Warning
        return @(
            New-HydrationResult -Name 'WinGet proactive remediations' -Type 'WinGetRemediation' -Action 'Failed' -Status $errorMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
        )
    }

    if (-not $availability.IsAvailable) {
        Write-HydrationLog -Message "  Skipped: WinGet proactive remediations - $($availability.Message)" -Level Warning
        return @(
            New-HydrationResult -Name 'WinGet proactive remediations' -Type 'WinGetRemediation' -Action 'Skipped' -Status $availability.Status
        )
    }

    foreach ($definition in $definitions) {
        $ownedExistingRemediation = $null
        try {
            $existingRemediations = Get-ExistingRemediation -DisplayName $definition.DisplayName
            $ownedExisting = @($existingRemediations | Where-Object { Test-OwnedWinGetRemediation -ExistingRemediation $_ -Scope $definition.Scope })

            if ($definition.PackageIdentifiers.Count -eq 0 -and -not $RemoveExisting) {
                if (Remove-OwnedWinGetRemediation -Definition $definition -OwnedExisting $ownedExisting) {
                    continue
                }

                Write-HydrationLog -Message "  Skipped: $($definition.DisplayName) - no packages for scope." -Level Info
                $results.Add((New-HydrationResult -Name $definition.DisplayName -Type 'WinGetRemediation' -Action 'Skipped' -Status 'No packages'))
                continue
            }

            if ($RemoveExisting) {
                $null = Remove-OwnedWinGetRemediation -Definition $definition -OwnedExisting $ownedExisting
                continue
            }

            $ownedExistingRemediation = $ownedExisting | Select-Object -First 1
            if ($existingRemediations.Count -gt 0 -and -not $ownedExistingRemediation) {
                Write-HydrationLog -Message "  Failed: $($definition.DisplayName) - A remediation with this name already exists but is not owned by Intune Hydration Kit." -Level Warning
                $results.Add((New-HydrationResult -Name $definition.DisplayName -Type 'WinGetRemediation' -Action 'Failed' -Status 'Name collision'))
                continue
            }

            $fingerprint = Get-WinGetRemediationFingerprint -PackageIdentifiers $definition.PackageIdentifiers -Scope $definition.Scope
            if ($ownedExistingRemediation -and [string]$ownedExistingRemediation.description -like "*WinGetPackageFingerprint: $fingerprint*") {
                Write-HydrationLog -Message "  Skipped: $($definition.DisplayName)" -Level Info
                $results.Add((New-HydrationResult -Name $definition.DisplayName -Id $ownedExistingRemediation.id -Type 'WinGetRemediation' -Action 'Skipped' -Status 'Already current'))
                continue
            }

            if ($effectiveWhatIf) {
                $action = if ($ownedExistingRemediation) { 'WouldUpdate' } else { 'WouldCreate' }
                $results.Add((Add-HydrationDryRunResult -Action $action -Name $definition.DisplayName -Id $ownedExistingRemediation.id -Type 'WinGetRemediation'))
                continue
            }

            $operation = if ($ownedExistingRemediation) { 'Update WinGet proactive remediation' } else { 'Create WinGet proactive remediation' }
            if (-not $effectiveCmdlet.ShouldProcess($definition.DisplayName, $operation)) {
                continue
            }

            $body = New-WinGetRemediationBody -Definition $definition -IncludeCreateOnlyProperties (-not $ownedExistingRemediation)
            if ($ownedExistingRemediation) {
                Invoke-HydrationGraphRequest -Method PATCH -Uri "beta/deviceManagement/deviceHealthScripts/$($ownedExistingRemediation.id)" -Body $body | Out-Null
                Write-HydrationLog -Message "  Updated: $($definition.DisplayName)" -Level Info
                $results.Add((New-HydrationResult -Name $definition.DisplayName -Id $ownedExistingRemediation.id -Type 'WinGetRemediation' -Action 'Updated' -Status "Packages=$($definition.PackageIdentifiers.Count)"))
            } else {
                $createdRemediation = Invoke-HydrationGraphRequest -Method POST -Create -Uri 'beta/deviceManagement/deviceHealthScripts' -Body $body
                Write-HydrationLog -Message "  Created: $($definition.DisplayName)" -Level Info
                $results.Add((New-HydrationResult -Name $definition.DisplayName -Id $createdRemediation.id -Type 'WinGetRemediation' -Action 'Created' -Status "Packages=$($definition.PackageIdentifiers.Count)"))
            }
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            $errorMessage = $errorDetail.Message
            Write-HydrationLog -Message "  Failed: $($definition.DisplayName) - $errorMessage" -Level Warning
            $resultParams = @{
                Name       = $definition.DisplayName
                Type       = 'WinGetRemediation'
                Action     = 'Failed'
                Status     = $errorMessage
                HttpStatus = $errorDetail.HttpStatus
                ErrorCode  = $errorDetail.ErrorCode
            }
            if ($ownedExistingRemediation -and $ownedExistingRemediation.id) {
                $resultParams.Id = $ownedExistingRemediation.id
            }
            $results.Add((New-HydrationResult @resultParams))
        }
    }

    return @($results)
}
