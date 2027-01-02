<p align="center">
  <img src="media/SocialCard.png" alt="Intune Hydration Kit social card">
</p>

<p align="center">
  <strong>Automate your Microsoft Intune tenant configuration with best-practice defaults</strong>
</p>

<p align="center">
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/actions/workflows/ci.yml"><img src="https://github.com/jorgeasaurus/IntuneHydrationKit/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/actions/workflows/tenant-smoke.yml"><img src="https://github.com/jorgeasaurus/IntuneHydrationKit/actions/workflows/tenant-smoke.yml/badge.svg" alt="Weekly tenant smoke test"></a>
  <a href="https://www.powershellgallery.com/packages/IntuneHydrationKit"><img src="https://img.shields.io/powershellgallery/v/IntuneHydrationKit?label=PSGallery&color=blue" alt="PowerShell Gallery Version"></a>
  <a href="https://www.powershellgallery.com/packages/IntuneHydrationKit"><img src="https://img.shields.io/powershellgallery/dt/IntuneHydrationKit?label=Downloads&color=green" alt="PowerShell Gallery Downloads"></a>
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jorgeasaurus/IntuneHydrationKit" alt="License"></a>
  <img src="https://img.shields.io/badge/PowerShell-7.0%2B-blue?logo=powershell&logoColor=white" alt="PowerShell 7.0+">
  <img src="https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-lightgrey" alt="Platform">
</p>

<p align="center">
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/stargazers"><img src="https://img.shields.io/github/stars/jorgeasaurus/IntuneHydrationKit?style=social" alt="GitHub Stars"></a>
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/commits/main"><img src="https://img.shields.io/github/last-commit/jorgeasaurus/IntuneHydrationKit" alt="Last Commit"></a>
  <a href="https://github.com/jorgeasaurus/IntuneHydrationKit/releases/latest"><img src="https://img.shields.io/github/v/release/jorgeasaurus/IntuneHydrationKit?label=Latest%20Release" alt="Latest Release"></a>
</p>

<p align="center">
  <a href="#installation">Installation</a> •
  <a href="#quick-start">Quick Start</a> •
  <a href="#interactive-tui">Interactive TUI</a> •
  <a href="#automation-and-settings-files">Automation</a> •
  <a href="#safety-features">Safety Features</a> •
  <a href="#troubleshooting">Troubleshooting</a>
</p>

<p align="center">
  <strong>Prefer the browser?</strong> Use the web app at <a href="https://www.intunehydrationkit.com">https://www.intunehydrationkit.com</a>.
</p>

---

## Overview

