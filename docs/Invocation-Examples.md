# Invocation Examples

## Parameter Mode

### Available Parameters

Use `Get-Help Invoke-IntuneHydration -Detailed` for the live source of truth. The table below lists the full parameter surface for parameter mode.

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

### Preview First

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -All `
    -WhatIf
```

### Run Specific Targets

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -ComplianceTemplates `
    -DynamicGroups `
    -DeviceFilters
```

### Platform-Specific Run

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -All `
    -Platform Windows, macOS
```

### All Minus CIS Baseline

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -OpenIntuneBaseline `
    -AppleUpdates `
    -SecurityBaselines `
    -EndpointPrivilegeManagement `
    -MaintenanceWindows `
    -ComplianceTemplates `
    -AppProtection `
    -NotificationTemplates `
    -EnrollmentProfiles `
    -DynamicGroups `
    -StaticGroups `
    -DeviceFilters `
    -ConditionalAccess `
    -MobileApps `
    -Remediations `
    -WindowsUpdates `
    -CloudPki
```

Remove `-CloudPki` to skip Cloud PKI. On a tenant with the Cloud PKI license, this run creates a root and an issuing CA. The issuing CA can be deleted only after you revoke it in the Intune admin center, and the root CA only after its issuing CAs are gone.

### Service Principal Authentication

```powershell
$secret = ConvertTo-SecureString "your-secret" -AsPlainText -Force

Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -ClientId "app-id" `
    -ClientSecret $secret `
    -Create `
    -All
```

### Access Token Authentication

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -AccessToken $token `
    -Create `
    -DeviceFilters
```

### Windows Mobile Apps Only

```powershell
Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -MobileApps `
    -Platform Windows `
    -WhatIf

Invoke-IntuneHydration `
    -TenantId "your-tenant-id" `
    -Interactive `
    -Create `
    -MobileApps `
    -Platform Windows
```

## Settings File Mode

### Create the File

```powershell
Copy-Item settings.example.json settings.json
```

### Preview and Run

```powershell
Invoke-IntuneHydration `
    -SettingsPath ./settings.json `
    -WhatIf

Invoke-IntuneHydration `
    -SettingsPath ./settings.json
```

### Settings File Details

Supported authentication methods:

| Method        | Use Case             | Requirements                        |
| ------------- | -------------------- | ----------------------------------- |
| Interactive   | Manual runs, testing | Global Administrator recommended    |
| Client Secret | Automation, CI/CD    | App registration with client secret |
| Access Token  | Pipelines with a federated credential | Token passed with `-AccessToken`; never stored in the settings file |

For community support, run interactive hydration with a Global Administrator account. PIM-elevated or non-Global Administrator accounts can fail Intune Graph authorization even when Graph scopes are present because Intune performs its own service authorization after Graph authentication.

Interactive (recommended for manual runs):

```json
"authentication": {
    "mode": "interactive",
    "environment": "Global"
}
```

Client Secret (recommended for automation):

```json
"authentication": {
    "mode": "clientSecret",
    "clientId": "00000000-0000-0000-0000-000000000000",
    "clientSecret": "your-client-secret-value",
    "environment": "Global"
}
```

Access Token (token supplied on the command line, not in the file):

```json
"authentication": {
    "mode": "accessToken",
    "environment": "Global"
}
```

```powershell
Invoke-IntuneHydration -SettingsPath ./settings.json -AccessToken $token
```

Store client secrets securely (for example, Azure Key Vault or environment-injected values).

Supported cloud environments:

| Environment | Description                       |
| ----------- | --------------------------------- |
| `Global`    | Commercial/Public cloud (default) |
| `USGov`     | US Government (GCC High)          |
| `USGovDoD`  | US Government (DoD)               |
| `Germany`   | Germany sovereign cloud           |
| `China`     | China sovereign cloud (21Vianet)  |

Operation modes:

| Option   | Description                                          |
| -------- | ---------------------------------------------------- |
| `dryRun` | Preview changes without applying (same as `-WhatIf`) |
| `create` | Create new configurations                            |
| `delete` | Delete existing kit-created configurations           |
| `force`  | Skip confirmation prompt when running delete mode    |

Create mode:

```json
"options": {
    "create": true,
    "delete": false
}
```

Delete mode:

```json
"options": {
    "create": false,
    "delete": true,
    "force": false
}
```

### Selective Targets

Enable only the categories you need:

```json
"imports": {
    "openIntuneBaseline": true,
    "cisBaselines": true,
    "appleUpdates": true,
    "securityBaselines": true,
    "endpointPrivilegeManagement": true,
    "cloudPki": false,
    "maintenanceWindows": true,
    "complianceTemplates": true,
    "appProtection": true,
    "notificationTemplates": true,
    "enrollmentProfiles": true,
    "dynamicGroups": true,
    "staticGroups": true,
    "deviceFilters": true,
    "conditionalAccess": true,
    "mobileApps": true,
    "remediations": true,
    "windowsUpdates": true
}
```

### Windows WinGet App Catalog

Windows mobile app hydration imports the full bundled Windows catalog by default:

```json
"mobileApps": {
    "templateIds": [],
    "remediation": {
        "enabled": true
    }
}
```

Only bundled WinGet templates are supported. To add another app, open a request issue or submit a PR that adds the template.

### Platform Filtering

```json
"platforms": ["Windows", "macOS"]
```

**Available platforms:** `Windows`, `macOS`, `iOS`, `Android`, `Linux`, `All`

**Default:** `["All"]` (imports resources for all platforms)

**Affected resources:**

- Dynamic Groups
- Static Groups
- Device Filters
- OpenIntuneBaseline policies
- CIS baseline policies
- Apple software update policies
- Security baselines
- Endpoint Privilege Management policies
- Maintenance windows
- Compliance policies
- App Protection policies
- Enrollment Profiles
- Mobile Apps
- Windows Remediations
- Windows Updates
- Cloud PKI certificate profiles

**Cross-platform resources (not filtered on create; skipped on a platform-scoped delete):**

- Conditional Access policies
- Notification Templates

**Examples:**

```json
// Windows-only deployment
"platforms": ["Windows"]

// Windows and macOS
"platforms": ["Windows", "macOS"]

// Mobile platforms only
"platforms": ["iOS", "Android"]

// All platforms (default)
"platforms": ["All"]
```

### Minimal Settings Example

```json
{
  "tenant": {
    "tenantId": "your-tenant-id-here",
    "tenantName": "yourtenant.onmicrosoft.com"
  },
  "authentication": {
    "mode": "interactive"
  },
  "options": {
    "dryRun": false,
    "create": true,
    "delete": false,
    "force": false
  }
}
```

### Debug Mode

Enable verbose logging in settings:

```json
"options": {
    "verbose": true
}
```

## Cloned Repository

Use the same commands above with the wrapper script:

```powershell
./Invoke-IntuneHydration.ps1
```

## WinGet App Templates

By default, `mobileApps` with `Windows` imports the full bundled Windows catalog. To import only specific bundled WinGet-backed apps, provide template IDs:

```json
{
  "imports": {
    "mobileApps": true
  },
  "mobileApps": {
    "templateIds": ["google-chrome", "visual-studio-code"]
  },
  "platforms": ["Windows"]
}
```

Leave `mobileApps.templateIds` empty, or omit `mobileApps`, to import the full catalog. Use `mobileApps.presetId` to import a bundled preset such as `starter-pack` or `mobile-apps`. New apps should be requested in an issue or added by PR.