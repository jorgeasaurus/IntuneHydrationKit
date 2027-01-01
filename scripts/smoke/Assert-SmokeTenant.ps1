#Requires -Version 7.0

<#
.SYNOPSIS
    The tenant guard of the smoke run: exits 1 unless the run is pointed at the expected tenant.
.DESCRIPTION
    Layer B  ConfiguredTenantId (vars.SMOKE_TENANT_ID) equals ExpectedTenantId (the literal in the workflow).
    Without -AccessToken the script checks only this layer, as the first step of a tenant job.
    Layer C  The token's payload: tid equals ExpectedTenantId; appid and azp, each one present, equal ClientId
             (at least one must be present); roles holds every required permission. Extra roles are a warning.
    Layer D  GET <GraphBaseUri>/v1.0/organization?$select=id returns exactly one organization, whose id is
             ExpectedTenantId.

    Fails closed: an empty value, an unreadable token, a missing claim, an HTTP error, or zero or several
    organizations all exit 1. The token is never printed.
.PARAMETER AccessToken
    Graph token (SecureString) of the phase.
.PARAMETER ExpectedTenantId
    The tenant ID literal of the workflow (EXPECTED_TENANT_ID).
.PARAMETER ConfiguredTenantId
    vars.SMOKE_TENANT_ID of the environment.
.PARAMETER ClientId
    vars.SMOKE_CLIENT_ID of the environment.
.PARAMETER RequiredRole
    Permissions the token must hold. Defaults to the nine of the plan.
.PARAMETER GraphBaseUri
    Graph host, https://graph.microsoft.com by default.
.EXAMPLE
    ./scripts/smoke/Assert-SmokeTenant.ps1 -AccessToken $token -ExpectedTenantId $env:EXPECTED_TENANT_ID -ConfiguredTenantId $env:SMOKE_TENANT_ID -ClientId $env:SMOKE_CLIENT_ID
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
param(
    [Parameter()]
    [securestring]$AccessToken,

    [Parameter(Mandatory)]
    [AllowEmptyString()]
    [string]$ExpectedTenantId,

    [Parameter(Mandatory)]
    [AllowEmptyString()]
    [string]$ConfiguredTenantId,

    [Parameter()]
    [AllowEmptyString()]
    [string]$ClientId,

    [Parameter()]
    [string[]]$RequiredRole,

    [Parameter()]
    [string]$GraphBaseUri = 'https://graph.microsoft.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeTenant.psm1')

function Stop-SmokeGuard {
    param([string]$Message)

    Write-Host "::error title=Tenant guard::$Message"
    exit 1
}

function Get-SmokeTokenPayload {
    # The JWT payload as a hashtable. Throws when the token is not a readable JWT.
    param([securestring]$Token)

    $parts = [System.Net.NetworkCredential]::new('', $Token).Password.Split('.')
    if ($parts.Count -lt 2) {
        throw 'The token is not a JWT.'
    }
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    $payload = $payload.PadRight($payload.Length + (4 - $payload.Length % 4) % 4, '=')
    $claims = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($payload)) | ConvertFrom-Json -AsHashtable
    if ($claims -isnot [System.Collections.IDictionary]) {
        throw 'The token payload is not a JSON object.'
    }
    return $claims
}

$guidPattern = '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
if ($ExpectedTenantId -notmatch $guidPattern) {
    Stop-SmokeGuard "EXPECTED_TENANT_ID is empty or not a GUID."
}
if ($ConfiguredTenantId -notmatch $guidPattern -or $ConfiguredTenantId -ne $ExpectedTenantId) {
    Stop-SmokeGuard "vars.SMOKE_TENANT_ID '$ConfiguredTenantId' does not equal EXPECTED_TENANT_ID."
}
if (-not $AccessToken) {
    Write-Host 'Tenant guard: the tenant variable matches the expected tenant.'
    exit 0
}

if ($ClientId -notmatch $guidPattern) {
    Stop-SmokeGuard 'vars.SMOKE_CLIENT_ID is empty or not a GUID.'
}
try {
    $claims = Get-SmokeTokenPayload -Token $AccessToken
} catch {
    Stop-SmokeGuard "The token cannot be read. $($_.Exception.Message)"
}

if ("$($claims['tid'])" -ne $ExpectedTenantId) {
    Stop-SmokeGuard "The token is for tenant '$($claims['tid'])', not the expected tenant."
}
$clientClaims = @('appid', 'azp' | Where-Object { $claims.Contains($_) })
if ($clientClaims.Count -eq 0) {
    Stop-SmokeGuard 'The token has neither an appid nor an azp claim.'
}
foreach ($claim in $clientClaims) {
    if ("$($claims[$claim])" -ne $ClientId) {
        Stop-SmokeGuard "The token's $claim '$($claims[$claim])' is not the smoke app '$ClientId'."
    }
}

$roles = @($claims['roles'] | Where-Object { $_ })
$required = if ($RequiredRole) { $RequiredRole } else { Get-SmokeRequiredRole }
$missing = @($required | Where-Object { $_ -cnotin $roles })
if ($missing.Count -gt 0) {
    Stop-SmokeGuard "The token lacks the application permissions $($missing -join ', ')."
}
$extra = @($roles | Where-Object { $_ -cnotin $required })
if ($extra.Count -gt 0) {
    Write-Host "::warning title=Tenant guard::The smoke app holds permissions the plan does not list: $($extra -join ', ')."
}

try {
    $organizations = @(Get-SmokeGraphList -Uri "$GraphBaseUri/v1.0/organization?`$select=id" -AccessToken $AccessToken)
} catch {
    Stop-SmokeGuard "GET /organization failed. $($_.Exception.Message)"
}
if ($organizations.Count -ne 1) {
    Stop-SmokeGuard "GET /organization returned $($organizations.Count) organizations, not exactly one."
}
$organizationId = "$(Get-SmokeProperty -InputObject $organizations[0] -Name 'id')"
if ($organizationId -ne $ExpectedTenantId) {
    Stop-SmokeGuard "GET /organization returned '$organizationId', not the expected tenant."
}

Write-Host 'Tenant guard passed: tenant variable, token claims and organization match the expected tenant.'
exit 0
