# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- **OpenIntuneBaseline parity check overlays every pinned beta**: The weekly workflow reads pinned beta branches from `Templates/OpenIntuneBaseline/releases.json` and overlays those platform folders, including iOS `ios-v1.0-beta`, instead of comparing iOS templates against `main`.

## [1.6.3] - 2027-01-01

### Security

- **WinGet bootstrap lock file and path checks**: Replaced the named global mutex with an exclusive Program Files lock file restricted to SYSTEM and Administrators, and verify Program Files, hydration, and WinGet paths before SYSTEM executes machine winget.exe (#198, #201, #202).
- **Cloud PKI CA certificate retrieval**: Trusted certificate profiles now reject plain HTTP downloads, follow HTTPS redirects one hop at a time so an HTTP hop is never requested, and accept a downloaded or data-URI certificate only when its SHA-1 thumbprint matches the `thumbprint` Graph returned for the CA.

### Fixed

- **Windows remediations license check recognizes Microsoft 365 F3**: `Test-WindowsRemediationLicense` now matches the `WIN10_ENT_LOC_F1` service plan that Microsoft 365 F3 carries, so an F3 tenant no longer skips the remediations import.
- **Cloud PKI existing-object lookups**: `Import-IntuneCloudPki` assigns `Get-GraphPagedResults` directly and filters the assigned list, so existing CAs and certificate profiles are matched instead of treated as one nested array.
- **OpenIntuneBaseline beta manifest restore**: The weekly parity check always restores the kit-local `PolicyManifest.json` for a pinned beta whose branch does not ship one, even when `main` already copied a manifest into that folder.
- **Native ARM64 WinGet bootstrap**: WinGet install and uninstall scripts select native ARM64 App Installer and VC++ runtime on Windows on ARM with x64 fallback (#195).
- **Cross-platform browser sign-in launcher**: Interactive sign-in uses the platform opener with a 2-second exit check (#197).
- **Enrollment logging, docs, and test coverage**: Updated enrollment logs, WinGet sample scripts, README counts, and added paged Graph and 429 retry tests (#196, #199).

### Added

- **Microsoft security baselines for Microsoft 365 Apps and Defender for Endpoint**: A new `securityBaselines` import (`-SecurityBaselines`) bundles 2 settings catalog policies in `Templates/SecurityBaselines/`: the Microsoft 365 Apps for Enterprise Security Baseline (Version 2512, 134 settings) and the Microsoft Defender for Endpoint Security Baseline (Version 24H1, 65 settings). They are imported with `Import-IntuneBaseline -TemplateSetName SecurityBaselines`, use the Microsoft default values, and keep their baseline template reference. The Defender for Endpoint baseline is skipped with a `Missing Microsoft Defender for Endpoint license` result when the tenant has no Defender for Endpoint Plan 1, Plan 2, or Defender for Business service plan. `scripts/ConvertFrom-SecurityBaselineTemplate.ps1` rebuilds the templates from a baseline template definition (#173).
- **Cloud PKI issuing CA and SCEP certificate profiles**: A new `cloudPki` import (`-CloudPki`, `Import-IntuneCloudPki`) bundles 14 templates in `Templates/Certificates/`: a Microsoft Cloud PKI root CA and issuing CA (`CloudPKI/`), and trusted root certificate, trusted issuing CA certificate, and SCEP user certificate profiles for Windows, macOS, iOS/iPadOS, and Android Enterprise fully managed. Objects are created in dependency order through `beta/deviceManagement/cloudCertificationAuthority` and `beta/deviceManagement/deviceConfigurations`; the issuing CA ID, CA certificates, SCEP server URL, and trusted certificate link are resolved at runtime, profiles are created unassigned, and only CAs that carry the hydration marker are reused. Requests the `DeviceManagementCloudCA.ReadWrite.All` Graph scope to list and read the CAs. Creates require the `CLOUD_PKI` service plan and are skipped with a clear message when it is missing. Deletes remove SCEP profiles, then trusted certificate profiles, then revoked kit CAs; active CAs are skipped with manual revoke steps, because the kit never revokes a CA (#179).
- **Apple ADE enrollment profile templates (iOS/iPadOS and macOS)**: Added `Templates/Enrollment/iOS-ADE-Enrollment-Profile.json` (`#microsoft.graph.depIOSEnrollmentProfile`) and `Templates/Enrollment/macOS-ADE-Enrollment-Profile.json` (`#microsoft.graph.depMacOSEnrollmentProfile`) using Setup Assistant with modern authentication (`configurationWebUrl: true`), supervised mode, and locked enrollment. `Import-IntuneEnrollmentProfile` and `Import-HydrationDepEnrollmentProfile` now support `-Platform iOS` alongside `Windows` and `macOS`, resolve the Apple Business Manager enrollment token at runtime via `beta/deviceManagement/depOnboardingSettings`, and skip with `No DEP token configured` when no token exists (#175).
- **Windows remediations starter pack**: Added a new `remediations` import (`-Remediations`, `Import-IntuneRemediation`) with 2 unassigned Windows device health script packages under `Templates/Remediations/` (`Windows - Disk Cleanup` and `Windows - Time Synchronization`), each bundling its policy JSON with PowerShell 5.1-compatible `detect.ps1` and `remediate.ps1` scripts. Skips cleanly with a clear message when the tenant lacks a qualifying Windows Enterprise E3/E5, Education A3/A5, or VDA license or when `deviceHealthScripts` is unavailable (#172).
- **Endpoint Privilege Management policies**: A new `endpointPrivilegeManagement` import (`-EndpointPrivilegeManagement`) bundles 2 Windows settings catalog policies in `Templates/EndpointPrivilegeManagement/`, imported with `Import-IntuneBaseline -TemplateSetName EndpointPrivilegeManagement`. The elevation settings policy turns on EPM and denies every elevation request that matches no rule, so no file is elevated by default. The elevation rules policy elevates one file after user confirmation with a business justification and Windows authentication; it keeps `REPLACE_FILE_NAME` and `REPLACE_FILE_SHA256_HASH` placeholders, so the kit skips it as `Requires customization` until you fill them in. Both are created unassigned. When the tenant has no Endpoint Privilege Management add-on, Microsoft Intune Suite, or Microsoft 365 E5 license, `Import-IntuneBaseline` skips EPM templates with a `Missing Endpoint Privilege Management license` status (#178).
- **Conditional Access compliant device and app protection templates**: Added `Require compliant device` and `Require app protection policy` to `Templates/ConditionalAccess/` (both imported in `disabled` state; `Require app protection policy` targets iOS and Android with `compliantApplication` since Microsoft retired `approvedApplication` to read-only on June 30, 2026) (#167).
- **Apple software update policies (DDM)**: A new `appleUpdates` import (`-AppleUpdates`) bundles 4 settings catalog policies in `Templates/AppleUpdates/`. They are imported with `Import-IntuneBaseline -TemplateSetName AppleUpdates` and use declarative device management, because Apple retired the MDM software update commands with OS 27. For macOS and iOS/iPadOS there is one policy that enforces the latest version 7 days after release at 02:00 device time, and one that enforces a targeted version by a deadline. The targeted-version policies keep `REPLACE_TARGET_OS_VERSION` and `REPLACE_TARGET_LOCAL_DATETIME` placeholders, so the kit skips them as `Requires customization` until you fill them in (#166).
- **`-Platform iOS` covers an `IOS` template folder**: `Import-IntuneBaseline` creates and deletes templates under an `IOS/` folder, next to `BYOD/` (#166).
- **`Import-IntuneBaseline` skips templates with unfilled placeholders**: Templates in `IntuneManagement` folders now get the same check as `Import-CISBaseline`. They are reported as `Requires customization` and are not sent to Graph (#166).
- **Apple update results have their own type**: Results from the `AppleUpdates` set use the type `AppleUpdates/<OS>/IntuneManagement`, and `AppleUpdatesPolicy` for created and deleted policies, so reports keep them apart from OpenIntuneBaseline (#166).
- **Windows update maintenance windows**: A new `maintenanceWindows` import (`-MaintenanceWindows`) bundles 2 settings catalog policies in `Templates/MaintenanceWindows/` on the Intune `Maintenance windows` template. They are imported with `Import-IntuneBaseline -TemplateSetName MaintenanceWindows`. One lets updates download at any time but starts installs and update restarts only on Sundays from 23:00 for 4 hours; the other starts all update actions only on the fourth Saturday of each month from 22:00 for 6 hours. Both cover quality, feature, hotpatch, driver, and firmware updates. Devices need Windows 11, version 24H2 with KB5077181 (build 26100.7840) or later. Results use the type `MaintenanceWindows/WINDOWS/IntuneManagement` and `MaintenanceWindowsPolicy` (#176).
- **Compliance notification templates for second and final warnings**: Added `Templates/Notifications/Second-Warning.json` (`Second Alert`) and `Templates/Notifications/Final-Warning.json` (`Final Alert`) alongside `First-Warning.json` (`First Alert`), and documented how to attach them to compliance policy scheduled actions (#177).
- **Windows feature update policies**: Added bundled Windows 11 25H2 and 26H2 feature update templates under `Templates/WindowsUpdates/` (`Windows-Feature-Update-25H2.json` and `Windows-Feature-Update-26H2.json`), the `Import-IntuneWindowsUpdatePolicy` importer, `windowsUpdates` workload registration, `-WindowsUpdates` parameter support, and Windows Autopatch entitlement checks that skip with a clear message when the required license is missing (#168).
- **OpenIntuneBaseline iOS v1.0 beta templates**: Bundled the 9 OpenIntuneBaseline iOS v1.0 beta policies (compliance, Enterprise SSO, device security restrictions, and DDM software updates) under `Templates/OpenIntuneBaseline/IOS/`, pinned to upstream commit `1cca2509f5d50ae9fcaa651c0aaf27dd82b827cb` on `ios-v1.0-beta` with `IOS/PolicyManifest.json` and upstream GPL-3.0 license (`IOS/LICENSE.txt`) (#170).
- **Windows quality update policies**: Added a standard policy and a hotpatch policy to `Templates/WindowsUpdates/` (`Windows-Quality-Update-Standard.json` and `Windows-Quality-Update-Hotpatch.json`). `Import-IntuneWindowsUpdatePolicy` routes them by `@odata.type` and imports them unassigned to `beta/deviceManagement/windowsQualityUpdatePolicies` by `Import-IntuneWindowsUpdatePolicy` (`-WindowsUpdates`, settings key `windowsUpdates`). The policies need a Windows license with the Windows Autopatch entitlement and are skipped without one. Hotpatch also needs Windows 11 Enterprise 24H2 or later with virtualization-based security (VBS) running (#169).
- **macOS custom compliance template**: Added `Templates/Compliance/macOS-Custom-Compliance.json` with a Bash discovery script (`platform: "macOS"`) checking FileVault, Application Firewall, Gatekeeper, and System Integrity Protection, and updated `Import-IntuneCompliancePolicy` to forward `platform` (and optional `runIntervalInMinutes`) when creating custom compliance scripts and policies (#174).

### Changed

- **CI fails on PSScriptAnalyzer warnings except existing plural function names**: `IntuneHydrationKit.build.ps1` now fails Analyze on warnings as well as errors. Remaining `PSUseSingularNouns` findings stay allowlisted because renaming functions such as `Import-HydrationSettings` and `Test-IntunePrerequisites` is a breaking change. `GetReleaseNotes` writes multiline notes to `GITHUB_OUTPUT` with a unique heredoc delimiter. The CI workflow grants `contents: write` only to the release job and reads the tag name and module version from environment variables (#157).
- **README assignment warnings match the bundled templates**: The Defender for Endpoint baseline overlap list now names only OpenIntuneBaseline policies whose setting definition IDs overlap that baseline, and it tells admins to compare overlapping values because Intune reports a conflict when the same setting has different values. The Enrollment Status Page note no longer tells admins to set `SkipUserStatusPage` on the ESP; it tells them to exclude userless devices or deploy the DMClient CSP custom OMA-URI.
- **OpenIntuneBaseline macOS moves to v2.0-beta**: The bundled macOS templates now match upstream commit `2825a66e6936db8689596bd90596654d381ebe8c` on the `macos-v2.0-beta` branch: 16 settings catalog policies and 3 compliance policies. `releases.json` records that commit, and the weekly parity check compares the macOS folder against that branch instead of `main` (#171).
  - The 3 compliance policies keep their v1.0 names and content. The files are now UTF-8, as upstream ships them.
  - The v2.0 update policy uses DDM software update settings (`ddm-latestsoftwareupdate`, `softwareupdate`) in place of the retired `com.apple.softwareupdate` MDM payload. It sets the same `ddm-latestsoftwareupdate` setting as the macOS Apple Software Updates policies (#166), so assign only one of them to a device.
  - Settings catalog names changed, so this version neither updates nor deletes the v1.0 policies. To remove them, run `-Delete -OpenIntuneBaseline -Platform macOS` with module version 1.6.2 or earlier before you upgrade, or delete them by hand.
  - Name map, from `MacOS - OIB - <v1.0 name> - v1.0` to `MacOS - OIB - SC - <v2.0 name> - v2.0`:
    - `Authentication - D - Platform SSO`, `Defender Antivirus - D - MDE Configuration`, `Device Security - D - Restrictions`, `Disk Encryption - D - FileVault`, `Microsoft Edge - D - Security`, `Microsoft Edge - U - Extensions`, `Microsoft Edge - U - Profiles, Sign-In and Sync`, `Microsoft Edge - U - Updates`, `Microsoft Office - D - Office Configuration`, `Microsoft OneDrive - U - Known Folder Move`, and `Updates - D - Update Configuration` keep the same name after the `SC - ` prefix.
    - `Firewall - D - Gatekeeper` is split into `Device Security - D - Firewall` and `Device Security - D - Gatekeeper`.
    - New in v2.0: `Device Security - D - Screensaver`, `Device Security - Passcode`, and `Microsoft Edge - U - User Experience`.
    - No v2.0 policy: `Defender Antivirus - D - Antivirus Configuration`, `Device Security - D - Accounts and Login`, `Microsoft AutoUpdate - D - MAU Configuration`, `Microsoft Edge - D - Password Management`, and `Microsoft OneDrive - D - Service and Access`.

## [1.6.2] - 2026-12-29

### Security

- **The WinGet bootstrap checks Microsoft signatures**: As SYSTEM, the WinGet scripts download the VC++ runtime and App Installer. They now use a file only when it has a valid signature from Microsoft Corporation (#157).

### Fixed

- **Two WinGet scripts no longer bootstrap at the same time**: Scripts that ran together could delete each other's files. The second one now waits up to 10 minutes and uses the WinGet that the first one installed. The downloaded files are also removed at the end (#157).
- **The WinGet download shows no progress bar**: In Windows PowerShell 5.1, the progress bar can slow a large download. The WinGet scripts now turn it off for their downloads.
- **WinGet updates are found for apps with a long package ID**: WinGet can cut a long ID in its table, and the remediation then missed the update. It now asks WinGet for that one package (#157).
- **Browser sign-in survives other requests**: The kit took the first request to its local address as the sign-in answer, so a request such as `/favicon.ico` could end the sign-in. It now waits for the real answer. The page also says that sign-in worked only after the kit has its token (#157).
- **Sign-in errors give the reason**: When Microsoft refuses the token request, the error now includes the `AADSTS` code and text, not only `400 (Bad Request)` (#157).
- **Browser sign-in without a browser**: When the kit cannot open a browser, for example on Linux without `xdg-open`, it shows the sign-in address instead of stopping. `Ctrl+C` now also stops the wait (#157).
- **Enrollment imports read every page**: Autopilot, Enrollment Status Page, device preparation and Apple enrollment lookups read only the first page, so an import could create a duplicate and a delete could miss a profile (#157).
- **Device preparation reruns no longer fail**: The check of the group on an existing policy used a Graph method that Graph refuses, so every rerun reported `Failed`. The kit now reads the group correctly and assigns it again when it is missing (#159).
- **A new device preparation group is assigned**: Intune can answer `securityGroupNotFound` for a group that the same run created, and the policy then stayed without its group. The kit now tries again for up to 2 minutes.
- **The device preparation group is skipped when nothing is missing**: `New-IntuneStaticGroup` read the group owners from Graph v1.0, which does not list service principals. Every rerun added the owner again and reported `Updated`. The kit now reads the owners from beta.
- **Lookups are tried again after a short Graph error**: This now covers enrollment profiles, mobile apps, device filters, compliance policies and app protection policies (#157).
- **Existing WinGet apps and remediations**: Remediations update on the next import. WinGet apps keep their old scripts until you delete them and import them again.

## [1.6.1] - 2026-12-29

### Fixed

- **A create that gets HTTP 503 is checked and sent again**: A single `503` made an item `Failed`. The kit now waits, looks for the object in the tenant, and sends the create again only when the object is absent, up to the normal retry limit. This covers batch creates, groups, and single creates such as WinGet apps and enrollment profiles. After any other `5xx` or a lost response the create is still never sent again, but an object that exists is now reported as `Created` (for example `Created (confirmed after HTTP 500)`) instead of `Failed`. The web app uses the same rule.
- **Right reason when a create without a name fails**: The error said that the tenant could not be read. It now says that the object has no name to look for. The web app uses the same text.
- **A lost group create no longer reports `Skipped`**: A group found after a `5xx` or a lost response is now `Created`, because this run made it.
- **A WinGet app is retried when Intune rejects its upload**: When Intune ended an upload with `commitFileFailed` or `commitFileTimedOut`, the app failed after one attempt. The import now removes the app and creates it again, up to three attempts, as it does for other upload failures.

## [1.6.0] - 2026-12-28

### Changed

- **Omitted `imports` keys default to `false`**: In `settings.schema.json`, workloads omitted from the `imports` section now default to `false` instead of `true`. Previously, a minimal settings file such as `{"imports": {"mobileApps": true}}` implicitly enabled ten workloads (including in delete mode). `settings.example.json` continues to explicitly enable the ten standard workloads.
- **Unknown settings keys are rejected**: `Import-HydrationSettings` now throws on a key that is not in `settings.schema.json`, and suggests the right spelling when only the case differs. Before, `"DryRun": true` or a misspelled import key was ignored and the schema default applied, so a planned dry run ran live. `$schema` and the retired top-level `openIntuneBaseline` section are still accepted.

### Fixed

- **A lost response no longer creates a duplicate object**: The Microsoft Graph SDK resent `POST` requests after HTTP `503` and `504`, even where the kit itself did not. Creates now go through `Invoke-HydrationGraphPost`, which turns the SDK resend off for the call and retries only HTTP `429`.
- **`-Confirm` now asks before groups are created or deleted**: `Invoke-GroupBatchImport` honored `-WhatIf` but never prompted for `-Confirm`.
- **Baseline imports need the tenant ID as a GUID to fill in `%OrganizationId%`**: With a tenant domain in `-TenantId`, the domain went into OneDrive and Teams settings that need the GUID. `Import-IntuneBaseline` and `Import-CISBaseline` now skip those templates with a message.
- **Two CIS templates no longer carry another tenant's values**: `Baseline - Universal Print Provisioning` and `Baseline - iOS - Lock Screen Message` now hold `<YOUR...>` placeholders, so they are skipped until you customize them. Before, they imported a foreign printer and a sample lock screen message.
- **Placeholder check no longer flags real values**: Text such as `YOUR DEVICE IS MANAGED`, `YOUR ORGANIZATION`, or `REPLACE_EXISTING` in a CIS template no longer causes a skip.
- **`Get-OpenIntuneBaseline -Force` keeps the existing folder in more cases**: An archive without files, or a run stopped with Ctrl+C, no longer loses the previous content. A backup that cannot be removed is now reported.
- **WinGet app import reports what it could not check or will replace**: An existing app whose content state cannot be read is now `Failed` instead of `Skipped: Already exists`, and `-WhatIf` lists the incomplete app that a real run would delete. `-RemediationEnabled` with only invalid templates no longer throws.
- **WinGet detection finds Git, Visual Studio Code, and Power BI Desktop in the uninstall registry**: These apps install under another name than the template's. Templates can now list such names in `detection.registryDisplayNames`. The SYSTEM check also works on Windows in other languages. Apps already in Intune keep their old scripts until you recreate them.
- **Delete mode reports objects it keeps because of their name**: Conditional Access policies and notification templates with a template name but no import prefix now give a `Skipped` result instead of only a verbose message.
- **macOS DEP import no longer risks a duplicate profile**: A failed list of existing profiles is now `Failed` instead of being read as empty.
- **PowerShell 7.0 and 7.1 work again**: Console messages no longer use `$PSStyle` types that only exist from 7.2.
- **Expired sign-in says what to do**: When Entra ID refuses to renew the sign-in, the warning now gives the expiry time and asks you to sign in again.
- **Known limit, existing policies are not corrected**: Policies that an earlier version created with literal placeholders, and the earlier Dell-only custom compliance policy, are reported as `Already exists`. Delete them and run the import again to get the corrected version.
- **Interactive `-WhatIf` runs now launch the sign-in browser instead of hanging**: `Get-HydrationTokenViaBrowser` now passes `-WhatIf:$false -Confirm:$false` to `Start-Process` (and `Initialize-HydrationLogging` passes `-WhatIf:$false` to `Clear-Content`). Previously, running `Invoke-IntuneHydration -WhatIf` with interactive browser authentication propagated `$WhatIfPreference = $true` to `Start-Process`, suppressing browser launch, printing the OAuth authorize URL as a `What if:` line, and leaving the local callback listener waiting until its 5-minute timeout.
- **Smoke expected outcomes for CIS templates with placeholders** (tests/smoke only): `smoke/expected-outcomes.json` now expects the web app, like the module, to skip the 28 CIS templates with unfilled placeholders. A test keeps the entries in step with the bundled templates.
- **Interactive browser sign-in now automatically refreshes access tokens on long runs**: `Connect-HydrationGraphViaBrowser` now requests `offline_access`, retains the OAuth refresh token in memory as a `SecureString` alongside token expiry metadata in `$script:HydrationState`, and `Update-HydrationGraphTokenIfNeeded` transparently refreshes and rotates the token (5 minutes before expiry) across paged reads, Graph batches, group batches, and `Invoke-HydrationGraphRequest` calls so 60-90+ minute interactive runs no longer fail with HTTP 401 token expiration.
- **Stopped raw Graph responses from leaking into output and inflating summary totals**: Silenced uncaptured `Invoke-MgGraphRequest` (`DELETE` and localized message `POST`) and `Get-GraphPagedResults -ProcessItems` calls in `Import-IntuneNotificationTemplate`, filtered non-result entries before computing `Total Operations` and writing `Hydration-Summary.json` in `Write-HydrationExecutionSummary`, and added an AST architecture guard preventing uncaptured Graph calls across `Public/` and `Private/`.
- **Group lookup OData `$filter` queries now URL-encode special characters (`&`, `+`, `#`, `%`)**: Applied `[System.Uri]::EscapeDataString` to `$filter` expressions in `Get-HydrationGroupLookupUri`, `New-IntuneDynamicGroup`, `New-IntuneStaticGroup`, and `Import-HydrationDevicePreparationPolicy` so group names containing `&`, `+`, or `#` do not corrupt or truncate Graph query strings.
- **Restored PowerShell 7.0 compatibility by removing .NET 5+ `HashData` calls**: Replaced `SHA1::HashData` in `New-HydrationGroupMailNickname` and `SHA256::HashData` in `New-HydrationCodeChallenge` with `Create()` / `ComputeHash()` + `Dispose()`, and added an AST architecture test preventing static `HashData` calls in module source files.
- **License checks now allow grace-period (`Warning`) SKUs and no longer accept standalone Entra ID P1 (`AAD_PREMIUM`) as an Intune license**: `Get-HydrationEnabledServicePlan` now accepts SKUs with `capabilityStatus` of `'Warning'` (grace period) in addition to `'Enabled'`, and `Test-IntunePrerequisites` no longer treats standalone `AAD_PREMIUM` as an active Intune license.
- **WinGet remediation no longer reports a false exit 1 on the run that first bootstraps WinGet**: Silenced pipeline output from bootstrap log calls inside `Get-WinGetBootstrapScriptFragment` (`$null = ...` and `$null = Install-WinGetSystemBootstrap`) so `Get-WinGetExecutablePath` returns only the single `winget.exe` path string instead of an array polluted by `Write-RemediationLog`'s `Write-Output` entries, and temporarily set `$ErrorActionPreference = 'Continue'` around native `winget upgrade ... 2>&1` invocations in `New-WinGetRemediationScriptContent` so PowerShell 5.1 does not abort on native stderr warnings.
- **WinGet detection falls back to uninstall registry when WinGet bootstrap/lookup fails**: Wrapped `Get-WinGetExecutablePath` and `winget list` execution in `try/catch` inside `Get-WinGetDetectionScriptContent` so offline or blocked-download devices still evaluate `Test-InstalledApplicationRegistry` instead of aborting detection early.
- **WinGet detection no longer counts WebView2 or companion apps as the target application**: Tightened uninstall-registry display name matching in `Get-WinGetDetectionScriptContent` so prefix matches only accept version, release, parenthetical, or architecture suffixes (rejecting distinct companion products such as `Microsoft Edge WebView2 Runtime`, `Microsoft Edge Update`, `GitHub Desktop Deployment Tool`, `Microsoft Teams Meeting Add-in for Microsoft Office`, and `Claude Code`), and added exit-code + whitespace token-boundary checks on `winget list` output.
- **Removed four duplicate bundled CIS baseline templates and guarded in-run duplicates**: Removed the four exact duplicate copies under `Templates/CISBaselines/` (`Baseline - AVD - FSLogic Include Teams data`, `Baseline - Smartscreen Enhanced Phishing Protection`, `Baseline - Windows Security Experience`, and `Disable Web Distribution App Installation EU`), added a uniqueness contract test in `Tests/Private/TemplateContracts.Tests.ps1`, and guarded `Import-CISBaseline` against queueing duplicate `(endpoint, displayName)` policies within a single run.
- **Windows Custom Compliance no longer restricts devices to `Manufacturer = Dell`**: Removed the Dell-only `Manufacturer` rule (and `google.com` info URL) from `Templates/Compliance/Windows-Custom-Compliance.json` and updated its embedded detection script to evaluate universal Windows security checks (`DomainFirewall`, `NoActiveMalware`, and OS-volume `Bitlocker`) across all hardware makes. Existing tenants that already imported the previous custom compliance policy and script must delete and recreate them (for example, `-Delete` followed by `-Create` on `complianceTemplates`) to pick up the updated rules and script.
- **CIS baseline imports now substitute `%OrganizationId%` and skip templates with unfilled placeholders**: `Import-CISBaseline` now replaces `%OrganizationId%` with the connected tenant ID (matching `Import-IntuneBaseline`) and skips templates whose setting values still contain unfilled placeholders (such as `<YOURTITLE>`, `<YOUR WIFI PASSWORD>`, `YOURDOMAIN`, or `FolderName`/`FolderID`) with a warning instead of uploading broken placeholder policies to Intune. Normalized the bundled CIS Teams and OneDrive tenant-ID placeholders (`<YOURTENANTID>`, `YourTenantID`, `YourOwnTenantID`) to `%OrganizationId%`.
- **Delete mode removes all same-named hydration duplicates in a single run**: `Import-IntuneConditionalAccessPolicy`, `Import-IntuneNotificationTemplate`, `Import-IntuneDeviceFilter`, `Import-IntuneCompliancePolicy`, `Import-IntuneAppProtectionPolicy`, and `Import-IntuneMobileApp` now enumerate every returned Graph object (deduplicated by ID) in `-RemoveExisting` mode instead of iterating a name-keyed hashtable. Previously, when multiple hydration-owned copies shared a display name, each delete run removed only one copy (and for Conditional Access, an enabled copy could hide a disabled duplicate of the same name).
- **Autopilot Device Preparation reports group assignment failures and repairs missing assignments on rerun**: `Import-HydrationDevicePreparationPolicy` now reports `Failed` (including policy `Id`, `HttpStatus`, and `ErrorCode`) when device preparation group lookup, `setEnrollmentTimeDeviceMembershipTarget`, or target validation (`validationSucceeded = false`) fails instead of returning `Created / Success`. On subsequent runs, hydration-owned User Driven Device Preparation policies are checked via `retrieveEnrollmentTimeDeviceMembershipTarget` and repaired (`Updated`, or `WouldUpdate` under `-WhatIf`) when no valid target group is assigned, without overwriting valid admin-configured targets or touching unowned policies.
- **Interrupted WinGet uploads are detected and replaced on rerun instead of skipped as `Already exists`**: `Get-ExistingWinGetApps` now inspects `publishingState`, `lastModifiedDateTime`/`createdDateTime`, and verifies `committedContentVersion` for matching WinGet-owned Win32 apps. On a subsequent create run, if all matching WinGet-owned copies lack committed content, `Import-IntuneWinGetApp` deletes stale incomplete copies (older than 15 minutes), waits for removal, and recreates the app cleanly; recently modified incomplete apps (within 15 minutes, which may still be uploading in an overlapping run) are reported as `Failed` instead of deleted or silently skipped as `Already exists`.
- **WinGet proactive remediation errors no longer abort the hydration run or lose summary results**: `Sync-IntuneWinGetProactiveRemediation` now catches availability probe failures and per-scope Graph errors (`GET`, `PATCH`, `POST`) and records `Failed` `WinGetRemediation` results instead of throwing out of `Import-IntuneWinGetApp`. Previously, one remediation error skipped remaining remediation scopes, discarded all created WinGet app results, and aborted `Invoke-IntuneHydration` before writing the execution summary.
- **`Invoke-HydrationGraphRequest` no longer retries `POST` after `5xx` responses**: `POST` requests now retry only on HTTP `429` throttling, matching `Invoke-GraphBatchOperation` and `Invoke-GroupBatchImport`. Previously, retrying `POST` on `5xx` server errors could create duplicate WinGet Win32 apps, content versions, or proactive remediations when Graph completed the initial write before returning `5xx`. Idempotent methods (`GET`, `PUT`, `PATCH`, `DELETE`) continue to retry `5xx` errors.
- **`-Platform` filtering no longer matches parent directory names above the template root**: `Get-FilteredTemplates` (`Directory` and `Folder` modes) and `Resolve-CISBaselineTemplatePlatform` now match only path segments relative to the template/baseline root instead of splitting the full absolute path. Previously, running `-Platform Windows` from a path under a parent directory such as `C:\Windows\...` (or `-Platform macOS` under `...\Mac\...`) matched unrelated platform templates, including in `-RemoveExisting` delete mode.
- **`Get-OpenIntuneBaseline -DestinationPath` no longer wipes existing folders without `-Force`**: `Get-OpenIntuneBaseline` now throws a terminating error (`DestinationPathAlreadyExists`) when an explicitly supplied `-DestinationPath` already exists as a file or non-empty directory unless `-Force` is specified. It also rejects filesystem roots and ancestors of the temporary directory, uses literal path operations, and stages archive extraction in temp so failed downloads or extractions never destroy an existing folder.
- **Mistyped `-BaselinePath` fails instead of falling back to bundled templates**: `Import-IntuneBaseline` and `Import-CISBaseline` now throw a terminating error (`BaselinePathNotFound`) when an explicitly supplied `-BaselinePath` does not exist or is not a directory, in both create and `-RemoveExisting` delete modes. Previously, a mistyped `-BaselinePath` silently fell back to the bundled baseline catalog.
- **Wrapper script forwards `-Confirm`, `-Verbose`, and `-Debug`; WinGet remediations honor `-Confirm`**: `./Invoke-IntuneHydration.ps1` now forwards `-Confirm`, `-Verbose`, `-Debug`, and `-WhatIf` (and matching preference variables) to `Invoke-IntuneHydration`, and `Sync-IntuneWinGetProactiveRemediation` now checks `ShouldProcess` via the invoking cmdlet's `$PSCmdlet` so declining confirmation does not delete, create, or update WinGet proactive remediations.
- **Delete mode reports failures when existing objects cannot be listed**: Delete mode (`-RemoveExisting`) in OpenIntuneBaseline, CIS, compliance, app protection, enrollment profile (including macOS DEP), device filter, mobile app, Conditional Access, and notification template imports now records `Failed` results when Graph cannot list existing objects instead of reporting `Failed: 0`. Partial items read before a later page fails or from other healthy endpoints are still deleted while the failed list endpoint is reported.
- **No duplicates when existing objects cannot be listed**: The OpenIntuneBaseline, CIS, compliance, app protection, device filter, mobile app, Conditional Access and notification template imports now report items as `Failed` when Graph cannot list the existing objects. Before, a failed list read as an empty tenant and a rerun created every item again.
- **Unified Graph not-found checks**: Added `Test-GraphResourceNotFound` as the single shared check for missing or already-deleted Microsoft Graph resources (HTTP `404`, and HTTP `400` with `error.code = 'ResourceNotFound'`, without masking other `400` validation errors or `403`/`5xx` errors). Unified batch DELETE (`Invoke-GraphBatchOperation`), `Test-GraphResourceExists`, `Wait-IntuneWin32AppRemoval`, `Add-HydrationGroupServicePrincipalOwner`, `Remove-HydrationComplianceScript`, `Import-CISBaseline`, `Import-IntuneCompliancePolicy`, `Import-IntuneNotificationTemplate`, and the smoke sweeper (`scripts/smoke/Remove-SmokeObject.ps1` via `SmokeTenant.psm1`) to use it, and added an AST architecture guard in `Tests/Architecture.Tests.ps1` preventing new inline `404`/`ResourceNotFound` checks outside the helper.
- **Conditional Access and notification template deletes need the import prefix**: These types carry no hydration marker, so delete mode matched bare template names too and could remove an admin's own disabled policy or template. Only names with the import prefix (`[IHD] ` by default) are deleted now. Objects from kit versions that did not add the prefix are kept and must be deleted by hand.

### Security

- **WinGet bootstrap runs from Program Files**: The generated install, uninstall, detection and remediation scripts keep the bootstrapped WinGet in `%ProgramFiles%\IntuneHydrationKit\WinGet` and stage downloads next to it. Before, SYSTEM ran `winget.exe` from `%ProgramData%\Microsoft.DesktopAppInstaller` and the VC++ installer from a fixed folder under the temp path, where a standard user can create files. WinGet remediations from earlier versions get the new scripts on the next run, because their fingerprint now covers the scripts and not only the package list. Apps imported by earlier versions keep the old scripts until they are deleted and imported again.

## [1.5.2] - 2026-12-09

### Changed

- **Unsupported policy type guard** (tests only): A template contract test now fails if any module or script source contains `Unsupported policy type`, the skip text of the CIS branch the web app removed. Unroutable CIS and OpenIntuneBaseline templates still skip with `Unsupported @odata.type: <type>`, and the existing routability tests keep every bundled template off that path. No module behaviour changed.

### Fixed

- **Group Policy CIS baselines in sovereign clouds**: `Import-CISBaseline` now sends the Graph host of the connected environment in `definition@odata.bind` and `presentation@odata.bind`, so the Group Policy (ADMX) CIS baselines import in USGov (`https://graph.microsoft.us`), USGovDoD (`https://dod-graph.microsoft.us`) and China (`https://microsoftgraph.chinacloudapi.cn`). The templates keep `https://graph.microsoft.com`; the host is rewritten at import time, so the template files and the catalog hashes do not change. Commercial (Global) tenants see no change. A template test now requires every `@odata.bind` in `Templates/` to be relative or to start with `https://graph.microsoft.com/`.
- **Smoke sub code after the HTTP prefix** (tests/smoke only): `Get-SmokeSubCode` reads the Graph sub code from single-request Status texts that start with `HTTP <status> - `, also when a `Get-GraphErrorMessage` label sits before the code (`HTTP 400 - Invalid request - 1267: ...`, `HTTP 400 - invalidRequest - 1342: ...`). Before, those items had a null `subCode` in `smoke-results.v1`. Only the module's own prefix and labels may come before the code, and the code is read for any status, as the web app does.

## [1.5.1] - 2026-12-09

### Changed

- **OpenIntuneBaseline metadata matches upstream**: `Templates/OpenIntuneBaseline/releases.json` lists the Windows 4.0.1 release, and `WINDOWS/PolicyManifest.json` marks the Personal Data Encryption policy (v3.4) as deprecated. No policy template content changed.
- **StrictImportPrefix write checks at any body depth** (tests only): The StrictImportPrefix hostile-tenant tests now use the shared `Get-HostileTenantWrite` (depth 100) to find writes that name a pre-existing object. Their own copies serialized write bodies at depth 20 and missed an id nested deeper.
- **GitHub Actions on Node 24** (CI only): The GitHub Actions workflows now use Node 24 versions of `actions/upload-artifact` (v7.0.2), `actions/download-artifact` (v8.0.2), `actions/setup-python` (v7.1.0), `actions/upload-pages-artifact` (v5.0.0), `actions/deploy-pages` (v5.0.1) and `softprops/action-gh-release` (v3.0.5), each pinned by commit SHA. No workflow inputs or module behaviour changed.

### Fixed

- **Static group owner in sovereign clouds**: `New-IntuneStaticGroup -RequiresServicePrincipalOwner` now builds the owner reference (`@odata.id`) on the Graph host of the connected environment, as the group batch import does: `https://graph.microsoft.us` for USGov, `https://dod-graph.microsoft.us` for USGovDoD, `https://graph.microsoft.de` for Germany and `https://microsoftgraph.chinacloudapi.cn` for China. Before, it always used `https://graph.microsoft.com`. Commercial (Global) tenants see no change.

## [1.5.0] - 2026-12-09

### Added

- **Smoke test contract**: `smoke/` holds the expected outcomes for the weekly dev-tenant smoke test, a JSON schema for the normalized `smoke-results.v1` files, and a README. `scripts/smoke/Get-SmokeClassification.ps1` gives each result a verdict (expected, regression, collision, throttled, aborted, fixed), and `scripts/smoke/Compare-SmokeResult.ps1` compares module and web app results per template. Neither script calls Graph, and neither ships in the module.
- **Result fields for comparison**: Results now keep `HttpStatus` and `ErrorCode` from the Graph error, `TemplatePath` (relative to `Templates/`, `/` separators) and `ImportKey`, and `Hydration-Summary.json` includes them. Status texts and the markdown report do not change. `scripts/smoke/ConvertTo-SmokeResult.ps1` turns the JSON report into a `smoke-results.v1` file.
- **Access-token authentication**: `Connect-IntuneHydration -TenantId -AccessToken` and `Invoke-IntuneHydration -AccessToken` (also with `-SettingsPath` and `authentication.mode: "accessToken"`) connect with a Graph token from a pipeline, federated credential or managed identity. The token's `tid` must equal the tenant ID, or the run stops before connecting. App-only tokens skip the delegated scope check. The token is never read from the settings file and never logged.
- **Import prefix**: `options.importPrefix` and `-ImportPrefix` (a bracketed tag and one space, for example `[smokeps] `) replace the `[IHD] ` prefix for a run. With a custom prefix, matching is strict: an existing object counts as already created or as a delete candidate only when its name starts with that prefix, so `[IHD]` and unprefixed objects are never skipped, changed or deleted. Every run without the option uses `[IHD] ` as before.
- **Import prefix for apps, remediations and the compliance script**: With a custom prefix, mobile apps and WinGet apps are named `X - <tag>` and only that name matches; the WinGet remediations are named `<prefix>WinGet App Updates (System)` and `(User)`; the custom compliance script gets the prefix and the marker, is reused only with both, and is deleted after the compliance policies. Unprefixed or `[IHD]` apps, remediations and scripts are never changed or deleted by such a run. The default prefix keeps today's behaviour.
- **Tenant smoke test workflow (manual trigger)**: `.github/workflows/tenant-smoke.yml` runs the module and the web app against the dev tenant with a GitHub OIDC token and no stored secret: tenant guard, inventory, sweep of leftovers, create, delete plan check, delete, a final sweep by id and by smoke name, and a check that no smoke object is left and no other object changed. Mode `offline` runs everything against an in-process fake Graph. The harness scripts are in `scripts/smoke/`, the settings templates in `smoke/`.
- **Weekly tenant smoke test**: `tenant-smoke.yml` runs every Monday at 11:23 UTC. `smoke/expected-outcomes.json` lists the Premium P2 and private preview Conditional Access skips, which the dev tenant cannot create. README section and badge.
- **Template catalog manifest**: `Templates/catalog.manifest.json` lists the module version, import keys, Graph scopes, and a content hash for every bundled template, so the web app can verify its copy. After changing `Templates/` or the module version, run `scripts/Update-TemplateCatalogManifest.ps1`; the `Build` task and the tests fail when the manifest is stale.
- **Win32 upload policy in the catalog manifest**: `Templates/catalog.manifest.json` has a `win32Upload` block with the retry values for Win32 content uploads (`Get-IntuneWin32UploadPolicy`), so the web app uses the same policy. The keys are `terminalStateSuffixes`, `sameUrlAuthRetryDelaysMs`, `appAttempts`, `appRemovalWaitDelaysMs`, `renewalRefusedMessage` and `contentNotCommittedMessage`.
- **App attempts in smoke results**: `scripts/smoke/ConvertTo-SmokeResult.ps1` gives an item `attempts` when its result in `Hydration-Summary.json` has `Attempts` (a WinGet Win32 app create or failure: the apps it made, the last one included), as the web app does. Other items leave it out. `smoke/smoke-results.schema.json` has `attempts` as an optional integer of at least 1, so the schema stays `smoke-results.v1`. `Compare-SmokeResult.ps1` compares outcomes and ignores it.
- **Main source guard**: `.github/workflows/main-source-guard.yml` adds the **Require dev source** check. A pull request into `main` fails unless its head branch is in this repository and is `dev` (release merge), `hotfix/<name>`, or `backmerge/<name>`. Branch names compare case-sensitively. The check runs `scripts/ci/Test-MainPrSource.ps1` from the pull request merge commit and fails if the script is missing there. A pull request that edits the workflow or the script could weaken the guard, so reviewers should check changes to those two files. Feature pull requests target `dev`.

### Changed

- **Block all agent users from accessing resources**: The Conditional Access template now targets agent users with `conditions.agents.includeAgentUsers` and sets `users.includeUsers` to `None`. Microsoft Graph refuses the earlier `AllAgentIdUsers` users value (error 1342).

### Fixed

- **Exact names for kit objects**: The module creates objects with the import prefix (`[IHD] ` by default) in that exact case. Delete mode now takes an object as the kit's own only when its name is the template name exactly, with or without the `[IHD] ` prefix (with a custom import prefix, only with that prefix). Mobile apps and WinGet apps keep their ` - [IHD]` suffix matching. Before, a tagged object whose name differed only in case (for example `[ihd] Windows Devices` or `[IHD] windows devices` for `[IHD] Windows Devices`) was in delete scope. After a group create with a lost response, a group is taken only when its name is the prefixed name exactly and its description has the hydration marker. A look-alike or untagged group is not taken, and no second create is sent. The checks that skip a create because the object already exists still match names case-insensitively, as before.
- **Owner of a recovered Autopilot device preparation group**: When the create of the `Windows Autopilot device preparation` group gets no HTTP status or a 5xx answer, the module now looks the group up by name (exact prefixed name and hydration marker). When it finds the group, it reads the owners and adds the Intune Provisioning Client service principal when it is missing. When the owners cannot be read, the module adds the owner, and a 400 "already exist" answer counts as done. This owner add has the same retries as the owner add after a refused create-with-owner request (1, 2 and 4 seconds on 404, 429 and 5xx). A definitive 4xx answer to the create stays Failed, with no lookup. No second create is sent.
- **Owner add failure after a group create**: When the service principal owner cannot be added to a group that exists, the group is now reported as Created with its Id and a warning status. Before, it was reported as Failed with no Id.
- **Agent Conditional Access policies without an agent license**: When Graph refuses to create a Conditional Access policy that targets agents because the tenant has no Microsoft Agent 365 or Microsoft 365 E7 license (HTTP 400, error 1267), the policy is now reported as Skipped with the status `Requires a Microsoft Agent 365 or Microsoft 365 E7 license`. Before, it was reported as Failed. This affects `Block all agent identities from accessing resources`, `Block all agent users from accessing resources`, and `Block high risk agent identities from accessing resources`. `Test-IntunePrerequisites` now lists these templates in a note. Other 400 answers stay Failed.
- **Deleting a device filter that assignments use**: When Intune refuses to delete a device filter because assignments still use it (HTTP 400, error 5001), the filter is now reported as Skipped with the status `Device filter is used by one or more assignments. Remove the filter from those assignments, then delete it again.` Before, it was reported as Failed. A 400 with another message, or for another object type, stays Failed.
- **Win32 upload states that fail**: The wait for a Win32 content upload state stops at once on any state that ends in `Failed` or `TimedOut`, for example `azureStorageUriRenewalFailed`, and the error names the state. Before, only `commitFileFailed` stopped the wait, and the other failed states were polled for 180 seconds.
- **Win32 upload 403 and new app retry**: After Azure Storage answers a block upload or the block-list commit with 403 `AuthenticationFailed`, the request is sent again to the same URL up to 5 times, after 2, 4, 8, 16 and 16 seconds (46 seconds in total). A stored access policy can take up to 30 seconds to take effect, and in live runs the same URL often worked later. Then the module sends one `renewUpload` for the content file. With a new URL, the upload continues at the failed block when the URL is the same blob, or starts again at block 0 when it is another blob. When Intune refuses the renewal (HTTP 400 `SAS renewal can not be started`), reports `azureStorageUriRenewalFailed` or `azureStorageUriRenewalTimedOut`, returns the rejected URL again, or Azure Storage rejects the renewed URL, the module deletes the app, waits until a GET of the app answers not found and the app list no longer has it (up to 60 seconds), and creates a new app with the same name, markers and payload, then uploads the content again. A content version POST refused with HTTP 400 `cannot be updated before the first content version is committed` is handled the same way. It makes up to 3 app attempts. The module no longer creates a second content version on the same app, which Intune refuses, and no longer deletes a content version, which Graph answers with 501. After 3 failed attempts, or when the deleted app is still there after 60 seconds, the result fails and its Status names the reason of each attempt. Results of WinGet apps have `Attempts`, the number of apps created, in `Hydration-Summary.json`. In live runs 48104221620, 48127398997 and 48138769281 the renewal always failed, a second content version got the 400, and the content version delete got a 501.
- **Win32 upload diagnostics**: Each Azure Storage 401 or 403 writes one warning line with the operation, the HTTP status, the Azure error code, a class of the authentication detail (`signedIdentifierNotFound`, `signatureMismatch`, `timeWindow`, `other` or empty), the phase, `sameUrlTries`, the number of same-URL retries already sent, the URL host, the SAS fields `sv`, `st`, `se`, `sp`, the seconds to expiry, and `sasParams`, the sorted names of the SAS query parameters without their values. When a same-URL retry succeeds, one warning line has `recovered=true`, `sameUrlTries`, `secondsToSuccess` (from the first 403 on that URL), the detail class of the last 403, the host and `sasParams`. The detail class now also works for the body that pwsh 7 gives when Azure Storage sends a UTF-8 BOM: the text without XML tags, in which the old parser found no detail. Each failed app attempt writes one warning line, for example `Win32 app attempt: attempt=1/3 reason=renewalRefused appCleanup=deleted`. The diagnostics line has the host but not the URL path. No log line and no error holds the signature or the query string, and the error of a failed upload keeps the HTTP status but not the upload URL.
- **Autopilot profiles and hyphens**: Graph answers 400 BadRequest to an Autopilot deployment profile whose name or description contains a hyphen. The import now fails that profile before the request, also in a dry run, and names the field. A template test keeps hyphens out of the bundled Autopilot templates.
- **Smoke test prefixes**: The smoke prefixes are `[smokeps] ` and `[smokeweb] `, without a hyphen, so Autopilot profiles can be created. The sweeper treats HTTP 400 on a recorded `configurationPolicies` or `compliancePolicies` id as already deleted.
- **Service principal owner groups**: A group whose owner add failed after the group was created was reported as Failed without its id. Graph can answer 404 for a group it created a moment ago. The owner add is now retried after 1, 2 and 4 seconds on 404, 429 and 5xx, and a group whose owner still cannot be added is reported as Created with its id and a warning.
- **Service principal owner set at creation**: The Autopilot device preparation group is now created with the Intune Provisioning Client service principal as its owner in the same request (`owners@odata.bind`). The separate `owners/$ref` call returned 404 for a group Graph had just created, four times over 7 seconds in live run 48067005821, so the group had no owner. If Graph refuses the create-with-owner request with 400, 403 or 404, the group is created without it and the owner is added afterwards as before.
- **Graph batch error text**: When Graph answers a batch request with a generic `error.message` and the reason in `error.innerError.message`, the result Status is now the reason. An agent license refusal (error 1267) is reported as Skipped instead, see above.
- **Compliance script delete with a custom prefix**: The delete now also finds the run's compliance script through the custom compliance policy that uses it, so a script that the script list does not return is still planned under `-WhatIf` and deleted. The name and marker rule is unchanged.
- **Smoke results for tenant refusals**: `ConvertTo-SmokeResult.ps1` gives the agent license skip (`Requires a Microsoft Agent 365 or Microsoft 365 E7 license`) the sub code `1267` and maps the in-use device filter skip to `skipped-inuse`, the same as the web app. `smoke/expected-outcomes.json` now expects `skipped-gated` with sub code `1267` from the module for the two agent Conditional Access templates.
- **Static group owner add**: `New-IntuneStaticGroup -RequiresServicePrincipalOwner` now adds the Intune Provisioning Client owner through the same helper as the group batch import, so the owner add is retried after 1, 2 and 4 seconds on 404, 429 and 5xx. A new group whose owner still cannot be added is reported as Created with its Id and the status `Created, but the service principal owner was not added: <message>`, with a warning. Before, it was reported as Failed with no Id. For an existing group, the owners are read first: a group the service principal already owns is Skipped with `Group already exists with correct owner` and gets no owner add, and an owner add that still fails is Failed with the Graph message, as before. When the owners read fails or does not list the service principal and the owner add answers 400 `already exist`, the group is now reported as Updated (`Added service principal owner`) instead of Skipped.
- **Private preview and retired agent users refusals**: When Graph refuses a create with HTTP 400 and `1101: The tenant must be explicitly authorized to use the private preview feature: <Feature>` (any object type), the result is Skipped with `Requires tenant authorization for Microsoft Graph private preview feature: <Feature>`. When Graph refuses a Conditional Access create with error 1342 (`'AllAgentIdUsers' in the users condition is no longer supported`), the policy is Skipped with `Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated`. Both keep `HttpStatus` and `ErrorCode`. The texts and matching are the web app's. In smoke results, both are `skipped-gated`, with sub code `1101` or `1342`.
- **Web app smoke fixtures**: The web app items for the agent Conditional Access templates in `Tests/Smoke/Fixtures/parity-webapp-core-create.json` and `webapp-core-create-offline.json` now carry the skip reason the web app reports (`Requires a Microsoft Agent 365 or Microsoft 365 E7 license`) instead of the Graph message or an invented text. A test checks that every web app item with sub code 1267, 1342 or 1101 has the web app's reason.
- **Offline smoke check for writes to pre-existing objects**: The offline run's check that no write names a pre-existing object serialized request bodies to depth 20, printed `Resulting JSON is truncated`, and could miss an id nested deeper in a settings catalog body. The check is now `Get-HostileTenantWrite` in `scripts/smoke/SmokeFakeTenant.ps1` and serializes to depth 100.

## [1.4.3] - 2026-12-03

### Added

- **`Repair-IntuneBaselineScopeTag`**: Repairs kit-created Settings Catalog policies that reference a scope tag missing from the tenant, for tenants hydrated with 1.4.1 or earlier. Only `roleScopeTagIds` changes, each change is verified, and `-WhatIf` previews. Needs `DeviceManagementRBAC.Read.All` in addition to the usual configuration permission.

## [1.4.2] - 2026-12-03

### Fixed

- **CIS Edge L1 scope tags**: The 80 `CISv3 - EDGE - L1` templates referenced a source-tenant scope tag (`2`), so imported policies showed "Scope tag deleted". They now use the built-in Default scope tag (`0`).
- **Baseline imports**: `Import-CISBaseline` and `Import-IntuneBaseline` no longer carry template `roleScopeTagIds` into the destination tenant; imported policies are always created with the Default scope tag.
- **Execution summary**: The options and imports tables no longer print empty when no console is attached (headless or redirected runs).

## [1.4.1] - 2026-11-09

- Carry the upstream warning on the Windows script file association policy: deploying it breaks Intune PowerShell scripts that run in the user context.
- Bundle the OpenIntuneBaseline `releases.json` catalog alongside the Windows v4.0 templates.
- Refresh bundled OpenIntuneBaseline to Windows v4.0.1 (Administrator Protection v4.0.1, Config Refresh update) and BYOD v2.0 (Android/iOS `App Protection - U - BYOD L2+ - v2.0`, replacing the previous BYOD app protection templates).
- Keep Pester tests compatible with Pester 6.

## [1.4.0] - 2026-10-03

- Refresh bundled OpenIntuneBaseline policies to Windows v4.0 (102 importable policies).
- Add Windows 11 26H2 and iOS 27 filters; correct Windows, macOS, and iOS version ranges (44 filters).
- Show individual planned OIB and CIS creations during dry runs.
- Include deleted templates in upstream parity reports and document template upgrade behavior.

## [1.3.1] - 2026-07-26

### Fixed

- **WinGet detection**: Prevented bootstrap log messages from corrupting the resolved WinGet executable path.
- **OIB Settings Catalog**: Added a guarded assignment script that targets managed policies by default, preserves direct assignments, and fails closed on filtered or policy-set-owned targets.

## [1.3.0] - 2026-07-23

### Added

- **Dynamic Groups**: Added Microsoft Entra joined, hybrid joined, and registered Windows device groups.
- **Device Filters**: Added Windows assignment filters for Microsoft Entra joined, hybrid joined, registered, and unknown join types.

## [1.2.0] - 2026-07-22

### Added

- **Dynamic Groups**: Added OS-version groups for Windows 11 24H2/25H2/26H1, macOS 14-27, and iOS/iPadOS 18/26.
- **Device Filters**: Added matching Windows, macOS, and iOS OS-version assignment filters.

## [1.1.2] - 2026-07-12

### Fixed

- **Conditional Access**: Fixed policy imports failing when templates contain prefixed OData annotations (e.g. `authenticationStrength@odata.context`, present in 18 bundled templates); annotations are now removed recursively from the request body while `@odata.type` is preserved for polymorphic types.
- **License detection**: Removed Defender for Cloud Apps (`ADALLOM_S_STANDALONE`) and Defender for Identity (`ATA`) service plans from Entra ID Premium P2 detection; these do not grant P2, so risk-based Conditional Access templates are now correctly skipped on tenants without P2 instead of failing at import.

## [1.1.1] - 2026-07-06

### Changed

- **Delete mode**: Tightened template-scoped deletion across hydration workloads so platform-scoped deletes fail closed and only known kit templates are removed.
- **Graph batching**: Improved batch response correlation, retry handling, and indeterminate create reporting for missing or transient Graph responses.
- **OpenIntuneBaseline parity**: Replaced custom comparison output with direct `git diff` artifacts.

### Fixed

- **Enrollment profiles**: Fixed Autopilot and Enrollment Status Page imports to skip same-name existing profiles, including untagged profiles created before hydration tagging.
- **Compliance and CIS baselines**: Fixed platform routing safeguards so mismatched template metadata warns instead of sending policies to the wrong Graph endpoint.
- **WinGet apps**: Blocked detection and requirement script paths from escaping the template root.
- **Groups**: Avoided generated `mailNickname` collisions with deterministic suffixes.

## [1.1.0] - 2026-06-26

### Added

- **Device Filters**: Added Windows architecture assignment filters for x64, ARM64, and x86 devices using Intune's native `device.cpuArchitecture` property.
- **Device Filters**: Added macOS architecture assignment filters for Apple Silicon and Intel devices using Intune's native `device.cpuArchitecture` property.
- **Template contracts**: Added coverage for bundled dynamic group and device filter templates, including architecture filter rule validation.

## [1.0.1] - 2026-06-20

### Fixed

- **Mobile Apps**: Fixed user-scope WinGet app installs for standard users by preferring the signed-in user's WinGet executable and avoiding SYSTEM bootstrap attempts in user context.
- **WinGet logging**: Generated WinGet install, uninstall, and remediation scripts now fall back to user-writable log folders when the Intune Management Extension log directory is not writable.
- **Template contracts**: Added coverage to keep user-scope WinGet templates aligned with `install.experience = user`, `--scope user`, and Graph `runAsAccount = user`.

## [1.0.0] - 2026-05-30

### Added

- **Interactive TUI**: Added a zero-argument `Invoke-IntuneHydration` console wizard for Azure cloud, operation mode, workload targets, platform filtering, optional Graph consent prompting, verbose logging, and final confirmation. The tenant ID is discovered after browser sign-in.
- **Dry-run first workflow**: Added a TUI dry-run create mode and review screen before Graph write calls.
- **TUI documentation and media**: Updated README/help docs, screenshot, demo capture, and VHS source files for the guided console experience.

### Changed

- **Default invocation**: Bare module and repository-wrapper invocation now launch the TUI; settings-file and parameter-based automation modes remain available.
- **Execution settings**: TUI selections now resolve through the same execution settings shape as parameter and settings-file runs.
- **Common parameter handling**: `-WhatIf` and `-Verbose` now flow into TUI review and execution settings.
- **Wrapper parity**: The repository wrapper now matches the module command parameter surface, including `-StaticGroups`, `-MobileApps`, `-CISBaselines`, and `-Platform`.

## [0.8.1] - 2026-05-25

### Added

- **Authentication**: Added a themed browser PKCE interactive sign-in flow.
- **Mobile Apps**: Added bundled WinGet app templates and WinGet-backed Win32 app import support under the Mobile Apps workflow.
- **Pre-flight checks**: Added selected-workload access probing for Device Filters.

### Changed

- **Authentication**: Interactive auth retries with a fresh browser token and does not persist refresh tokens.
- **Runtime permission checks**: Added selected-import access checks and clearer Global Administrator guidance for tenants where PIM-elevated roles may not be accepted by downstream Intune authorization.
- **Sovereign clouds**: Centralized Graph environment metadata for consistent GCC High and DoD endpoint handling.

### Fixed

- **Mobile Apps**: Fixed new mobile app names to append ` - [IHD]` after the app name instead of prefixing `[IHD]`.
- **Mobile Apps**: Fixed legacy Windows `TemplateId` matching for nested Store and M365 templates.

## [0.7.1] - 2026-05-08

### Changed

- **OpenIntuneBaseline**: Updated to windows-v3.8.

## [0.7.0] - 2026-04-22

### Fixed

- **Minor bug fixes and enhancements**: Included smaller reliability fixes and import-path improvements across CIS and related baseline workflows.

### Changed

- **CIS baseline coverage**: Added a substantial amount of new bundled CIS baseline templates across supported policy categories.
- **General maintainability**: Included additional workflow and code-quality enhancements throughout the hydration process.

## [0.6.1] - 2026-04-16

### Changed

- **Bundled Baselines by Default**: OpenIntuneBaseline policies now always import from the bundled `Templates/OpenIntuneBaseline/` directory instead of downloading from GitHub. Removed `BaselineRepoUrl`, `BaselineBranch`, and `BaselineDownloadPath` parameters from `Invoke-IntuneHydration` and the wrapper script. The `openIntuneBaseline` configuration section has been removed from the settings schema and example files. `Get-OpenIntuneBaseline` remains available as a standalone utility for manual downloads, and `Import-IntuneBaseline -BaselinePath` still accepts a custom path override.

## [0.6.0] - 2026-04-04

### Added

- **Retry-After Header Support**: `Invoke-GraphBatchOperation` now captures `Retry-After` headers from individual 429/503 batch responses and honors the longest delay before retrying, falling back to exponential backoff when the header is absent
- **Paginated Query Retry Logic**: `Get-GraphPagedResults` now retries on 429/5xx transient errors with Retry-After support and exponential backoff (max 3 retries per page)
- **`[OutputType()]` Annotations**: Added to 8 private helpers: `Get-FilteredTemplates`, `Get-GraphErrorMessage`, `Get-HydrationTemplates`, `Get-ResultSummary`, `New-HydrationDescription`, `New-HydrationResult`, `Remove-ReadOnlyGraphProperties`, `Test-HydrationKitObject`
- **Comment-Based Help**: Completed `.DESCRIPTION` and `.EXAMPLE` sections for `Write-HydrationLog`, `Initialize-HydrationLogging`, and `Import-HydrationSettings`
- **Test Coverage**: Expanded from 458 to 648 tests (+190) with 13 new test files:
  - 9 private function tests: `Get-GraphErrorMessage`, `Get-HydrationTemplates`, `Get-ObfuscatedTenantId`, `Get-PremiumP2ServicePlans`, `Get-ResultSummary`, `New-HydrationResult`, `Remove-ReadOnlyGraphProperties`, `Test-ConditionalAccessPolicyRequiresP2`, `Test-ConditionalAccessPolicyRequiresPreview`
  - 4 public function tests: `Import-IntuneBaseline`, `Import-IntuneAppProtectionPolicy`, `Import-IntuneConditionalAccessPolicy`, `Import-IntuneNotificationTemplate`
  - 429 throttle with Retry-After header test for `Invoke-GraphBatchOperation`

### Changed

- **Error Handling**: Replaced bare `throw` and `Write-Error` with `$PSCmdlet.ThrowTerminatingError()` and `$PSCmdlet.WriteError()` in 9 public functions (`Connect-IntuneHydration`, `Get-OpenIntuneBaseline`, `Import-HydrationSettings`, `Import-IntuneBaseline`, `Import-IntuneConditionalAccessPolicy`, `Import-IntuneEnrollmentProfile`, `Invoke-IntuneHydration`, `New-IntuneDynamicGroup`, `Test-IntunePrerequisites`) - all errors now include structured ErrorRecord objects with error IDs, categories, and target objects
- **Graph API Performance**: Added `$select` query parameter to 8+ GET requests across `Import-IntuneCompliancePolicy`, `Import-IntuneConditionalAccessPolicy`, `Import-IntuneEnrollmentProfile`, `Test-IntunePrerequisites`, and `Test-WindowsDriverUpdateLicense` to reduce response payload size
- **Centralized Hydration Marker**: Marker strings (`"Imported by Intune Hydration Kit"` and hyphenated variant) consolidated into `$script:HydrationMarker` and `$script:HydrationMarkerAlt` module-scoped variables in `IntuneHydrationKit.psm1`, used by `Test-HydrationKitObject` and `New-HydrationDescription`

## [0.5.0] - 2026-03-29

### Added

- **`[IHD]` Name Prefix**: All imported objects are now prefixed with `[IHD]` for easy identification and filtering in the Intune portal
- **Batch Graph API Operations**: Groups, policies, filters, and apps now use batched API calls (up to 10 per batch) for significantly faster execution (~61% improvement)
- **Bundled OpenIntuneBaseline Templates**: OIB templates are now included in the module - no external download required at runtime
- **Notification Template Support**: Import and delete notification message templates (`Templates/Notifications/`)

### Changed

- **Performance**: Full hydration runs reduced from ~180s to ~70s via batch operations
- Delete mode now identifies objects by both `[IHD]` name prefix and description marker for more reliable matching
- `Get-TemplateDisplayNames` returns `HashSet[string]` (case-insensitive) instead of plain collection - help text updated to match
- `Import-IntuneMobileApp` now uses `-Notes` parameter (instead of `-Description`) for mobile app notes field
- Security Baselines count corrected from 91 to 94

### Fixed

- **Delete mode**: Graph API duplicate key error when listing groups (`displayName` dictionary collision)
- **Delete mode**: Null-valued expression errors when `$response.value` is null or empty
- **Delete mode**: Scriptblock scope bug where `$results += $item` created a new local variable instead of accumulating
- **Delete mode**: `Get-TemplateDisplayNames` returned empty `HashSet` that PowerShell enumerated to `$null`; fixed with comma operator
- **Delete mode**: Baseline path resolution was inside create-only conditional block; moved outside
- **Delete mode**: Notification template prefix-stripping for name matching
- **Batch operations**: Empty batch responses now correctly marked as Failed instead of assumed success
- **Batch operations**: Added bounds check and TryParse for batch response ID mapping to prevent null dereference
- **Batch operations**: `Get-GraphPagedResults` uses `List[object]` instead of O(n²) array reallocation for paging
- **Group delete safety**: Template-scoped deletes via `-KnownNames` parameter - only groups matching current templates are deleted
- **Group batch import**: Null-safe prefix resolution defaults to `[IHD] `, including the trailing space, when `$script:ImportPrefix` is null (dot-source safety)
- **Enrollment profiles**: Dashes stripped only from original description text, not from hydration tag; uses space separator via `New-HydrationDescription -Separator ' '`
- **JSON template parsing**: Malformed group template files no longer crash the entire hydration run (per-file try/catch)
- **Group prefix mismatch**: Existence check now queries both prefixed and unprefixed names, preventing duplicate creation on re-runs
- **Cross-platform paths**: `Import-IntuneBaseline` uses chained `Join-Path` calls instead of Windows-style backslash separators
- **Hardcoded prefix regex**: All 9 delete-matching regex patterns now use `[regex]::Escape()` for dynamic prefix support
- **Description helper consistency**: `Import-IntuneCompliancePolicy` and `Invoke-GroupBatchImport` now use `New-HydrationDescription` instead of manual concatenation
- **Whitespace handling**: `New-HydrationDescription` uses `[string]::IsNullOrWhiteSpace()` instead of truthy check
- **Cross-platform tests**: `Get-FilteredTemplates` path splitting now uses `[/\\]` regex instead of OS-native separator
- **CI pipeline**: Pinned GitHub Actions to specific versions, added `FORCE_JAVASCRIPT_ACTIONS_TO_NODE24` env var
- **LICENSE file**: Restored to git tracking (was accidentally deleted from feature branch)

## [0.3.4] - 2026-01-17

### Added

- **Windows Autopilot device preparation** support:
  - New enrollment profile template: Windows Autopilot device preparation - User Driven
  - New static group: Windows Autopilot device preparation (with Intune Provisioning Client as owner)
  - Automatic group assignment for device preparation policy
- Platform filtering for template imports - filter baselines, compliance policies, and other imports by platform (Windows, macOS, iOS, Android, Linux)
- `settings.schema.json` for JSON schema validation of settings files

## [0.3.3] - 2026-01-11

### Added

- **Issue #15**: License-based dynamic user groups with simplified membership rules:
  - `Entra - License - E3` (Exchange Online Plan 2)
  - `Entra - License - E5` (Entra ID P2)
  - `Entra - License - F3` (Exchange Kiosk)
  - `Entra - License - Business Premium` (Defender for Business)
  - `Entra - License - Copilot` (M365 Copilot Business Chat)
  - `Entra - License - Power BI Pro`
  - `Entra - License - Visio`
  - `Entra - License - Project`
- Dynamic groups count increased from 43 to 51

### Changed

- OpenIntuneBaseline now pulls from [maintained fork](https://github.com/jorgeasaurus/OpenIntuneBaseline) to prevent unplanned breaking changes from upstream
- **Issue #15**: Simplified dynamic group membership rules - removed complex exclusion logic (`-and -not`) for faster group processing
- Updated README with fork notice and acknowledgment of original OpenIntuneBaseline project

## [0.3.1] - 2026-01-09

### Fixed

- **Issue #14**: M365 Business Premium license not detected for Windows Driver Updates
  - Added `WINDOWSUPDATEFORBUSINESS_DEPLOYMENTSERVICE` service plan to license detection
  - This service plan is included in M365 Business Premium and enables driver update functionality

## [0.3.0] - 2026-01-04

### Fixed

- **Issue #12**: Logs and reports now created when using `-WhatIf` parameter
  - Log files are always written regardless of WhatIf mode
  - Summary reports (both Markdown and JSON) are always generated
  - Report mode correctly displays "Dry-Run" when WhatIf is enabled
- **Issue #13**: TenantId parameter consistency across functions
  - Both `Connect-IntuneHydration` and `Invoke-IntuneHydration` now require GUID format
  - Documentation and examples updated to reflect GUID-only requirement
- Tenant ID obfuscation in console output for security (e.g., `0e3028c5****-****-****-eea5ff7417b5`)

### Changed

- Logging and reporting operations now explicitly bypass `-WhatIf` using `-WhatIf:$false`
- `TenantId` parameter validation standardized to GUID format across all public functions
- Added WhatIf mode tests to verify logging and reporting behavior

## [0.2.9] - 2026-01-04

### Added

- 7 new Conditional Access policy templates (total now 21 policies)
  - Block access to Office365 apps for users with insider risk
  - Block all agent identities from accessing resources
  - Block all agent users from accessing resources
  - Block high risk agent identities from accessing resources
  - Require multifactor authentication for risky sign-ins
  - Require password change for high-risk users
  - Secure account recovery with identity verification (Preview)
- Premium P2 license validation for Conditional Access policies requiring Entra ID P2
- Preview feature detection for Conditional Access policies requiring preview features
- `Get-PremiumP2ServicePlans` helper function for centralized P2 SKU list management

### Changed

- README.md updated with correct Conditional Access count (21 policies) and link to Microsoft Learn documentation
- Enhanced `Test-IntunePrerequisites` with comprehensive E5/A5/EMS suite detection
- Fixed empty rows in hydration summary reports
- Fixed missing Type column values in Conditional Access import results

## [0.2.8] - 2026-01-02

### Added

- Automatic replacement of `%OrganizationId%` placeholder with tenant ID during OpenIntuneBaseline import
- Verbose logging when placeholder replacement occurs in policy templates

### Changed

- `Import-IntuneBaseline` now processes JSON templates and replaces `%OrganizationId%` with actual tenant ID before importing to Graph API
- Affects OneDrive configuration policies that require tenant-specific settings (Known Folder Move, etc.)

## [0.2.7] - 2026-01-01

### Fixed

- Hydration summary report now inserts a clean newline after the table header so the **All Operations** section renders correctly in Markdown viewers.

## [0.2.6] - 2025-12-21

### Added

- Notion mobile app template
- VLC mobile app template
- VM-based dynamic groups (12 new groups for AVD, Windows 365, Hyper-V, VMware, VirtualBox, Parallels, QEMU/KVM)
- VM-based device filters (12 new filters matching the dynamic groups)
- Template-based device filter import (`Templates/Filters/` directory)
- Device filter templates organized by platform (Windows, macOS, iOS, Android)
- CHANGELOG.md

### Changed

- Refactored `Import-IntuneDeviceFilter` to use JSON templates instead of hardcoded definitions
- Dynamic Groups count increased from 31 to 43
- Device Filters count increased from 12 to 24
- Moved changelog from README.md to dedicated CHANGELOG.md

## [0.2.5] - 2025-12-18

### Added

- Dynamic enrollment profile discovery (auto-detects templates by @odata.type)
- Cross-platform logging to OS temp directories (Windows/macOS/Linux)
- Reports now written to OS temp directory by default

## [0.2.4] - 2025-12-15

### Added

- WhatsApp mobile app template
- Spotify mobile app template
- Microsoft Copilot mobile app template
- Power BI Desktop mobile app template
- Windows App mobile app template
- Windows Terminal mobile app template
- Windows Self-Deploy Autopilot Profile

## [0.2.3] - 2025-12-10

### Added

- Slack mobile app template
- Microsoft Teams mobile app template
- Windows, macOS, and Linux build test support

### Changed

- Updated module dependencies

## [0.2.2] - 2025-12-05

### Fixed

- Adobe Acrobat Reader DC JSON template updated to import properly

## [0.2.1] - 2025-12-01

### Added

- Static Groups support with `New-IntuneStaticGroup` function
- `-StaticGroups` parameter to `Invoke-IntuneHydration`
- `staticGroups` option to settings file imports section
- Static group templates in `Templates/StaticGroups/` directory
- Update Ring groups (Pilot, UAT) for Windows Update for Business
- Ownership groups (Corporate, BYOD)
- User-based groups (Intune Licensed Users, Update Ring Broad)
- Platform-specific ownership groups (macOS, iPhone, iPad, Android)
- Android Enterprise groups (Work Profile, Fully Managed)
- Windows ConfigMgr Managed devices group
- Mobile Apps support with `Import-IntuneMobileApp` function
- `-MobileApps` parameter to `Invoke-IntuneHydration`
- `mobileApps` option to settings file imports section
- `Scripts/New-MobileAppTemplate.ps1` helper to generate mobile app JSON templates
- Support for winGetApp (Microsoft Store), macOSMicrosoftEdgeApp, macOSOfficeSuiteApp, officeSuiteApp types
- Mobile app templates in `Templates/MobileApps/` directory
- PowerShell Gallery publishing support (`Install-Module IntuneHydrationKit`)
- `Invoke-IntuneHydration` as exported module function
- Backward compatible wrapper script for cloned repository users
- InvokeBuild-based build system for CI/CD
- GitHub Actions workflows for automated testing and publishing
- Pester tests for main orchestrator function

### Changed

- Expanded Dynamic Groups from 12 to 30+

### Fixed

- PSScriptAnalyzer warnings (variable naming conflicts)
- Notification template deletion (now matches by template name)

## [0.1.8] - 2025-11-20

### Added

- Full parameter-based invocation support
- Two mutually exclusive modes: settings file (`-SettingsPath`) or parameters (`-TenantId` + auth)
- `-All` switch to enable all targets at once
- PowerShell `-WhatIf` preview mode support across invocation modes
- Parameters for all configuration options (tenant, auth, targets, reporting)
- Windows Driver Update license pre-check to avoid 403 errors
- `LicenseAssignment.Read.All` scope for license validation checks
- `Organization.Read.All` scope for tenant organization details

## [0.1.4] - 2025-11-15

### Added

- `DeviceManagementScripts.ReadWrite.All` scope for custom compliance scripts
- `Application.Read.All` scope for Conditional Access policies targeting specific applications
- `Policy.Read.All` scope for querying existing Conditional Access policies

### Changed

- Updated prerequisite checks to validate Graph permission scopes

### Removed

- MDM authority check from prerequisites

## [0.1.3] - 2025-11-10

### Fixed

- Image paths in README.md

## [0.1.2] - 2025-11-08

### Changed

- Refactored code structure for improved readability and maintainability

## [0.1.1] - 2025-11-05

### Fixed

- Module manifest with correct author and company details

## [0.1.0] - 2025-11-01

### Added

- OpenIntuneBaseline integration (auto-downloads latest policies)
- Compliance policy templates (Windows, macOS, iOS, Android, Linux)
- App protection policies (Android/iOS MAM)
- Dynamic groups and device filters
- Enrollment profiles (Autopilot, ESP)
- Conditional Access starter pack (always created disabled)
- Safe deletion (only removes kit-created objects)
- Multi-cloud support (Global, USGov, USGovDoD, Germany, China)
- WhatIf/dry-run mode
- Detailed logging and reporting
