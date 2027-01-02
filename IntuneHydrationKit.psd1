@{
    # Module manifest for IntuneHydrationKit

    # Version number of this module
    ModuleVersion     = '1.6.3'

    # ID used to uniquely identify this module
    GUID              = 'f755f41b-d5fc-48db-8b11-62b7ed71b1cd'

    # Author of this module
    Author            = 'Jorgeasaurus'

    # Company or vendor of this module
    CompanyName       = 'Jorgeasaurus'

    # Copyright statement for this module
    Copyright         = '(c) 2026 Jorgeasaurus. All rights reserved.'

    # Description of the functionality provided by this module
    Description       = 'Hydrates Microsoft Intune tenants with best-practice baseline configurations including policies, compliance packs, enrollment profiles, dynamic groups, security baselines, and conditional access starter packs. Use the web app in the browser at https://www.intunehydrationkit.com.'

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
        'Import-IntuneCloudPki',
        'Import-IntuneCompliancePolicy',
        'Import-IntuneConditionalAccessPolicy',
        'Import-IntuneDeviceFilter',
        'Import-IntuneEnrollmentProfile',
        'Import-IntuneMobileApp',
        'Import-IntuneNotificationTemplate',
        'Import-IntuneRemediation',
        'Import-IntuneWindowsUpdatePolicy',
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
            LicenseUri   = 'https://github.com/jorgeasaurus/IntuneHydrationKit/blob/main/LICENSE'

            # Project URI for this module
            ProjectUri   = 'https://intunehydrationkit.com'

            # Icon URI for the module (used in PSGallery)
            IconUri = 'https://raw.githubusercontent.com/jorgeasaurus/IntuneHydrationKit/main/media/IHTLogoClearLight.png'

            # Release notes for this module
            ReleaseNotes = @'

## v1.6.3

- **New templates and baselines**: Added Microsoft 365 Apps and Defender for Endpoint security baselines, Cloud PKI issuing CA and SCEP certificate profiles, Endpoint Privilege Management, Windows remediations starter pack, Windows feature/quality/hotpatch update policies and maintenance windows, Apple DDM software updates, Apple ADE enrollment profiles, OpenIntuneBaseline iOS v1.0 beta and macOS v2.0-beta refresh, macOS custom compliance, Conditional Access compliant device and app protection templates, and second/final compliance warning notifications (#166-#179).
- **Native ARM64 WinGet bootstrap**: WinGet install and uninstall scripts now download native ARM64 App Installer and VC++ runtime on Windows on ARM devices, with x64 fallback (#195).
- **WinGet bootstrap hardening and lock file**: Serializes SYSTEM bootstrap with an exclusive Program Files lock file restricted to SYSTEM and Administrators, validates Microsoft Authenticode signatures on downloaded installers, checks machine WinGet paths before SYSTEM runs winget.exe, and uses exact upgrade detection (#198, #201, #202).
- **Auth, docs, and CI**: Cross-platform browser launcher with exit check (#197), enrollment log and sample fixes (#196), paged Graph and 429 retry tests (#199), PSScriptAnalyzer CI gate, workflow hygiene, and README overlap warnings (#200).

## v1.6.2

- **WinGet scripts**: As SYSTEM, they use a download only when it has a valid signature from Microsoft Corporation, and only one script at a time sets up WinGet. The first setup is much faster (40 seconds instead of 3 minutes 39 seconds on a test VM).
- **WinGet remediations** now find updates for apps with a long package ID. They update on your next import run.
- **WinGet Win32 apps deployed by earlier versions** keep their previous scripts until you delete and re-import them (deleting an app removes its Intune assignments, so capture assignments first).
- **Browser sign-in** ignores requests that are not the sign-in answer, shows the reason when Microsoft refuses the token (`AADSTS` code), and shows the sign-in address when no browser can be opened.
- **Autopilot device preparation**: The policy gets its group also when the same run created the group, and a rerun no longer reports `Failed`. A rerun of `New-IntuneStaticGroup` no longer adds the group owner again.
- **Enrollment lookups** read every page, so an import does not create a duplicate and a delete does not miss a profile. More lookups are tried again after a short Graph error.

## v1.6.1

- An object whose create gets HTTP `503` no longer fails at once. The kit waits, checks the tenant, and sends the create again only when the object is absent.
- After any other `5xx` or a lost response, an object that exists in the tenant is reported as `Created` instead of `Failed`. The create is still never sent again.
- A WinGet app is created again, up to three attempts, when Intune rejects its upload (`commitFileFailed` or `commitFileTimedOut`).

## v1.6.0

### Behavior Changes
- Omitted keys in the `imports` section of settings files now default to `false` instead of `true` (`settings.example.json` still explicitly enables the ten standard workloads).
- `Import-HydrationSettings` now throws on unknown settings keys and suggests the expected spelling for case mismatches.
- Delete mode for Conditional Access policies and notification templates now requires the import prefix (`[IHD] ` by default) to prevent deleting unowned objects.

### Upgrade & Action Required
- WinGet install, uninstall, detection, and remediation scripts now bootstrap WinGet under `%ProgramFiles%\IntuneHydrationKit\WinGet` instead of `%ProgramData%\Microsoft.DesktopAppInstaller`.
- **WinGet remediations** auto-update on your next import run.
- **WinGet Win32 apps deployed by earlier versions** keep their previous scripts until you delete and re-import them (note that deleting an app removes its Intune assignments, so capture assignments first).
- Tenants that previously imported the older Dell-only Windows Custom Compliance policy or CIS baseline policies with literal placeholders should delete and re-import those policies to pick up the updated templates.

### Reliability & Compatibility Fixes
- Interactive browser sign-in now automatically refreshes OAuth tokens on long runs and launches the browser cleanly under `-WhatIf` / `-Confirm`.
- Creating Graph `POST` calls now route through `Invoke-HydrationGraphPost` (retrying only HTTP `429`, avoiding duplicate creates after `503`/`504`) and all importers fail closed when existing objects cannot be listed.
- Restored PowerShell 7.0/7.1 compatibility (removed .NET 5+ `HashData` and `$PSStyle` usage), tightened WinGet registry detection and remediation error handling, deduplicated bundled CIS templates, and fixed `%OrganizationId%` substitution, Autopilot Device Preparation assignment repair, and OData `$filter` URL encoding.

## v1.5.3

- Consolidate Graph error unwrapping, Retry-After parsing, JWT claim decoding, subscribed-SKU service plan lookup, OData annotation cleanup, and baseline context/payload builders into canonical internal helpers.
- Fix strict-prefix case-sensitivity in importer lookups, HashSet pipeline unrolling in `Get-MobileAppTemplateNameSet`, and Win32 Azure Storage upload retry/encoding parity with the WebApp relay.
- Eliminate dead private functions/state and critical PSScriptAnalyzer findings; add `Tests/Architecture.Tests.ps1` and `ExportSync` CI gate.

## v1.5.2

- CIS Group Policy baselines import in sovereign clouds: Import-CISBaseline sends the Graph host of the connected environment (USGov, USGovDoD, China) in definition@odata.bind and presentation@odata.bind. The template files and catalog hashes do not change, and commercial tenants see no change.
- Tests: a template contract test fails if a module or script source contains the removed web app skip text "Unsupported policy type". No module behaviour changed.
- Smoke tests: Get-SmokeSubCode reads the Graph sub code after the "HTTP <status> - " prefix and the module label (tests/smoke only).

'@
        }
    }
}
