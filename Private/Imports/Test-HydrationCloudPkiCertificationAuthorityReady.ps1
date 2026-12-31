function Test-HydrationCloudPkiCertificationAuthorityReady {
    <#
    .SYNOPSIS
        Tests whether a Cloud PKI certification authority is active and has a value for a property
    .PARAMETER CertificationAuthority
        CA object read from Graph.
    .PARAMETER RequiredProperty
        Property that must have a value, for example certificateDownloadUrl or scepServerUrl.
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
        [string]$RequiredProperty
    )

    if ($null -eq $CertificationAuthority -or [string]::IsNullOrWhiteSpace([string]$CertificationAuthority.id)) {
        return $false
    }

    return ([string]$CertificationAuthority.certificationAuthorityStatus -eq 'active') -and
    -not [string]::IsNullOrWhiteSpace([string]$CertificationAuthority.$RequiredProperty)
}
