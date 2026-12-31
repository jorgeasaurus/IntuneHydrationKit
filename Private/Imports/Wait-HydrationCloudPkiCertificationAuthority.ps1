function Wait-HydrationCloudPkiCertificationAuthority {
    <#
    .SYNOPSIS
        Waits until a Cloud PKI certification authority is active and exposes the properties its dependents need
    .DESCRIPTION
        A new certification authority may not be active, or may not return its certificate download URL or
        SCEP server URL, right after the create. Reads the CA again after each delay until it is active and
        RequiredProperty has a value. Returns the last CA object read, ready or not, so the caller can report
        its state. Returns the input CA without a read when it is already ready.
    .PARAMETER CertificationAuthority
        CA object returned by the create or the list.
    .PARAMETER RequiredProperty
        Properties the dependents need, for example certificateDownloadUrl or scepServerUrl.
    .PARAMETER DelaySeconds
        Delays before each read.
    .OUTPUTS
        The CA object.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [object]$CertificationAuthority,

        [Parameter(Mandatory)]
        [string[]]$RequiredProperty,

        [Parameter()]
        [int[]]$DelaySeconds = @(5, 10, 15, 30, 60)
    )

    $current = $CertificationAuthority
    foreach ($delay in $DelaySeconds) {
        if (Test-HydrationCloudPkiCertificationAuthorityReady -CertificationAuthority $current -RequiredProperty $RequiredProperty) {
            return $current
        }

        Write-Verbose "Cloud PKI CA '$($current.displayName)' is not ready (status '$($current.certificationAuthorityStatus)'). Reading it again in $delay seconds."
        Start-Sleep -Seconds $delay
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $current = Invoke-MgGraphRequest -Method GET -Uri "beta/deviceManagement/cloudCertificationAuthority/$($CertificationAuthority.id)" -ErrorAction Stop
        } catch {
            Write-Verbose "Could not read Cloud PKI CA '$($CertificationAuthority.id)': $_"
        }
    }

    return $current
}
