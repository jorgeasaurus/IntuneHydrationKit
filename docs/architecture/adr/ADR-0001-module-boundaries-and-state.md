# ADR-0001: PowerShell Module Boundaries, State Discipline, and Export Governance

- **Status**: Accepted
- **Date**: 2026-12-09

## Context

`IntuneHydrationKit` loads all `.ps1` files under `Private/` and `Public/` into one module scope. Without automated architecture tests, dead `Private/` functions, unapproved verbs, hardcoded commercial Graph URLs, broken relative module-root lookups, and unguarded `$script:` mutations entered the codebase.

## Decision

1. Every `Public/` and `Private/` function must use an approved PowerShell verb (`Get-Verb`).
2. Every `Private/` function must have at least one caller in `Public/`, `Private/`, `IntuneHydrationKit.psm1`, or `scripts/`. Delete orphan helpers instead of keeping unused code.
3. Resolve the module root through `Get-HydrationModuleRoot` instead of ad-hoc `Split-Path $PSScriptRoot -Parent` chains.
4. Resolve Microsoft Graph endpoints through `Get-HydrationGraphEnvironmentInfo` instead of hardcoding `https://graph.microsoft.com`.
5. Restore any per-run `$script:` overrides (`$script:ImportPrefix`, `$script:StrictImportPrefix`) in a `finally` block.
6. Keep `IntuneHydrationKit.psd1`, `IntuneHydrationKit.psm1`, and `Templates/catalog.manifest.json` synchronized through automated build tasks and Pester tests.

## Enforcement

`Tests/Architecture.Tests.ps1` and `IntuneHydrationKit.build.ps1` (`Analyze`, `ExportSync`, `CatalogManifest`, `Test`) enforce these rules on every CI run.
