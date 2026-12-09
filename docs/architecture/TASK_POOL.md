# Optimization Task Pool

Status values: `pending`, `in_progress`, `done`, `deferred`, `pending_confirmation`.

## Active High-Value Tasks

| ID | Batch | Status | Summary |
|---|---|---|---|
| M-01 | 1 | pending | Delete dead functions (`Add-HydrationStepResults.ps1`, `Deduplicate-HydrationDeleteCandidates.ps1`, `Select-WinGetPackageInstaller.ps1`) and dead module state (`$script:GraphEnvironment`, `$script:LogPath`, `$script:HydrationSessionId`). |
| M-02 | 1 | pending | Add `Get-HydrationModuleRoot` and fix all four broken 2-level `Split-Path` module-root fallbacks; wrap `$script:ImportPrefix`/`$script:StrictImportPrefix` in `try/finally` in `Invoke-IntuneHydration`; reset generated-script state per run. |
| M-03 | 1 | pending | Fix strict-prefix case-sensitivity in `Select-HydrationExistingMatch` and importer maps, fix `Get-MobileAppTemplateNameSet` HashSet unrolling bug, fix empty-prefix coercion in `Import-IntuneEnrollmentProfile`, fix hardcoded commercial Graph URI in `New-IntuneStaticGroup`, fix Markdown summary format check, and add `options.forceConsent` to `settings.schema.json`. |
| M-04 | 2 | pending | Unify Graph error unwrapping and parsing (`Get-GraphErrorDetail`, `Get-GraphErrorMessage`, `Get-HydrationGraphAccessIssue`, `Invoke-HydrationGraphRequest`), unify `Retry-After` and status-code extraction (`Get-GraphStatusCode`), unify JWT payload decoding (`ConvertFrom-HydrationJwtPayload`), unify `beta/subscribedSkus` license queries (skipping CA delete), and fold `Remove-ODataAnnotationProperty` into `Remove-ReadOnlyGraphProperties`. |
| M-05 | 3 | pending | Extract shared baseline context and payload builders (`Resolve-HydrationBaselineContext`, `ConvertTo-HydrationBaselinePayload`) for `Import-IntuneBaseline` and `Import-CISBaseline`, remove redundant OData loops and stale help comments, remove dead `$existingByName` in `Import-IntuneCompliancePolicy`, reuse `Test-GraphResourceExists` in `Import-IntuneNotificationTemplate`, reuse `Get-MobileAppTemplateNameSet` in `Import-IntuneWinGetApp`, hoist duplicate remediation query in `Sync-IntuneWinGetProactiveRemediation`, and align `Send-IntuneWinAzureStorageChunkedUpload` with WebApp upload relay semantics. |
| M-06 | 4 | pending | Fix all real PSScriptAnalyzer warnings in `Public/`, `Private/`, and `IntuneHydrationKit.build.ps1`; create shared `PSScriptAnalyzerSettings.psd1`; fix `build.ps1` exclusion bug and add `Task ExportSync`; deduplicate `scripts/Set-*.ps1` into `scripts/AssignmentHelpers.ps1`; fix cross-platform path bug and dead code in `scripts/New-MobileAppTemplate.ps1`; sync missing `.PARAMETER CISBaselines` help text in `Public/Orchestration/Invoke-IntuneHydration.ps1`. |
| M-07 | 5 | pending | Add `Tests/Architecture.Tests.ps1` enforcing approved verbs, zero orphan `Private/` functions, sovereign-cloud Graph URIs, valid nested module-root resolution, zero critical analyzer warnings in module code, export sync, and catalog manifest parity; run independent review; bump module version (`1.4.3` -> `1.4.4`); pass full `Invoke-Build -Task CI`. |

## Pending Confirmation (Requires Product Decision or Breaking Contract Review)

| ID | Area | Decision Needed |
|---|---|---|
| PC-01 | `Private/Auth/Get-HydrationGraphScopes.ps1` + `Templates/catalog.manifest.json` | `DeviceManagementManagedDevices.ReadWrite.All` is advertised in default scopes and `catalog.manifest.json` (synced to WebApp), but zero workloads request or call `managedDevices`. Confirm whether to remove it from the published scope contract. |
| PC-02 | `Private/WinGet/Get-WinGetDetectionScriptContent.ps1` | Module detection scripts currently include `Install-WinGetSystemBootstrap` and throw when `winget.exe` is missing, whereas WebApp omits bootstrap on detect and falls back to registry checks. Confirm whether to align module detection scripts with WebApp. |
| PC-03 | `Templates/MobileApps/Windows/WinGet/Apps/*.json` vs WebApp | Four machine-scope templates (`claude-code`, `greenshot`, `pstools`, `winscp`) are marked `offered: false` in WebApp; WebApp also ships Autopilot Branding customization and WinGet version pinning not present in the module. Confirm product parity roadmap. |
| PC-04 | `IntuneHydrationKit.psd1` exported `Private/` helpers | Five `Private/` functions (`Get-GraphErrorMessage`, `Get-ObfuscatedTenantId`, `Get-ResultSummary`, `New-HydrationResult`, `Test-HydrationKitObject`) are exported publicly without PlatyPS docs. Confirm whether to promote them to `Public/` or keep them internal in the next major release. |
| PC-05 | `Private/WinGet/ConvertTo-IntuneWinRequirementRule.ps1` & `ConvertTo-IntuneWinDetectionRule.ps1` | Requirement rules and MSI/Registry/File detection branches are unreachable from `Import-IntuneWinGetApp`. Confirm whether to delete them or keep them for future general Win32 app support. |
| PC-06 | `.github/workflows/tenant-smoke.yml` & `.github/workflows/ci.yml` | Consolidating duplicated smoke workflow jobs (~450 LOC) and scoping/pinning CI workflow permissions and action SHAs modifies GitHub Actions behavior. Confirm workflow changes separately. |
