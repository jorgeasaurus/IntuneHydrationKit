function Test-HydrationCloudPkiCertificationAuthorityReady {
    <#
    .SYNOPSIS
        Tests whether a Cloud PKI certification authority is active and has a value for a property
    .PARAMETER CertificationAuthority
        CA object read from Graph.
    .PARAMETER RequiredProperty
        Properties that must have a value, for example certificateDownloadUrl or scepServerUrl.
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$CertificationAuthority,

        [Parameter(Mandatory)]
        [string[]]$RequiredProperty
    )

    if ($null -eq $CertificationAuthority -or [string]::IsNullOrWhiteSpace([string]$CertificationAuthority.id)) {
        return $false
    }

    if ([string]$CertificationAuthority.certificationAuthorityStatus -ne 'active') {
        return $false
    }

    foreach ($property in $RequiredProperty) {
        if ([string]::IsNullOrWhiteSpace([string]$CertificationAuthority.$property)) {
            return $false
        }
    }
    return $true
}
