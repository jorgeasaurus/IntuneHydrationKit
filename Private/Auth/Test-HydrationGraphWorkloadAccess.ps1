function Test-HydrationGraphWorkloadAccess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Imports,

        [Parameter()]
        [hashtable]$MobileAppConfiguration = @{},

        [Parameter()]
        [string[]]$MobileAppPlatforms = @('All'),

        [Parameter()]
        [string[]]$AppProtectionPlatforms = @('All'),

        [Parameter()]
        [string[]]$BaselinePlatforms = @('All')
    )

    $issues = [System.Collections.Generic.List[string]]::new()
    $probes = Get-HydrationGraphWorkloadAccessProbe `
        -Imports $Imports `
        -MobileAppConfiguration $MobileAppConfiguration `
        -MobileAppPlatforms $MobileAppPlatforms `
        -AppProtectionPlatforms $AppProtectionPlatforms `
        -BaselinePlatforms $BaselinePlatforms

    foreach ($probe in $probes) {
        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $null = Invoke-MgGraphRequest -Method GET -Uri $probe.Uri -ErrorAction Stop
        } catch {
            $issues.Add((Get-HydrationGraphAccessIssue `
                        -ErrorRecord $_ `
                        -Workload $probe.Workload `
                        -Endpoint $probe.Endpoint `
                        -RequiredScope $probe.RequiredScope `
                        -RoleHint $probe.RoleHint))
        }
    }

    return $issues.ToArray()
}
