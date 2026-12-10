# Architecture Governance Progress Log

Worktree: `/tmp/ihk-module-arch-governance`
Branch: `refactor/architecture-governance` (rebased onto `origin/dev` at `77ef7b9`, version `1.5.2` -> `1.5.3`)

## Baseline (2026-12-09)

- `Invoke-Build -Task Analyze`: 0 errors, 202 warnings
- `Invoke-Build -Task Test`: PASS (1,884 passed, 0 failed, 3 skipped)
- `Invoke-Build -Task CatalogManifest`: PASS
- Source footprint: 22,419 LOC across `Public/`, `Private/`, `scripts/`, and `smoke/`
- Dead private functions: 3 (`Add-HydrationStepResults`, `Deduplicate-HydrationDeleteCandidates`, `Select-WinGetPackageInstaller`)
- Unapproved verbs: 1 (`Deduplicate-HydrationDeleteCandidates`)

## Completed Batches

- **Batch 0 (`549e24a`)**: Created architecture map ([ARCHITECTURE_MAP.md](ARCHITECTURE_MAP.md)), task pool ([TASK_POOL.md](TASK_POOL.md)), progress log ([PROGRESS.md](PROGRESS.md)), and ADR-0001 ([ADR-0001-module-boundaries-and-state.md](adr/ADR-0001-module-boundaries-and-state.md)).
- **Batch 1 (`893c5ea`)**: Deleted 3 dead private functions and 3 write-only `$script:` variables; added `Get-HydrationModuleRoot` and `Get-HydrationImportPrefix`; fixed strict-prefix case sensitivity, `Get-MobileAppTemplateNameSet` unrolling, sovereign-cloud Graph URI in `New-IntuneStaticGroup`, Markdown report gating, and `settings.schema.json` `options.forceConsent`; recorded [ADR-0002](adr/ADR-0002-module-state-and-strict-prefix.md).
- **Batch 2 (`3ddeff8`)**: Extracted `Resolve-GraphErrorRecord`, `ConvertFrom-HydrationJwtPayload`, and `Get-HydrationEnabledServicePlan`; extended `Get-HydrationBatchRetryAfterSeconds` and `Remove-ReadOnlyGraphProperties` (`-ODataAnnotationsOnly`); deleted `Remove-ODataAnnotationProperty`; skipped Premium P2 query during Conditional Access deletes; recorded [ADR-0003](adr/ADR-0003-canonical-graph-and-auth-helpers.md).
- **Batch 3 (`a7d098a`)**: Extracted `Resolve-HydrationBaselineContext` and `ConvertTo-HydrationBaselinePayload` for `Import-IntuneBaseline` and `Import-CISBaseline`; cleaned dead code and duplicated 404/remediation/template-name checks; aligned `Send-IntuneWinAzureStorageChunkedUpload` with WebApp upload relay semantics; recorded [ADR-0004](adr/ADR-0004-baseline-and-win32-parity.md).
- **Batch 4 (`4e44193`)**: Eliminated all critical PSScriptAnalyzer warnings in `Public/`, `Private/`, and `IntuneHydrationKit.build.ps1`; added root `PSScriptAnalyzerSettings.psd1` and `ExportSync` CI task; deduplicated `scripts/Set-*.ps1` into `scripts/AssignmentHelpers.ps1` with assignment pagination; fixed `scripts/New-MobileAppTemplate.ps1`; recorded [ADR-0005](adr/ADR-0005-scripts-and-build-hygiene.md).
- **Batch 5 (this commit)**: Added AST-enforced `Tests/Architecture.Tests.ps1`, ran independent adversarial code review (fixed 1 Blocker + 5 Important + 3 Minor findings), bumped module version `1.5.2` -> `1.5.3`, synced `Templates/catalog.manifest.json`, and verified full `Invoke-Build -Task CI`.

## Final Verification (2026-12-09)

- `Invoke-Build -Task CI` (`Analyze`, `ExportSync`, `Test`, `CatalogManifest`, `Build`): **PASS** (7 tasks, 0 errors)
- `PSScriptAnalyzer`: 0 errors, 0 critical warnings in `Public/`, `Private/`, and `IntuneHydrationKit.build.ps1`
- `Pester`: Full suite PASS (includes 8 AST-enforced architecture contract tests in `Tests/Architecture.Tests.ps1`)
- `Templates/catalog.manifest.json`: synced to `moduleVersion: 1.5.3` (984 files)
- `Test-ModuleManifest`: `IntuneHydrationKit v1.5.3` validated
