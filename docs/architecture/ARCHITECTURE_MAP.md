# Architecture Map and Entropy Baseline

Baseline commit: `a2557eb` (`origin/main`, module version `1.4.3`).
Target branch: `refactor/architecture-governance`.

## 1. System Architecture Overview

IntuneHydrationKit is a PowerShell 7+ module (`IntuneHydrationKit.psd1` / `IntuneHydrationKit.psm1`) that bootstraps Microsoft Intune tenants through Microsoft Graph (`Invoke-MgGraphRequest` via `Microsoft.Graph.Authentication`).

### Module Layer Boundaries

```
Invoke-IntuneHydration.ps1 (Repo root compatibility wrapper)
  -> Public/Orchestration/ (Run orchestrator)
  -> Public/{Authentication,Baselines,Configuration,Groups,Imports,Logging,Orchestration}/ (23 public functions; 28 exported commands)
  -> Private/
       Private/Baselines/, Private/Groups/, Private/Imports/, Private/MobileApps/, Private/WinGet/, Private/Tui/
       Private/Hydration/ (Run results, markers, naming, delete resolution, summaries)
       Private/Templates/ (Template discovery and display name sets)
       Private/Configuration/ (Settings schema and execution resolution)
       Private/Graph/ (Graph HTTP transport, batching, pagination, error parsing)
       Private/Auth/ (MSAL/OAuth, scopes, JWT parsing, license probes)
       Private/Utilities/ (Pure helpers: deep copy, read-only property stripping)
  -> Templates/ (Bundled JSON templates and catalog.manifest.json)
```

## 2. Baseline Entropy Findings (`a2557eb`)

- **Dead code**:
  - `Private/Hydration/Add-HydrationStepResults.ps1` (0 callers, 0 tests)
  - `Private/Hydration/Deduplicate-HydrationDeleteCandidates.ps1` (0 production callers, unapproved verb `Deduplicate`)
  - `Private/WinGet/Select-WinGetPackageInstaller.ps1` (0 callers, 0 tests)
  - Dead write-only module state: `$script:GraphEnvironment`, `$script:LogPath`, `$script:HydrationSessionId`
  - Dead `$existingByName` table in `Public/Imports/Import-IntuneCompliancePolicy.ps1`
- **Active bugs**:
  - `$script:ImportPrefix` and `$script:StrictImportPrefix` mutate in `Invoke-IntuneHydration.ps1` without `try/finally` restoration.
  - `Private/Hydration/Select-HydrationExistingMatch.ps1` uses case-insensitive `-eq` in strict prefix mode; six importers use `@{}` instead of `New-HydrationNameTable`.
  - `Private/MobileApps/Get-MobileAppTemplateNameSet.ps1` unrolls `HashSet[string]` on return without a unary comma.
  - Four nested files (`Invoke-IntuneHydration.ps1`, `Get-HydrationSettingsSchema.ps1`, `Import-IntuneBaseline.ps1`, `Import-CISBaseline.ps1`) use single-level `Split-Path $PSScriptRoot -Parent`, resolving to `Public/` or `Private/` instead of the module root.
  - `Public/Groups/New-IntuneStaticGroup.ps1` hardcodes `https://graph.microsoft.com` instead of `Get-HydrationGraphEnvironmentInfo`.
  - `Private/Hydration/Write-HydrationExecutionSummary.ps1` writes Markdown even when `reporting.formats` requests JSON only.
  - `Public/Imports/Import-IntuneEnrollmentProfile.ps1` coerces empty `$script:ImportPrefix` to `'[IHD] '`, breaking Device Preparation group assignment when the prefix is empty.
- **PSScriptAnalyzer baseline**: 0 errors, 202 warnings (including `PSAvoidAssignmentToAutomaticVariable`, `PSUseApprovedVerbs`, `PSShouldProcess`, `PSUseCmdletCorrectly`, `PSReviewUnusedParameter`, and `PSAvoidUsingCmdletAliases`).
- **Build exclusion bug**: `IntuneHydrationKit.build.ps1` uses `$_.FullName.StartsWith($ep)` without a directory separator, silently excluding `build.ps1` from PSScriptAnalyzer.

## 3. Parity Contract with `IntuneHydrationKit-WebApp`

- `Templates/catalog.manifest.json` (`scripts/Update-TemplateCatalogManifest.ps1`) publishes `moduleVersion`, `importKeys`, `graphScopes`, `win32Upload`, and template file hashes.
- `Private/WinGet/Send-IntuneWinAzureStorageChunkedUpload.ps1` must match WebApp's `app/api/win32-upload/route.ts` retry and HTTP semantics (skip non-429 4xx retries, honor `Retry-After` on 429/503, URL-encode Base64 `blockid`, send `application/xml; charset=UTF-8` on `comp=blocklist`).
- `IntuneHydrationKit.psd1` and `IntuneHydrationKit.psm1` exports must match (`scripts/Sync-PublicFunctionExports.ps1`).
