#Requires -Modules Pester

# The Pester container of Invoke-SmokeOffline.ps1, which documents the run. Pester is what lets the run mock
# Invoke-MgGraphRequest inside the module. Not a test of this repository: Tests/ holds those.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester receives these container parameters and reads them from BeforeAll.')]
param($RepoRoot, $OutDir, $Slice, $Category, $ToolSha, $WorkDir)

BeforeAll {
    # Mock bodies run in a child scope of the harness script that made the call: $script: is that script's
    # scope and its strict mode applies. So they reach the fake tenant through unqualified, unique variable
    # names, and turn strict mode off because a parameter the caller did not pass is not set.
    # The WinGet import writes working files to the current folder.
    Push-Location -LiteralPath $WorkDir
    $script:ScriptDir = Join-Path -Path $RepoRoot -ChildPath 'scripts/smoke'
    Import-Module (Join-Path -Path $RepoRoot -ChildPath 'IntuneHydrationKit.psd1') -Force
    Import-Module (Join-Path -Path $script:ScriptDir -ChildPath 'SmokeTenant.psm1') -Force
    . (Join-Path -Path $script:ScriptDir -ChildPath 'SmokeFakeTenant.ps1')

    $script:SmokeOfflineTenantId = '5a0b1e00-0000-4000-8000-00000000f4ce'
    $script:ClientId = '5a0b1e00-0000-4000-8000-0000000c11e7'
    $script:Tags = '[smokeps]', '[smokeweb]'
    $script:Marker = 'Imported by Intune Hydration Kit'
    $script:Before = Join-Path -Path $WorkDir -ChildPath 'inventory-before.json'
    $script:After = Join-Path -Path $WorkDir -ChildPath 'inventory-after.json'

    function ConvertTo-SmokeBase64Url {
        param([string]$Text)
        return [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    }

    # An unsigned app-only token with the claims the guard and the module check.
    $header = ConvertTo-SmokeBase64Url -Text '{"alg":"none","typ":"JWT"}'
    $payload = ConvertTo-SmokeBase64Url -Text (@{ tid = $SmokeOfflineTenantId; appid = $script:ClientId; roles = @(Get-SmokeRequiredRole) } | ConvertTo-Json -Compress)
    $script:Token = ConvertTo-SecureString -String "$header.$payload.offline" -AsPlainText -Force

    $collections = @((Get-SmokeCollection).Path) + @('organization', 'subscribedSkus', 'servicePrincipals', 'deviceManagement/depOnboardingSettings')
    $script:SmokeOfflineTenant = New-HostileTenant -Collection $collections
    $null = Add-HostileTenantObject -Tenant $SmokeOfflineTenant -Collection 'organization' -Object @{ id = $SmokeOfflineTenantId; displayName = 'Smoke Offline Tenant' }
    $null = Add-HostileTenantObject -Tenant $SmokeOfflineTenant -Collection 'subscribedSkus' -Object @{
        id = 'offline-sku'; skuPartNumber = 'SPE_E3'; capabilityStatus = 'Enabled'
        servicePlans = @(
            foreach ($plan in 'INTUNE_A', 'AAD_PREMIUM', 'WIN10_PRO_ENT_SUB') { @{ servicePlanName = $plan; provisioningStatus = 'Success' } }
        )
    }
    $null = Add-HostileTenantObject -Tenant $SmokeOfflineTenant -Collection 'servicePrincipals' -Object @{
        id = 'offline-intune-provisioning-client'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c'; displayName = 'Intune Provisioning Client'
    }

    $seed = @(
        @{ Collection = 'groups'; Object = @{ displayName = '[IHD] Windows - All Devices'; description = $script:Marker; groupTypes = @('DynamicMembership'); securityEnabled = $true } }
        @{ Collection = 'groups'; Object = @{ displayName = 'Windows - All Devices'; description = $script:Marker; groupTypes = @('DynamicMembership'); securityEnabled = $true } }
        @{ Collection = 'groups'; Object = @{ displayName = '[SMOKEPS] Look-alike group'; description = $script:Marker; groupTypes = @(); securityEnabled = $true } }
        @{ Collection = 'deviceManagement/assignmentFilters'; Object = @{ displayName = '[IHD] Windows - Physical Devices'; description = $script:Marker; platform = 'windows10AndLater' } }
        @{ Collection = 'deviceManagement/assignmentFilters'; Object = @{ displayName = ' [smokeps] Leading space filter'; description = 'Made by hand'; platform = 'windows10AndLater' } }
        @{ Collection = 'deviceManagement/configurationPolicies'; Object = @{ name = '[IHD] Win - OIB - Defender Antivirus - D - AV Configuration - v3.7'; description = $script:Marker } }
        @{ Collection = 'deviceManagement/configurationPolicies'; Object = @{ name = '[smokeps] Leftover policy of an earlier run'; description = $script:Marker } }
        @{ Collection = 'deviceManagement/configurationPolicies'; Object = @{ name = '[SmokeWeb] Look-alike policy'; description = 'Made by hand' } }
        @{ Collection = 'deviceManagement/deviceCompliancePolicies'; Object = @{ displayName = '[IHD] Windows - Default Compliance'; description = $script:Marker; '@odata.type' = '#microsoft.graph.windows10CompliancePolicy' } }
        @{ Collection = 'identity/conditionalAccess/policies'; Object = @{ displayName = 'Block legacy authentication'; state = 'disabled' } }
        @{ Collection = 'identity/conditionalAccess/policies'; Object = @{ displayName = '[IHD] Block legacy authentication'; state = 'disabled' } }
        @{ Collection = 'identity/conditionalAccess/policies'; Object = @{ displayName = '[SMOKEWEB] Look-alike policy'; state = 'enabled' } }
        @{ Collection = 'deviceManagement/notificationMessageTemplates'; Object = @{ displayName = 'First Alert' } }
        @{ Collection = 'deviceManagement/notificationMessageTemplates'; Object = @{ displayName = '[IHD] First Alert'; description = $script:Marker } }
        @{ Collection = 'deviceManagement/deviceHealthScripts'; Object = @{ displayName = 'WinGet App Updates (System)'; description = "Keeps WinGet apps current. WinGetRemediationScope: system. WinGetPackageFingerprint: stale - $script:Marker" } }
        @{ Collection = 'deviceAppManagement/mobileApps'; Object = @{ '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = '7-Zip - [IHD]'; description = "7-Zip - $script:Marker"; notes = "Imported from WinGet`nWinGetPackageIdentifier: 7zip.7zip"; committedContentVersion = '1'; size = 1024 } }
        @{ Collection = 'deviceAppManagement/mobileApps'; Object = @{ '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = 'Look-alike app - [SMOKEPS]'; committedContentVersion = '1'; size = 2048 } }
        @{ Collection = 'deviceAppManagement/mobileApps'; Object = @{ '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = 'Leftover app of an earlier run - [smokeweb]'; notes = $script:Marker; committedContentVersion = '1'; size = 512 } }
        @{ Collection = 'deviceManagement/deviceComplianceScripts'; Object = @{ displayName = 'Windows Custom Compliance Script'; description = 'Made by hand' } }
        @{ Collection = 'deviceManagement/windowsAutopilotDeploymentProfiles'; Object = @{ displayName = '[IHD] Windows Autopilot User-Driven'; description = $script:Marker } }
    )
    # Pre-existing objects the run must never write to: every seed except the two leftovers of earlier runs.
    $script:ForeignIds = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $seed) {
        $entry.Object['lastModifiedDateTime'] = '2026-01-01T00:00:00Z'
        $id = Add-HostileTenantObject -Tenant $SmokeOfflineTenant -Collection $entry.Collection -Object $entry.Object -Seeded
        $name = if ($entry.Object.ContainsKey('name')) { $entry.Object['name'] } else { $entry.Object['displayName'] }
        if (-not (Test-SmokeOwnedName -Name $name -Tag $script:Tags)) {
            $ForeignIds.Add($id)
        }
    }

    # Graph refuses Conditional Access policies that target agents on a tenant without an agent licence.
    $SmokeOfflineTenant.Rules.Add({
            param($Tenant, $Method, $Path, $Body)
            $null = $Tenant
            if ($Method -ne 'POST' -or $Path -ne 'identity/conditionalAccess/policies' -or -not $Body -or -not $Body['conditions']) {
                return $null
            }
            $conditions = $Body['conditions']
            $clientApplications = $conditions['clientApplications']
            $targetsAgents = $conditions['agents'] -or ($clientApplications -and @($clientApplications['includeAgentIdServicePrincipals'] | Where-Object { $_ }).Count -gt 0)
            if (-not $targetsAgents) {
                return $null
            }
            # The shape of live run 47994498991: a generic error.message, the reason in innerError.message.
            return @{ Status = 400; Body = @{ error = @{
                        code       = 'BadRequest'
                        message    = 'The server could not process the request because it is malformed or incorrect.'
                        innerError = @{ message = '1267: Cannot create or update Conditional Access policies that target agents. This capability requires a Microsoft Agent 365 or Microsoft 365 E7 license.' }
                    } } }
        })

    $script:SmokeOfflineUploads = [System.Collections.Generic.List[string]]::new()
    $answerWebRequest = {
        Set-StrictMode -Off
        if ($Method -eq 'PUT' -and ([uri]$Uri).Host -like '*.blob.core.windows.net') {
            $SmokeOfflineUploads.Add(([uri]$Uri).GetLeftPart([System.UriPartial]::Path))
            return [pscustomobject]@{ StatusCode = 201 }
        }
        throw "The offline smoke run makes no network call ($Method $Uri)."
    }
    Mock Invoke-MgGraphRequest { Set-StrictMode -Off; Invoke-HostileTenantRequest -Tenant $SmokeOfflineTenant -Method $Method -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
    Mock Connect-MgGraph {} -ModuleName IntuneHydrationKit
    Mock Disconnect-MgGraph {} -ModuleName IntuneHydrationKit
    Mock Get-MgContext { [pscustomobject]@{ AuthType = 'UserProvidedAccessToken'; TenantId = $SmokeOfflineTenantId; Environment = 'Global'; Scopes = @(); ClientId = $null; Account = $null } } -ModuleName IntuneHydrationKit
    Mock Start-Sleep {} -ModuleName IntuneHydrationKit
    Mock Invoke-WebRequest $answerWebRequest -ModuleName IntuneHydrationKit
    Mock Invoke-RestMethod $answerWebRequest -ModuleName IntuneHydrationKit
    Mock Invoke-RestMethod { Set-StrictMode -Off; Invoke-HostileTenantRequest -Tenant $SmokeOfflineTenant -Method $Method -Uri $Uri -Body $Body } -ModuleName SmokeTenant
    Mock Start-Sleep {} -ModuleName SmokeTenant

    function Invoke-SmokeStep {
        # Runs one harness script and returns its exit code.
        param([string]$Name, [hashtable]$Parameters)

        $global:LASTEXITCODE = 0
        & (Join-Path -Path $script:ScriptDir -ChildPath $Name) @Parameters | Out-Host
        return $global:LASTEXITCODE
    }
}

AfterAll {
    Pop-Location
}

Describe 'Module offline smoke run' {
    It 'Passes the tenant guard with the offline token' {
        Invoke-SmokeStep -Name 'Assert-SmokeTenant.ps1' -Parameters @{
            AccessToken = $script:Token; ExpectedTenantId = $SmokeOfflineTenantId; ConfiguredTenantId = $SmokeOfflineTenantId; ClientId = $script:ClientId
        } | Should -Be 0
    }

    It 'Takes the inventory before the run' {
        Invoke-SmokeStep -Name 'Get-SmokeInventory.ps1' -Parameters @{ AccessToken = $script:Token; OutFile = $script:Before } | Should -Be 0
    }

    It 'Sweeps the leftovers of earlier runs and nothing else' {
        Invoke-SmokeStep -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = $script:Tags; AccessToken = $script:Token; OutFile = (Join-Path $OutDir 'sweep.offline-pre.json') } | Should -Be 0
    }

    It 'Runs the <SliceName> <PhaseName> phase' -ForEach @(
        foreach ($sliceName in $Slice) {
            foreach ($phaseName in 'create', 'delete-plan', 'delete') { @{ SliceName = $sliceName; PhaseName = $phaseName } }
        }
    ) {
        Invoke-SmokeStep -Name 'Invoke-SmokeModulePhase.ps1' -Parameters @{
            Slice = $SliceName; Phase = $PhaseName; Mode = 'offline'; OutDir = $OutDir; AccessToken = $script:Token
            TenantId = $SmokeOfflineTenantId; Category = $Category; ToolSha = $ToolSha; RetryDelaySeconds = 0
        } | Should -Be 0
        if ($PhaseName -eq 'create') {
            # The sweeper reads a recorded id in the collection the record names, so that must be where the id is.
            $recorded = @(Get-Content -LiteralPath (Join-Path $OutDir "created-ids.module.$SliceName.json") -Raw | ConvertFrom-Json | Where-Object objectType)
            foreach ($entry in $recorded) {
                @($SmokeOfflineTenant.Collections[$entry.objectType] | Where-Object { $_['id'] -eq $entry.id }) | Should -HaveCount 1 -Because "$($entry.rawName) is recorded in $($entry.objectType)"
            }
        }
        if ($PhaseName -eq 'delete-plan') {
            Invoke-SmokeStep -Name 'Assert-SmokeDeletePlan.ps1' -Parameters @{
                ResultsPath = (Join-Path $OutDir "results/smoke-results.module.$SliceName.delete-plan.json"); Tag = '[smokeps]'; InventoryPath = $script:Before
            } | Should -Be 0
        }
        if ($PhaseName -eq 'delete') {
            Invoke-SmokeStep -Name 'Remove-SmokeObject.ps1' -Parameters @{
                Tag = '[smokeps]'; AccessToken = $script:Token; ExpectEmpty = $true
                CreatedIdsPath = (Join-Path $OutDir "created-ids.module.$SliceName.json"); OutFile = (Join-Path $OutDir "sweep.offline-$SliceName.json")
            } | Should -Be 0
        }
    }

    It 'Leaves no smoke object and changes no other object' {
        Invoke-SmokeStep -Name 'Get-SmokeInventory.ps1' -Parameters @{ AccessToken = $script:Token; OutFile = $script:After } | Should -Be 0
        Invoke-SmokeStep -Name 'Compare-SmokeInventory.ps1' -Parameters @{
            Before = $script:Before; After = $script:After; Tag = $script:Tags; OutFile = (Join-Path $OutDir 'inventory-diff.offline.json')
        } | Should -Be 0
    }

    It 'Sends no write that names a pre-existing object' {
        $writes = Get-HostileTenantWrite -Tenant $SmokeOfflineTenant -Id $ForeignIds
        $writes | ForEach-Object { "$($_.Method) $($_.Path)" } | Should -BeNullOrEmpty
    }

    It 'Gets an answer from the fake tenant for every request' {
        $SmokeOfflineTenant.Unhandled | Should -BeNullOrEmpty
    }
}
