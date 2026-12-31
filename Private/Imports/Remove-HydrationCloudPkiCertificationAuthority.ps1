function Remove-HydrationCloudPkiCertificationAuthority {
    <#
    .SYNOPSIS
        Deletes the kit's Cloud PKI certification authorities, issuing CAs before root CAs.
    .DESCRIPTION
        A CA is deleted only when its name is a template name and it carries the hydration marker.
        An issuing CA must already be revoked, and a root CA is kept while an issuing CA that was not
        deleted in this call is still anchored to it. The kit never revokes a CA.
    .PARAMETER TenantCas
        The Cloud PKI CAs listed from the tenant.
    .PARAMETER KnownTemplateNames
        The root and issuing CA template names.
    .PARAMETER CaUri
        The cloudCertificationAuthority collection URI.
    .PARAMETER ResultType
        The result type for CA results.
    .PARAMETER CommandRuntime
        The calling cmdlet. Its ShouldProcess decides each delete, so -WhatIf, a declined -Confirm and
        'No to All' all leave the CA in place.
    .PARAMETER WhatIfEnabled
        Reports WouldDelete results when ShouldProcess declines. Otherwise a declined delete is Skipped
        and the CA still counts as present for the root CA anchor check.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'Delegates ShouldProcess to the caller CommandRuntime so -WhatIf, -Confirm, and No-to-All match the invoking cmdlet.')]
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$TenantCas,

        [Parameter(Mandatory)]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames,

        [Parameter(Mandatory)]
        [string]$CaUri,

        [Parameter(Mandatory)]
        [string]$ResultType,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime,

        [Parameter()]
        [bool]$WhatIfEnabled = $false
    )

    $results = @()
    $deletedCaIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $manualSteps = 'Cloud PKI deletes an issuing CA only after it is paused, its leaf certificates are revoked, and the CA is revoked. The kit does not revoke CAs; do it in the Intune admin center (Tenant administration > Cloud PKI), then run the delete again'

    foreach ($caKind in @('issuingCertificationAuthority', 'rootCertificationAuthority')) {
        foreach ($ca in @($TenantCas | Where-Object { $_.cloudCertificationAuthorityType -eq $caKind })) {
            $caName = [string]$ca.displayName
            if ([string]::IsNullOrWhiteSpace($caName)) {
                continue
            }

            $deleteDecision = Resolve-HydrationMarkedDeleteCandidate -Name $caName -Description $ca.description -KnownTemplateNames $KnownTemplateNames -FullObjectUri "$CaUri/$($ca.id)"
            if (-not $deleteDecision.IsMatch) {
                Write-Verbose "Skipping '$caName' - $($deleteDecision.Message)"
                continue
            }

            if ($caKind -eq 'issuingCertificationAuthority' -and $ca.certificationAuthorityStatus -ne 'revoked') {
                Write-HydrationLog -Message "  Skipped: $caName - CA is $($ca.certificationAuthorityStatus), not revoked" -Level Warning
                $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Skipped' -Status "Not deleted: CA status is '$($ca.certificationAuthorityStatus)'. $manualSteps"
                continue
            }

            if ($caKind -eq 'rootCertificationAuthority') {
                $anchored = @($TenantCas | Where-Object {
                        $_.cloudCertificationAuthorityType -ne 'rootCertificationAuthority' -and
                        [string]$_.certificationAuthorityIssuerId -eq [string]$ca.id -and
                        -not $deletedCaIds.Contains([string]$_.id)
                    })
                if ($anchored.Count -gt 0) {
                    Write-HydrationLog -Message "  Skipped: $caName - $($anchored.Count) issuing CA(s) are still anchored to it" -Level Warning
                    $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Skipped' -Status "Not deleted: $($anchored.Count) issuing CA(s) are still anchored to this root CA. A root CA can be deleted only after its issuing CAs. $manualSteps"
                    continue
                }
            }

            if ($CommandRuntime.ShouldProcess($caName, 'Delete Cloud PKI certification authority')) {
                try {
                    if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                        $null = Update-HydrationGraphTokenIfNeeded
                    }
                    $null = Invoke-MgGraphRequest -Method DELETE -Uri "$CaUri/$($ca.id)" -ErrorAction Stop
                    [void]$deletedCaIds.Add([string]$ca.id)
                    Write-HydrationLog -Message "  Deleted: $caName" -Level Info
                    $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Deleted' -Status 'Success'
                } catch {
                    $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                    if (Test-GraphResourceNotFound -ErrorRecord $_) {
                        [void]$deletedCaIds.Add([string]$ca.id)
                        Write-HydrationLog -Message "  Skipped: $caName (already deleted)" -Level Info
                        $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                        continue
                    }
                    Write-HydrationLog -Message "  Failed: $caName - $($errorDetail.Message)" -Level Warning
                    $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Failed' -Status "Delete failed: $($errorDetail.Message)" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                }
            } elseif ($WhatIfEnabled) {
                [void]$deletedCaIds.Add([string]$ca.id)
                Write-HydrationLog -Message "  WouldDelete: $caName" -Level Info
                $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'WouldDelete' -Status 'DryRun'
            } else {
                # A declined -Confirm leaves the CA in place, so a root CA it anchors stays anchored.
                Write-HydrationLog -Message "  Skipped: $caName - delete not confirmed" -Level Info
                $results += New-HydrationResult -Name $caName -Id $ca.id -Type $ResultType -Action 'Skipped' -Status 'Not deleted: delete was not confirmed'
            }
        }
    }

    return $results
}