The Intune Hydration Kit is a PowerShell module that bootstraps Microsoft Intune tenants with practical baseline configurations. It includes vetted [OpenIntuneBaseline](https://github.com/jorgeasaurus/OpenIntuneBaseline) policies, bundled CIS benchmark-derived policies from [IntuneBaselines](https://github.com/jorgeasaurus/IntuneBaselines), compliance policies, dynamic groups, and more, turning hours of manual setup into a single command.

> **Note:** This kit uses a [maintained fork](https://github.com/jorgeasaurus/OpenIntuneBaseline) of the original [OpenIntuneBaseline](https://github.com/SkipToTheEndpoint/OpenIntuneBaseline) repository. OpenIntuneBaseline and CIS baseline content from [IntuneBaselines](https://github.com/jorgeasaurus/IntuneBaselines) are bundled with the module and periodically refreshed only after validation and testing, which prevents unplanned upstream changes from affecting your deployments.

### Demo

<p align="center">
  <img src="media/demo.gif" alt="Demo" width="900">
</p>

### What Gets Created

These counts reflect the bundled templates in module version 1.6.3 and may change as templates are added or revised.

| Category | Count | Description |
| ---------- | ------- | ------------- |
| Dynamic Groups | 62 | Device and user targeting groups (OS, manufacturer, Autopilot, ownership, VMs, join type, license-based) |
| Static Groups | 5 | Update ring groups (Pilot, UAT) and Autopilot device preparation group |
| Device Filters | 44 | Platform, OS-version, architecture, manufacturer, VM, and join-type filters (Windows, macOS, iOS, Android) |
| OpenIntuneBaseline | 110 | [OpenIntuneBaseline](https://github.com/jorgeasaurus/OpenIntuneBaseline) policies (Windows, Windows 365, macOS, iOS, and BYOD app protection for iOS and Android) - bundled, no download required |
| Apple Software Updates | 4 | Apple declarative device management (DDM) software update policies for macOS and iOS/iPadOS: enforce the latest version, or a targeted version by a deadline. Targeted-version templates are skipped until you fill in their `REPLACE_*` placeholders |
| Security Baselines | 2 | Microsoft security baselines for Microsoft 365 Apps for Enterprise (Version 2512) and Microsoft Defender for Endpoint (Version 24H1) with Microsoft default values, linked to their baseline templates (Windows). The Defender for Endpoint baseline is skipped when the tenant has no Defender for Endpoint license |
| Endpoint Privilege Management | 2 | Windows EPM elevation settings (EPM on, deny elevation requests that match no rule) and a user-confirmed elevation rule for one file. Requires the EPM add-on, Intune Suite, or Microsoft 365 E5; skipped when no such license is found. The rule template is skipped until you fill in its `REPLACE_*` placeholders |
| Maintenance Windows | 2 | Windows update maintenance windows (Intune **Maintenance windows** template): a weekly Sunday overnight install and restart window, and a monthly fourth-Saturday window for all update actions. Covers quality, feature, hotpatch, driver, and firmware updates. Requires Windows 11, version 24H2 with KB5077181 (build 26100.7840) or later |
| CIS Baselines | 724 | Bundled [IntuneBaselines](https://github.com/jorgeasaurus/IntuneBaselines) CIS benchmark-derived policies across Windows, macOS, iOS, Android, Edge, Chrome, and related administrative template workloads |
| Compliance Policies | 11 | Multi-platform compliance (Windows, macOS, iOS, Android, Linux), including Windows and macOS custom compliance policies |
| App Protection | 8 | Two baseline MAM policies (iOS and Android) plus Level 1-3 policies following [Microsoft's App Protection Framework](https://learn.microsoft.com/en-us/intune/intune-service/apps/app-protection-framework) |
| Mobile Apps | 8 | Bundled legacy mobile app templates (macOS Edge, macOS M365 Apps, Windows M365 Apps, plus Windows Store templates for Adobe Acrobat Reader DC, Company Portal, PowerShell, Spotify, and WhatsApp) |
| WinGet Win32 Apps | 29 | [Bundled Windows WinGet app catalog](#windows-winget-app-catalog) packaged as Intune Win32 apps, including PsTools Suite |
| Windows Remediations | 2 | Unassigned Windows remediation script packages (Disk Cleanup, Time Synchronization) with bundled detection and remediation scripts; skipped when Windows Enterprise E3/E5, Education A3/A5, or VDA licensing is missing |
| Notification Templates | 3 | Compliance notification message templates (First Alert, Second Alert, Final Alert) |
| Enrollment Profiles | 6 | Autopilot deployment profiles, Enrollment Status Page, Autopilot device preparation, and Apple ADE profiles for iOS/iPadOS and macOS (skipped when no Apple Business Manager enrollment token is configured). The default Enrollment Status Page template has no `SkipUserStatusPage` field. Userless devices (bulk provisioning package or shared devices) can stay in the AccountSetup phase, which blocks required Win32 apps. Exclude those devices from the default ESP, or deploy a custom OMA-URI profile that sets `./Device/Vendor/MSFT/DMClient/Provider/MS DM Server/FirstSyncStatus/SkipUserStatusPage` to Boolean `true`. Microsoft Learn documents that node as a device-scope bool that skips the MDM user progress page after Microsoft Entra join ([DMClient CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/dmclient-csp)). |
| Cloud PKI Certificates | 14 | [Microsoft Cloud PKI](https://learn.microsoft.com/en-us/intune/cloud-pki/) root and issuing CA, plus unassigned trusted root certificate, trusted issuing CA certificate, and SCEP user certificate profiles for Windows, macOS, iOS/iPadOS, and Android Enterprise fully managed. Requires the Cloud PKI license; skipped when it is missing |
| Conditional Access | 23 | [Starter pack policy templates](https://learn.microsoft.com/en-us/entra/identity/conditional-access/concept-conditional-access-policy-common) (created disabled) |
| Windows Updates | 4 | Unassigned Windows feature update policies pinning Windows 11 25H2 and 26H2, plus Windows quality update policies (standard and hotpatch). Need a Windows license with the Windows Autopatch entitlement (Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 F3, Microsoft 365 Business Premium, or Windows VDA E3/E5) and are skipped without one. Hotpatch also needs Windows 11 Enterprise 24H2 or later with virtualization-based security (VBS) running |

#### Cloud PKI and SCEP Certificate Profiles

`-CloudPki` creates, in order: the `[IHD] Cloud PKI Root CA`, the `[IHD] Cloud PKI Issuing CA` anchored to it, two trusted certificate profiles per platform with the public root CA and issuing CA certificates, and one SCEP profile per platform that uses the issuing CA SCEP server URL (with the `{{CloudPKIFQDN}}` variable) and links the root CA trusted certificate profile. The CA and profile references are resolved at runtime, so the templates hold no certificates, keys, or secrets. Profiles are created unassigned.

- The kit checks for the `CLOUD_PKI` service plan (Microsoft Cloud PKI add-on or Microsoft 365 E5) before it creates anything. When it is missing, or the license cannot be read, every Cloud PKI template is reported as `Skipped`.
- A new CA can take time to become active. If it is not active yet, the objects that depend on it are skipped with a message to run the hydration again. A kit CA that is paused or revoked is not used.
- An existing CA is reused only when it carries the hydration marker, so the kit never anchors its objects to a CA of yours with the same name.
- A Cloud PKI CA cannot be deleted while it is active. `-Delete` removes the kit's SCEP profiles, then trusted certificate profiles, and deletes an issuing CA only after you paused and revoked it in the Intune admin center (**Tenant administration > Cloud PKI**); the root CA is deleted after its issuing CAs. The kit never pauses or revokes a CA. A platform-scoped delete leaves the shared CAs in place.

#### Attaching Compliance Notification Templates

The kit imports three compliance notification message templates unassigned (`[IHD] First Alert`, `[IHD] Second Alert`, and `[IHD] Final Alert`) so you can review message text and grace periods before notifying users. Existing compliance policy templates are not modified automatically.

To attach them to a compliance policy's scheduled actions in the Microsoft Intune admin center (see [Actions for noncompliance](https://learn.microsoft.com/en-us/intune/intune-service/protect/actions-for-noncompliance)):

1. Review and customize the message text under **Devices > Compliance > Notifications**.
2. Open **Devices > Compliance**, select a compliance policy, and go to **Properties > Actions for noncompliance > Edit**.
3. Keep **Mark device noncompliant** (for example, `0` days) and add **Send email to end user** actions for each escalation stage, selecting `[IHD] First Alert`, `[IHD] Second Alert`, and `[IHD] Final Alert` with your desired **Schedule (days after noncompliance)** (for example, `0` or `1` day for First Alert, `3` days for Second Alert, and `5` or `7` days for Final Alert before a block or retire action).
4. Optionally add **Additional recipients**, then select **Review + save**.

---

## Important Warnings

> **READ BEFORE USE**

### This Tool Can Modify Your Production Environment

- **Creates objects** in your Intune tenant (policies, groups, filters)
- **Can delete objects** when run with delete mode enabled
- **Modifies Conditional Access** policies (though always created disabled)

### Recommendations

1. **Test in a non-production tenant first** - Use a dev/test tenant before running against production
2. **Always preview changes first** - Use dry-run create in the TUI, or `-WhatIf` in automation mode
3. **Review enabled targets** - Start with a small TUI workload selection before selecting everything
4. **Have a rollback plan** - Know how to remove configurations if needed

### Updating Bundled Templates

Existing kit-tagged filters with matching names are skipped; importing updated templates does not update their rules. Retired OpenIntuneBaseline policies remain in the tenant because deletion is scoped to names in the current templates; review existing policies and assignments when upgrading.

The bundled macOS baseline is OpenIntuneBaseline v2.0-beta (16 settings catalog policies and 3 compliance policies), pinned to upstream commit `2825a66` on the `macos-v2.0-beta` branch. Every macOS settings catalog name changed from `MacOS - OIB - <Area> - v1.0` to `MacOS - OIB - SC - <Area> - v2.0`, so this version neither updates nor deletes the 17 v1.0 settings catalog policies. To remove them, run `-Delete -OpenIntuneBaseline -Platform macOS` with module version 1.6.2 or earlier before you upgrade, or delete them in the Intune admin center. The 3 compliance policies keep their v1.0 names. See the CHANGELOG for the full name map.

The v2.0 `MacOS - OIB - SC - Updates - D - Update Configuration - v2.0` policy uses the same DDM setting (`ddm-latestsoftwareupdate`) as the macOS Apple Software Updates policies. Assign only one of them to a device, because Intune reports a conflict when two policies configure the same setting on a device.

These OpenIntuneBaseline policies share setting definition IDs with the Microsoft Defender for Endpoint security baseline. If you assign the baseline and one of these policies to the same devices, compare the overlapping setting values first. Intune reports a conflict when the same setting has different values ([Manage endpoint security policies](https://learn.microsoft.com/en-us/intune/device-configuration/endpoint-security/manage-policies)):

- `Win - OIB - ES - Encryption - D - BitLocker (OS Disk) - v3.7`
- `Win - OIB - ES - Defender Antivirus - D - AV Configuration - v4.0`
- `Win - OIB - ES - Attack Surface Reduction - D - ASR Rules (Audit Mode) - v3.1`
- `Win - OIB - ES - Attack Surface Reduction - D - ASR Rules (L2) - v3.7`
- `Win - OIB - ES - Windows Firewall - D - Firewall Configuration - v3.1`
- `Win - OIB - SC - Microsoft Edge - D - Security - v4.0`
- `Win - OIB - SC - Internet Explorer (Legacy) - D - Security - v4.0`
- `Win - OIB - SC - Defender Antivirus - D - Additional Configuration - v4.0`
- `Win - OIB - SC - Device Security - D - Security Hardening - v4.0`
- `Win - OIB - SC - Device Security - U - Device Guard, Credential Guard and HVCI - v3.7`

Assignment overlap for the Defender for Endpoint baseline is limited to the policies listed above. The OpenIntuneBaseline Defender update rings and `Win - OIB - ES - Defender Antivirus - D - Security Experience - v4.0` use different setting definition IDs.

### Deletion Safety

When using delete mode (`-Delete` parameter or `"delete": true` in settings), the kit will **only delete objects that it created**:

- Objects are identified by the `"Imported by Intune Hydration Kit"` marker; some resource types also use the `[IHD]` name prefix
- Conditional Access policies and notification templates carry no marker, so they must have the `[IHD]` name prefix. Objects from kit versions that did not add the prefix are kept; delete those by hand
- Conditional Access policies must also be in `disabled` state to be deleted
- Manually created objects with the same names will NOT be deleted

---

## Features

- **`[IHD]` Name Markers** - Most imported objects are prefixed with `[IHD]`; mobile apps and WinGet apps append ` - [IHD]` and also rely on hydration markers for ownership
- **Batch API Operations** - Groups, policies, filters, and apps use batched Graph API calls (up to 10 per batch)
- **Retry-After Throttle Handling** - Retries HTTP 429 responses, and HTTP 5xx responses on deletes, using `Retry-After` when Graph sends it. A create that gets a 5xx or no response is looked up in the tenant first; only a 503 whose object is absent is sent again
- **Bundled Baselines** - OpenIntuneBaseline and CIS baseline templates are included in the module (no external download required)
- **Idempotent** - Safe to run multiple times; skips existing configurations
- **Dry-Run Mode** - Preview selected TUI workloads before applying; automation can use PowerShell `-WhatIf`
- **Safe Deletion** - Only removes objects created by this kit (identified by the hydration marker, with prefixes used where applicable)
- **Multi-Platform** - Supports Windows, macOS, iOS, Android, and Linux
- **Platform Filtering** - Import resources for specific platforms only (e.g., `-Platform Windows,macOS`)
- **Architecture Filters** - Windows and macOS assignment filters use Intune's native `device.cpuArchitecture` property for policy and app targeting
- **Detailed Logging** - Full audit trail of all operations
- **Elapsed Time Tracking** - Final summary output and reports include total hydration time
- **Summary Reports** - Markdown and JSON reports of all changes
- **WinGet Win32 Apps** - Windows app hydration backed by bundled WinGet templates and packaged into Intune Win32 apps without requiring `IntuneWinAppUtil.exe`
- **WinGet Bootstrap** - SYSTEM setup uses native ARM64 App Installer and VC++ runtime on Windows on ARM (x64 fallback), serializes with `%ProgramFiles%\IntuneHydrationKit\WinGetBootstrap.lock`, and accepts a downloaded installer only when it has a valid Microsoft Corporation Authenticode signature

---

## Prerequisites

### Required PowerShell Version

- PowerShell 7.0 or later

### Required Modules

```powershell
Install-Module Microsoft.Graph.Authentication -Scope CurrentUser
```

The module manifest requires `Microsoft.Graph.Authentication` 2.0.0 or later.

> **Note:** This module uses `Invoke-MgGraphRequest` for all Graph API calls, so only the Authentication module is required.

### Required Permissions

For interactive runs, use a Global Administrator account. Intune Graph APIs can reject PIM-elevated or non-Global Administrator accounts even when Graph consent is present.

Why: Microsoft documents that Intune Graph access requires both Graph permission scopes and user role permissions. Microsoft also documents that after PIM activates a role, downstream application access can lag or remain cached depending on the application architecture. In practice, Intune's Graph backend can return 401/403 for PIM-elevated Global Administrator sessions while a permanently assigned Global Administrator works.

The authenticated user/app also needs these Microsoft Graph permissions. `Connect-IntuneHydration` with no `-Scopes` requests the default set below. `Invoke-IntuneHydration` requests only the scopes its selected workloads need, plus `Organization.Read.All` and `LicenseAssignment.Read.All`. An unfiltered `-All` run requests every scope below except `DeviceManagementManagedDevices.ReadWrite.All`, plus `DeviceManagementCloudCA.ReadWrite.All`.

- `DeviceManagementConfiguration.ReadWrite.All`
- `DeviceManagementServiceConfig.ReadWrite.All`
- `DeviceManagementManagedDevices.ReadWrite.All`
- `DeviceManagementScripts.ReadWrite.All`
- `DeviceManagementApps.ReadWrite.All`
- `Group.ReadWrite.All`
- `Policy.Read.All`
- `Policy.ReadWrite.ConditionalAccess`
- `Application.Read.All`
- `Directory.ReadWrite.All`
- `LicenseAssignment.Read.All`
- `Organization.Read.All`

The Cloud PKI import (`-CloudPki`) requests `DeviceManagementCloudCA.ReadWrite.All` to list and read Cloud PKI CAs. It is not part of the default scope set, so before you call `Import-IntuneCloudPki` directly, connect with `Connect-IntuneHydration -Scopes` and pass the Cloud PKI scopes (`DeviceManagementConfiguration.ReadWrite.All`, `DeviceManagementCloudCA.ReadWrite.All`, `LicenseAssignment.Read.All`, and `Organization.Read.All`).

---

## Installation

### Option A: PowerShell Gallery (Recommended)

Install directly from the PowerShell Gallery:

```powershell
Install-Module -Name IntuneHydrationKit -Scope CurrentUser
```

To update to the latest version:

```powershell
Update-Module -Name IntuneHydrationKit
```

### Option B: Clone from GitHub

For development or to use the latest unreleased changes:

```powershell
git clone https://github.com/jorgeasaurus/IntuneHydrationKit.git
cd IntuneHydrationKit
Import-Module ./IntuneHydrationKit.psd1
```

---

## Quick Start

The TUI is the main way to run Intune Hydration Kit. It guides you through Azure cloud, operation mode, workload targets, platform filtering, and final confirmation before any Graph write calls run. The tenant ID is discovered after browser sign-in.

Install the module, then start the guided flow:

```powershell
Install-Module -Name IntuneHydrationKit -Scope CurrentUser
Invoke-IntuneHydration
```

For the first pass, choose **Dry-run create** in the TUI and select a small workload such as Device Filters. After reviewing the summary, rerun the TUI and choose **Create** for the workloads you want to apply.

Use command-line parameters or settings files only when you need repeatable automation, service-principal or access-token authentication, custom report paths, custom report formats, or PowerShell `-WhatIf`.

---

## Interactive TUI

Run with no arguments to launch the guided console experience:

```powershell
Invoke-IntuneHydration
```

<p align="center">
  <img src="media/TUI.png" alt="Intune Hydration Kit interactive TUI" width="900">
</p>

The wizard prompts for:

- Azure cloud environment
- Operation mode: create, delete, or dry-run create
- Workload targets
- Platform filter
- Microsoft Graph consent prompt
- Verbose logging
- Final confirmation

TUI behavior:

- Authentication is interactive browser sign-in.
- Dry-run create previews the selected workload without writing to Graph.
- No workloads are selected by default.
- At least one workload must be selected before review.
- Platform defaults to `All`; choosing a specific platform clears `All`.
- Configuration is not saved to a settings file.
- Type `q` at any prompt to cancel before Graph calls run.

The TUI hands off to the same execution engine as parameter and settings-file mode, so reports, logs, safety checks, and deletion protections are identical.

---

## Automation and Settings Files

Use automation mode when the run must be repeatable or non-interactive. The full command patterns live in [docs/Invocation-Examples.md](docs/Invocation-Examples.md).

```powershell
Invoke-IntuneHydration -TenantId "your-tenant-id" -Interactive -Create -All -WhatIf
```

Use settings files only when you want reusable configuration:

```powershell
Invoke-IntuneHydration -SettingsPath ./settings.json -WhatIf
```

---

## Command-Line Parameters

Use PowerShell help for the complete, always-current parameter list:

```powershell
Get-Help Invoke-IntuneHydration -Detailed
```

### Parameter Reference

| Parameter | Purpose |
| ----------- | ------- |
| `-TenantId` | Target tenant ID |
| `-TenantName` | Optional tenant name for display |
| `-Interactive` | Use interactive browser-based authentication |
| `-ClientId` | Service principal application ID |
| `-ClientSecret` | Service principal client secret |
| `-AccessToken` | Microsoft Graph access token (`SecureString`); required with a settings file whose `authentication.mode` is `accessToken` |
| `-Environment` | Cloud environment (`Global`, `USGov`, `USGovDoD`, `Germany`, `China`) |
| `-Create` | Create configurations |
| `-Delete` | Delete kit-created configurations |
| `-Force` | Skip delete confirmation prompts |
| `-OpenIntuneBaseline` | Process OpenIntuneBaseline policies |
| `-CISBaselines` | Process bundled CIS baseline policies |
| `-AppleUpdates` | Process Apple DDM software update policies (macOS, iOS/iPadOS) |
| `-SecurityBaselines` | Process Microsoft 365 Apps and Defender for Endpoint security baselines (Windows) |
| `-EndpointPrivilegeManagement` | Process Windows Endpoint Privilege Management elevation settings and elevation rules policies |
| `-CloudPki` | Process the Cloud PKI root and issuing CA with trusted certificate and SCEP profiles (requires the Cloud PKI license) |
| `-MaintenanceWindows` | Process Windows update maintenance window policies (Windows 11 24H2 with KB5077181 or later) |
| `-ComplianceTemplates` | Process compliance templates |
| `-AppProtection` | Process app protection policies |
| `-NotificationTemplates` | Process notification templates |
| `-EnrollmentProfiles` | Process enrollment profiles |
| `-DynamicGroups` | Process dynamic groups |
| `-StaticGroups` | Process static groups |
| `-DeviceFilters` | Process device filters |
| `-ConditionalAccess` | Process Conditional Access starter pack |
| `-MobileApps` | Process mobile apps |
| `-Remediations` | Process Windows remediation script packages (device health scripts) |
| `-WindowsUpdates` | Process Windows update policies (feature updates and quality updates, including hotpatch) |
| `-All` | Enable all targets |
| `-Platform` | Filter supported resource types by platform |
| `-ReportOutputPath` | Write reports to a custom folder |
| `-ReportFormats` | Select report formats (`markdown`, `json`) |
| `-ImportPrefix` | Name prefix for the run, such as `[smokeps] `; defaults to `[IHD] ` |
| `-SettingsPath` | Use settings-file mode |
| `-WhatIf` | Preview changes without applying them |
| `-VerboseOutput` | Enable verbose logging output |
| `-Verbose` | Emit verbose diagnostics |

---

## Settings File Reference

The full settings-file structure and examples live in [docs/Invocation-Examples.md](docs/Invocation-Examples.md).

#### Selective Targets

Enable only the categories you need. See [docs/Invocation-Examples.md](docs/Invocation-Examples.md) for the JSON example.

##### Windows WinGet App Catalog

Windows mobile app hydration imports the full bundled Windows catalog by default. See [docs/Invocation-Examples.md](docs/Invocation-Examples.md) for the JSON example.

- `templateIds` narrows WinGet-backed imports to specific bundled templates.
- `remediation.enabled` defaults to `true` and creates/updates WinGet app update remediation scripts when supported.
- Generated remediations are unassigned by design; assign after review.
- Generated scripts are saved to a temp folder and listed in the summary report.
- To add another app, open a request issue or submit a PR that adds a bundled template.

### WinGet App Hydration Prerequisites

WinGet-backed Windows app hydration has a few additional prerequisites beyond Graph access:

- **App Installer / `winget.exe` on managed devices** - The generated install and uninstall wrappers call `winget.exe`. Devices need Microsoft App Installer installed so `winget.exe` can be resolved at runtime.
- **Outbound access to app sources** - WinGet installs pull vendor installers defined in the WinGet manifest. Make sure devices can reach the package download locations required by your selected templates.
- **No external packaging utility required** - The kit builds `.intunewin` content with the repo-owned cross-platform packager, so the operator machine does not need `IntuneWinAppUtil.exe`.
- **SYSTEM bootstrap** - When WinGet is missing, the generated scripts install App Installer under `%ProgramFiles%\IntuneHydrationKit\WinGet`. On ARM64 they prefer the native ARM64 App Installer and VC++ runtime, with x64 as fallback. Concurrent SYSTEM runs serialize on `%ProgramFiles%\IntuneHydrationKit\WinGetBootstrap.lock`. Downloaded installers are used only when `Get-AuthenticodeSignature` reports a valid signature from Microsoft Corporation.

| Display name | Publisher | Package identifier |
|---|---|---|
| 7-Zip | Igor Pavlov | `7zip.7zip` |
| Cursor | Anysphere | `Anysphere.Cursor` |
| Claude | Anthropic, PBC | `Anthropic.Claude` |
| Claude Code | Anthropic PBC | `Anthropic.ClaudeCode` |
| Docker Desktop | Docker Inc. | `Docker.DockerDesktop` |
| Everything | voidtools | `voidtools.Everything` |
| Foxit PDF Reader | Foxit Software Inc. | `Foxit.FoxitReader` |
| Git for Windows | The Git Development Community | `Git.Git` |
| GitHub Desktop | GitHub, Inc. | `GitHub.GitHubDesktop` |
| Google Chrome | Google LLC | `Google.Chrome` |
| Greenshot | Greenshot | `Greenshot.Greenshot` |
| Microsoft Edge | Microsoft Corporation | `Microsoft.Edge` |
| PowerToys | Microsoft Corporation | `Microsoft.PowerToys` |
| Microsoft Teams | Microsoft Corporation | `Microsoft.Teams` |
| Mozilla Firefox | Mozilla | `Mozilla.Firefox` |
| Notepad++ | Don Ho | `Notepad++.Notepad++` |
| Notion | Notion Labs Inc. | `Notion.Notion` |
| Power BI Desktop | Microsoft Corporation | `Microsoft.PowerBI` |
| PsTools Suite | Sysinternals | `Microsoft.Sysinternals.PsTools` |
| PuTTY | Simon Tatham | `PuTTY.PuTTY` |
| ShareX | ShareX Team | `ShareX.ShareX` |
| Slack | Slack Technologies Inc. | `SlackTechnologies.Slack` |
| TreeSize Free | JAM Software | `JAMSoftware.TreeSize.Free` |
| Visual Studio Code | Microsoft Corporation | `Microsoft.VisualStudioCode` |
| VLC media player | VideoLAN | `VideoLAN.VLC` |
| Windows App | Microsoft Corp. | `Microsoft.WindowsApp` |
| Windows Terminal | Microsoft Corporation | `Microsoft.WindowsTerminal` |
| WinSCP | Martin Prikryl | `WinSCP.WinSCP` |
| Zoom Workplace | Zoom Communications, Inc. | `Zoom.Zoom` |

#### Platform Filtering

Filter imports by platform to only import resources for specific operating systems:

See [docs/Invocation-Examples.md](docs/Invocation-Examples.md) for the JSON examples and the list of affected resources.

## Safety Features

### Hydration Marker

Most objects created by this kit are identified by two markers:

1. **Name prefix:** `[IHD]` prepended to the display name (e.g., `[IHD] Windows - Default Compliance`)
2. **Description marker:**

```plaintext
Imported by Intune Hydration Kit
```

Mobile apps and WinGet apps are the notable exceptions to prefixing: they append ` - [IHD]` to their template display names and rely on the hydration marker (plus WinGet ownership metadata for WinGet apps) for safe cleanup.

These markers are used to:

- Identify objects created by this tool at a glance
- Prevent deletion of manually-created objects
- Enable safe cleanup operations

### Conditional Access Protection

Conditional Access policies receive additional protection:

- **Always created in `disabled` state** - Never automatically enabled
- **Deletion requires disabled state** - Cannot delete enabled CA policies
- **Manual review required** - You must manually enable policies after review
- **Emergency access account exclusions** - Before switching any policy to report-only or enabled, exclude your tenant's emergency access (break-glass) accounts or break-glass exclusion group under **Users > Exclude**. All-user templates such as `Require compliant device` and `Require app protection policy` exclude only the built-in `Directory Synchronization Accounts` role (`d29b2b05-8046-44ba-8758-1e26182fcf32`) because emergency access account object IDs are tenant-specific.
- **Compliance and app protection prerequisites** - Before enabling `Require compliant device`, ensure Intune device compliance policies are assigned and devices report compliant. Before enabling `Require app protection policy`, assign Intune App Protection Policies (such as the iOS and Android templates in `Templates/AppProtection/`) and ensure mobile devices have the required broker app (Microsoft Authenticator on iOS, Intune Company Portal on Android). This template uses the `compliantApplication` (`Require app protection policy`) grant control on iOS and Android because Microsoft retired the legacy `approvedApplication` (`Require approved client app`) control to read-only on June 30, 2026.

### WhatIf Support (Preview Mode)

For normal interactive use, choose **Dry-run create** in the TUI. For automation, use PowerShell `-WhatIf` in parameter or settings-file mode:

```powershell
# Parameter mode
./Invoke-IntuneHydration.ps1 -TenantId "guid" -Interactive -Create -All -WhatIf

# Settings file mode
./Invoke-IntuneHydration.ps1 -SettingsPath ./settings.json -WhatIf
```

---

## Output and Reports

### Console Output

The run shows real-time status (`Created`, `Skipped`, `Deleted`, warnings) and ends with an elapsed-time summary.

```plaintext
---------------- Summary ----------------
Created: 12 | Updated: 3 | Deleted: 0 | Skipped: 8 | Failed: 0
Elapsed: 00:04:27
Reports: /tmp/IntuneHydrationKit/Reports/Hydration-Summary.md
JSON:    /tmp/IntuneHydrationKit/Reports/Hydration-Summary.json
----------------------------------------
```

### Log Files

Detailed logs are written to an OS-appropriate temp directory:

| OS | Log Path |
| ---- | ---------- |
| Windows | `$env:TEMP\IntuneHydrationKit\Logs\` |
| macOS | `/var/folders/.../IntuneHydrationKit/Logs/` |
| Linux | `/tmp/IntuneHydrationKit/Logs/` |

```plaintext
hydration-20241127-143052.log
```

### Summary Reports

After each run, reports are generated in the OS temp directory (same location as logs):

| OS | Reports Path |
| ---- | -------------- |
| Windows | `$env:TEMP\IntuneHydrationKit\Reports\` |
| macOS | `/var/folders/.../IntuneHydrationKit/Reports/` |
| Linux | `/tmp/IntuneHydrationKit/Reports/` |

- `Hydration-Summary.md` - Human-readable report
- `Hydration-Summary.json` - Machine-readable report

You can specify a custom output path using the `-ReportOutputPath` parameter or `reporting.outputPath` in settings.

---

## Troubleshooting

### Common Issues

#### "The term 'Invoke-MgGraphRequest' is not recognized"

```powershell
# Install required modules
Install-Module Microsoft.Graph.Authentication -Force
```

#### "Insufficient privileges"

- Use a Global Administrator account for Intune imports; PIM-elevated or non-Global Administrator accounts can be rejected by Intune Graph APIs
- Check that all required Graph permissions are consented

#### "No active Intune license found"

- Verify Intune licenses are assigned in the tenant
- Check for INTUNE_A, INTUNE_EDU, INTUNE_SMBIZ, or EMSPREMIUM

#### Objects not being deleted

- Verify the object has the `"Imported by Intune Hydration Kit"` marker; many resource types also use the `[IHD]` name prefix, while mobile apps and WinGet apps append ` - [IHD]`
- For CA policies, ensure the policy is in `disabled` state

#### "Scope tag deleted" on CIS Edge policies

Tenants hydrated with 1.4.1 or earlier have 80 `CISv3 - EDGE - L1` policies that reference a scope tag ID (`2`) from the template source tenant. Updating the module fixes new imports but skips policies that already exist. Repair them in place with 1.4.3 or later:

```powershell
# Reading scope tags needs one extra permission that hydration itself does not use
Connect-IntuneHydration -TenantId <tenant> -Interactive -Scopes 'DeviceManagementConfiguration.ReadWrite.All', 'DeviceManagementRBAC.Read.All'

# Preview, then apply
Repair-IntuneBaselineScopeTag -WhatIf
Repair-IntuneBaselineScopeTag
```

- Only kit-created Settings Catalog policies are touched, and only `roleScopeTagIds` changes; settings and assignments are preserved
- Scope tag IDs missing from the tenant are removed; policies left with none fall back to the Default scope tag (`0`)
- If your tenant has its own scope tag with ID `2`, the command cannot tell it apart from a deliberate tag; add `-StaleScopeTagId 2` to remove it from kit-created policies

## Project Structure

```plaintext
├── Public/                        # 23 public functions; 28 exported commands
├── Private/                       # 210 internal helpers
├── Templates/                     # Bundled import templates
│   ├── AppleUpdates/
│   ├── AppProtection/
│   ├── Certificates/
│   ├── CISBaselines/
│   ├── Compliance/
│   ├── ConditionalAccess/
│   ├── DynamicGroups/
│   ├── EndpointPrivilegeManagement/
│   ├── Enrollment/
│   ├── Filters/
│   ├── MaintenanceWindows/
│   ├── MobileApps/
│   ├── Notifications/
│   ├── OpenIntuneBaseline/
│   ├── Remediations/
│   ├── SecurityBaselines/
│   ├── StaticGroups/
│   └── WindowsUpdates/
├── Tests/                         # 153 Pester test files
├── docs/                          # MkDocs and PlatyPS reference docs
└── scripts/                       # Maintenance and assignment helpers
```

---

## Weekly Tenant Smoke Test

Every Monday at 11:23 UTC, `.github/workflows/tenant-smoke.yml` creates and deletes every template of this module and of the [web app](https://github.com/jorgeasaurus/IntuneHydrationKit-WebApp) in a dedicated dev tenant. It signs in with a GitHub OIDC federated credential, so no secret is stored. Each tool uses its own prefix (`[smokeps] `, `[smokeweb] `) with strict matching, so the run never sees, changes or deletes an object it did not create. A sweep and an inventory compare after every slice prove that no smoke object is left and no other object changed.

Outcomes are checked against `smoke/expected-outcomes.json`, and the two tools are compared per template. A red run opens or updates the issue "Weekly tenant smoke test failing"; a green run closes it. The design and the result format are in [`smoke/README.md`](smoke/README.md).

---

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for a detailed history of changes.

---

## Acknowledgments

- [OpenIntuneBaseline](https://github.com/SkipToTheEndpoint/OpenIntuneBaseline) by SkipToTheEndpoint (licensed under GNU GPL v3; upstream license preserved in `Templates/OpenIntuneBaseline/IOS/LICENSE.txt`) - Original community-driven Intune security baselines (this kit uses a [maintained fork](https://github.com/jorgeasaurus/OpenIntuneBaseline) for stability; bundled iOS v1.0 beta templates are pinned to upstream commit `1cca2509f5d50ae9fcaa651c0aaf27dd82b827cb` on `ios-v1.0-beta`)
- [IntuneBaselines](https://github.com/jorgeasaurus/IntuneBaselines) by jorgeasaurus - Source repository for the bundled CIS benchmark-derived policy content included with this kit
- Microsoft Graph PowerShell SDK team

---

## Disclaimer

This tool is provided "as-is" without warranty of any kind. Always test in a non-production environment first. The authors are not responsible for any unintended changes to your Intune tenant. Review all configurations before enabling in production.
