# ADR-0004: Baseline Payload Consolidation and Win32 Upload Parity

- **Status**: Accepted
- **Date**: 2026-12-09

## Context

`Import-IntuneBaseline` and `Import-CISBaseline` duplicated tenant/template-path resolution (with broken two-level `Split-Path` fallbacks) and over 100 lines of Settings Catalog and `scheduledActionsForRule` payload cleanup. Several importers retained dead locals or duplicated Graph 404 checks. Meanwhile, `Send-IntuneWinAzureStorageChunkedUpload` retried permanent 4xx Azure Storage errors, ignored `Retry-After` on 429/503, left Base64 `blockid` unencoded, and sent `text/plain` for XML block-list commits — diverging from the WebApp upload relay (`app/api/win32-upload/route.ts`).

## Decision

1. Extract `Private/Baselines/Resolve-HydrationBaselineContext.ps1` and `Private/Baselines/ConvertTo-HydrationBaselinePayload.ps1`, migrating `Import-IntuneBaseline` and `Import-CISBaseline` to use both.
2. Delete dead `$existingByName` in `Import-IntuneCompliancePolicy`, replace duplicated 404 verification loops in `Import-IntuneNotificationTemplate` with `Test-GraphResourceExists`, extend `Get-MobileAppTemplateNameSet` with `-Templates` for `Import-IntuneWinGetApp`, and hoist duplicate remediation lookups in `Sync-IntuneWinGetProactiveRemediation`.
3. Align `Send-IntuneWinAzureStorageChunkedUpload` with WebApp upload semantics: do not retry permanent non-429/408 4xx errors, honor `Retry-After` on 429/503 via `Get-HydrationBatchRetryAfterSeconds`, URL-encode Base64 `blockid` values, and send `application/xml; charset=UTF-8` for `comp=blocklist`.
