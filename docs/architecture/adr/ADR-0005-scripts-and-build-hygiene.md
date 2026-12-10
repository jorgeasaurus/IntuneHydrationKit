# ADR-0005: Analyzer Hygiene, Script Deduplication, and Build Gates

- **Status**: Accepted
- **Date**: 2026-12-09

## Context

Eight real PSScriptAnalyzer warnings remained in `Public/` and `Private/` (shadowed `$PSCmdlet`/`$WhatIfPreference` parameters, `PSAvoidShouldContinueWithoutForce`, `PSShouldProcess`, `PSUseCmdletCorrectly`, and `PSReviewUnusedParameter` on closure-captured parameters). `scripts/Set-AllAppsRequiredOnAllDevices.ps1` and `scripts/Set-WindowsAppsAvailableToAllUsers.ps1` duplicated over 110 lines of assignment Graph logic without pagination on `assignments`. `IntuneHydrationKit.build.ps1` duplicated `-Path` and `-Recurse` in splatted analyzer parameters, used prefix matching without a trailing directory separator, and lacked a dedicated `ExportSync` task in `CI`.

## Decision

1. Rename shadowed `$PSCmdlet` parameters to `$CommandRuntime` in `Test-HydrationOperationSettings`, `Remove-HydrationComplianceScript`, and `Remove-IntuneWinGetApps` (plus `$Force` with `[Alias('ForceDelete')]` and `$WhatIfEnabled`).
2. Pass parameters explicitly to nested helpers in `Get-HydrationDeleteCandidates` and bind `$ODataAnnotationsOnly.IsPresent` at top level in `Remove-ReadOnlyGraphProperties`.
3. Move shared mobile-app assignment helpers (with paginated `Get-MobileAppAssignment`) into `scripts/AssignmentHelpers.ps1` and add dot-source guards to both assignment scripts; remove dead `Get-StoreAppIcon`, fix backslash path join, and replace `WebClient` with `Invoke-WebRequest` in `scripts/New-MobileAppTemplate.ps1`.
4. Add root `PSScriptAnalyzerSettings.psd1` and update `IntuneHydrationKit.build.ps1` to use it, enforce directory-boundary path exclusion, and run `ExportSync` inside `Task CI`.
