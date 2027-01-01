#Requires -Version 7.0

<#
.SYNOPSIS
    Mints an app-only Microsoft Graph token from the job's GitHub OIDC token and returns it as a SecureString.
.DESCRIPTION
    No secret is involved. Two requests:
    1. GET $ACTIONS_ID_TOKEN_REQUEST_URL&audience=api://AzureADTokenExchange with the job's request token.
       This needs 'permissions: id-token: write' on the job.
    2. POST <LoginBaseUri>/<TenantId>/oauth2/v2.0/token with grant_type client_credentials and the GitHub
       token as a jwt-bearer client assertion. Entra accepts it only through the app's federated credential,
       which trusts the dev-tenant-smoke environment of this repository.

    Both tokens are masked with ::add-mask:: as soon as they arrive. The script prints expires_in and
    nothing else about the token. Call it in the step that uses the token: never pass the token to another
    step through an environment file or an output.
.PARAMETER TenantId
    The tenant to mint the token in: the EXPECTED_TENANT_ID literal of the workflow.
.PARAMETER ClientId
    Client ID of the smoke app (vars.SMOKE_CLIENT_ID).
.PARAMETER LoginBaseUri
    Entra host, https://login.microsoftonline.com by default.
.PARAMETER Scope
    Token scope, https://graph.microsoft.com/.default by default.
.EXAMPLE
    $token = ./scripts/smoke/Get-SmokeGraphToken.ps1 -TenantId $env:EXPECTED_TENANT_ID -ClientId $env:SMOKE_CLIENT_ID
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'CLI and GitHub Actions scripts write operator progress and workflow commands to the console.')]
[CmdletBinding()]
[OutputType([securestring])]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
    [string]$TenantId,

    [Parameter(Mandatory)]
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
    [string]$ClientId,

    [Parameter()]
    [string]$LoginBaseUri = 'https://login.microsoftonline.com',

    [Parameter()]
    [string]$Scope = 'https://graph.microsoft.com/.default'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $env:ACTIONS_ID_TOKEN_REQUEST_URL -or -not $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN) {
    throw 'No GitHub OIDC request URL or token. The job needs permissions: id-token: write.'
}

$separator = if ($env:ACTIONS_ID_TOKEN_REQUEST_URL.Contains('?')) { '&' } else { '?' }
$oidc = Invoke-RestMethod -Method Get -Uri "$($env:ACTIONS_ID_TOKEN_REQUEST_URL)$($separator)audience=api://AzureADTokenExchange" -Headers @{
    Authorization = "bearer $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN"
}
if (-not $oidc.value) {
    throw 'GitHub returned no OIDC token.'
}
Write-Host "::add-mask::$($oidc.value)"

$response = Invoke-RestMethod -Method Post -Uri "$LoginBaseUri/$TenantId/oauth2/v2.0/token" -ContentType 'application/x-www-form-urlencoded' -Body @{
    client_id             = $ClientId
    scope                 = $Scope
    grant_type            = 'client_credentials'
    client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
    client_assertion      = $oidc.value
}
if (-not $response.access_token) {
    throw 'Entra returned no access token.'
}
Write-Host "::add-mask::$($response.access_token)"
Write-Host "Graph token minted for the smoke app, expires_in $($response.expires_in) s."

return ConvertTo-SecureString -String $response.access_token -AsPlainText -Force
