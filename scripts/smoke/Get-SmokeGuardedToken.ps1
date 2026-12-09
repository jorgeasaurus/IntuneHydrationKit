#Requires -Version 7.0

<#
.SYNOPSIS
    Mints the Graph token of one workflow step and runs the tenant guard on it. Throws when the guard fails.
.DESCRIPTION
    Every tenant step gets its token here, so no step can use a token the guard has not passed:
    Get-SmokeGraphToken.ps1, then Assert-SmokeTenant.ps1 (layers B, C and D). Reads EXPECTED_TENANT_ID,
    SMOKE_TENANT_ID and SMOKE_CLIENT_ID from the environment. Returns the token as a SecureString.
.PARAMETER GraphBaseUri
    Graph host for the guard, https://graph.microsoft.com by default.
.EXAMPLE
    $token = ./scripts/smoke/Get-SmokeGuardedToken.ps1
#>
[CmdletBinding()]
[OutputType([securestring])]
param(
    [Parameter()]
    [string]$GraphBaseUri = 'https://graph.microsoft.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$token = & (Join-Path -Path $PSScriptRoot -ChildPath 'Get-SmokeGraphToken.ps1') -TenantId $env:EXPECTED_TENANT_ID -ClientId $env:SMOKE_CLIENT_ID
$global:LASTEXITCODE = 0
& (Join-Path -Path $PSScriptRoot -ChildPath 'Assert-SmokeTenant.ps1') -AccessToken $token -ExpectedTenantId "$env:EXPECTED_TENANT_ID" -ConfiguredTenantId "$env:SMOKE_TENANT_ID" -ClientId "$env:SMOKE_CLIENT_ID" -GraphBaseUri $GraphBaseUri
if ($LASTEXITCODE -ne 0) {
    throw 'The tenant guard failed. Nothing in this step may use the token.'
}
return $token
