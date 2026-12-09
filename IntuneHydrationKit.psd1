@{
    # Module manifest for IntuneHydrationKit

    # Version number of this module
    ModuleVersion     = '1.5.0'

    # ID used to uniquely identify this module
    GUID              = 'f755f41b-d5fc-48db-8b11-62b7ed71b1cd'

    # Author of this module
    Author            = 'Jorgeasaurus'

    # Company or vendor of this module
    CompanyName       = 'Jorgeasaurus'

    # Copyright statement for this module
    Copyright         = '(c) 2026 Jorgeasaurus. All rights reserved.'

    # Description of the functionality provided by this module
    Description       = 'Hydrates Microsoft Intune tenants with best-practice baseline configurations including policies, compliance packs, enrollment profiles, dynamic groups, security baselines, and conditional access starter packs.'

    # Minimum version of the PowerShell engine required by this module
    PowerShellVersion = '7.0'

    # Root module file
    RootModule        = 'IntuneHydrationKit.psm1'

    # Modules that must be imported into the global environment prior to importing this module
    RequiredModules   = @(
        @{ModuleName = 'Microsoft.Graph.Authentication'; ModuleVersion = '2.0.0' }
    )

    # Functions to export from this module
    FunctionsToExport = @(
        'Connect-IntuneHydration',
        'Get-GraphErrorMessage',
        'Get-ObfuscatedTenantId',
        'Get-OpenIntuneBaseline',
        'Get-ResultSummary',
        'Import-CISBaseline',
        'Import-HydrationSettings',
        'Import-IntuneAppProtectionPolicy',
        'Import-IntuneBaseline',
        'Import-IntuneCompliancePolicy',
        'Import-IntuneConditionalAccessPolicy',
        'Import-IntuneDeviceFilter',
        'Import-IntuneEnrollmentProfile',
        'Import-IntuneMobileApp',
        'Import-IntuneNotificationTemplate',
        'Import-IntuneWinGetApp',
        'Initialize-HydrationLogging',
        'Invoke-IntuneHydration',
        'New-HydrationResult',
        'New-IntuneDynamicGroup',
        'New-IntuneStaticGroup',
        'Repair-IntuneBaselineScopeTag',
        'Test-HydrationKitObject',
        'Test-IntunePrerequisites',
        'Write-HydrationLog'
    )

    # Cmdlets to export from this module
    CmdletsToExport   = @()

    # Variables to export from this module
    VariablesToExport = @()

    # Aliases to export from this module
    AliasesToExport   = @()

    # Private data to pass to the module specified in RootModule
    PrivateData       = @{
        PSData = @{
            # Tags applied to this module for module discovery
            Tags         = @('Intune', 'Microsoft365', 'Graph', 'Baseline', 'Compliance', 'Security', 'Autopilot', 'MDM', 'Endpoint', 'MEM', 'Azure', 'EntraID', 'ConditionalAccess', 'DeviceManagement', 'PSEdition_Core')

            # License URI for this module
            LicenseUri   = 'https://github.com/jorgeasaurus/Intune-Hydration-Kit/blob/main/LICENSE'

            # Project URI for this module
            ProjectUri   = 'https://intunehydrationkit.com'

            # Icon URI for the module (used in PSGallery)
            IconUri = 'https://raw.githubusercontent.com/jorgeasaurus/Intune-Hydration-Kit/main/media/IHTLogoClearLight.png'

            # Release notes for this module
            ReleaseNotes = @'

## v1.5.0

- Add access-token authentication: Connect-IntuneHydration -TenantId -AccessToken and Invoke-IntuneHydration -AccessToken (or authentication.mode "accessToken" in settings). The token's tenant must match the tenant ID, and the token is never logged.
- Add options.importPrefix and -ImportPrefix to replace the [IHD] prefix for a run. With a custom prefix, only objects with that prefix are skipped, changed or deleted.
- Add Templates/catalog.manifest.json with the module version, import keys, Graph scopes, template hashes and the Win32 upload retry policy.
- Results keep HttpStatus, ErrorCode, TemplatePath and ImportKey in Hydration-Summary.json, and WinGet app results add Attempts.
- The Block all agent users Conditional Access template now targets agent users through conditions.agents, because Graph refuses AllAgentIdUsers.
- Delete mode takes an object as the kit's own only when its name matches the template name exactly, so case-only look-alikes are no longer deleted.
- The Autopilot device preparation group gets its service principal owner at creation, owner adds retry on 404, 429 and 5xx, and a group whose owner add fails is reported as Created with a warning.
- Agent Conditional Access policies refused for a missing Agent 365 or Microsoft 365 E7 license, and device filters still used by assignments, are reported as Skipped instead of Failed.
- New-IntuneStaticGroup -RequiresServicePrincipalOwner adds the service principal owner with the same retries (1, 2 and 4 seconds on 404, 429 and 5xx), and a new group whose owner add fails is reported as Created with a warning. Creates that Graph refuses with 1101 (the tenant is not authorized for a private preview feature) or 1342 (the retired AllAgentIdUsers users condition) are reported as Skipped instead of Failed.
- Win32 uploads stop on any Failed or TimedOut state, retry Azure Storage 403 answers on the same URL, then renew the upload or recreate the app (up to 3 attempts). Diagnostics never log the SAS signature.
- Autopilot profiles with a hyphen in the name or description now fail before the request, with the field named.
- Graph batch errors report the inner error message when the outer one is generic.
- A custom-prefix delete also finds the compliance script through the policy that uses it.
- CI and smoke testing: tenant smoke test workflow (manual and weekly), smoke result contract and scripts, and a check that pull requests into main come from dev, hotfix/* or backmerge/*.

'@
        }
    }
}
