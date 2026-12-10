# ADR-0002: Module State Lifecycle and Strict-Prefix Case Sensitivity

- **Status**: Accepted
- **Date**: 2026-12-09

## Context

`Invoke-IntuneHydration` mutated `$script:ImportPrefix` and `$script:StrictImportPrefix` without restoring previous values on completion or error. Three write-only `$script:` variables (`$script:GraphEnvironment`, `$script:LogPath`, `$script:HydrationSessionId`) remained in `IntuneHydrationKit.psm1`. Generated script path state persisted across runs in one session.

In addition, `Select-HydrationExistingMatch` used case-insensitive `-eq` in strict prefix mode, six importers built prefetch maps with case-insensitive `@{}` instead of `New-HydrationNameTable`, and `Get-MobileAppTemplateNameSet` returned its `HashSet[string]` without a unary comma.

## Decision

1. Delete dead functions (`Add-HydrationStepResults`, `Deduplicate-HydrationDeleteCandidates`, `Select-WinGetPackageInstaller`) and dead `$script:` variables (`$script:GraphEnvironment`, `$script:LogPath`, `$script:HydrationSessionId`).
2. Add `Get-HydrationModuleRoot` and `Get-HydrationImportPrefix` under `Private/Hydration/`.
3. Restore `$script:ImportPrefix` and `$script:StrictImportPrefix` in `Invoke-IntuneHydration` on unhandled errors (while preserving post-run inspection after normal completion), and reset `$script:GeneratedScriptsPath` and `$script:GeneratedScriptsNoticeWritten` inside `Initialize-HydrationLogging`.
4. Use `-ceq` in `Select-HydrationExistingMatch` when `$script:StrictImportPrefix` is `$true`, use `New-HydrationNameTable` across importer prefetch tables, and return `, $displayNames` from `Get-MobileAppTemplateNameSet`.
5. Resolve Graph base URIs in `New-IntuneStaticGroup` through `$script:GraphEndpoint` / `Get-HydrationGraphEnvironmentInfo` for sovereign cloud compatibility.
