# ADR-0003: Canonical Graph Error, Retry-After, JWT, License, and OData Helpers

- **Status**: Accepted
- **Date**: 2026-12-09

## Context

Graph error unwrapping, HTTP status extraction, `Retry-After` parsing, JWT payload decoding, `subscribedSkus` service-plan scanning, and recursive `@odata.*` property removal each existed in two to four separate places across `Private/Graph/`, `Private/Auth/`, `Private/Imports/`, and `Public/Imports/`.

## Decision

1. Extract `Private/Graph/Resolve-GraphErrorRecord.ps1` as the single wrapper-unwrapping helper and reuse it in `Get-GraphErrorDetail`, `Invoke-HydrationGraphRequest`, and `Get-HydrationGraphAccessIssue`.
2. Extend `Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1` with `-ErrorRecord` support (including `HttpResponseHeaders`, millisecond headers, and HTTP-date parsing) and reuse it in `Invoke-HydrationGraphRequest` and `Get-GraphPagedResults`.
3. Use `Get-GraphStatusCode` in `Get-GraphPagedResults` and `Import-HydrationAutopilotProfile`.
4. Extract `Private/Auth/ConvertFrom-HydrationJwtPayload.ps1` and reuse it in `Get-HydrationTenantIdFromAccessToken` and `Get-HydrationAccessTokenPermission`.
5. Extract `Private/Auth/Get-HydrationEnabledServicePlan.ps1` and reuse it in `Test-IntunePrerequisites`, `Test-WindowsDriverUpdateLicense`, and `Import-IntuneConditionalAccessPolicy` (skipping the Premium P2 license check when `-RemoveExisting` is set).
6. Add `-ODataAnnotationsOnly` (and `[AllowNull()]`) to `Private/Utilities/Remove-ReadOnlyGraphProperties.ps1`, migrate `Import-IntuneConditionalAccessPolicy` to it, and delete `Private/Graph/Remove-ODataAnnotationProperty.ps1`.
