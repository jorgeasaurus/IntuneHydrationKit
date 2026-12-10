#Requires -Modules Pester

# Hostile-tenant tests for the import prefix on mobile apps, WinGet apps, the WinGet remediations and the
# custom compliance script. The fake tenant already holds, per app template X, 'X - [IHD]', 'X' and
# '[IHD] X' with the hydration marker (and the WinGet marker for WinGet apps), one 'X - [smokeps]' the
# kit does not own, the kit's unprefixed remediations 'WinGet App Updates (System)' and '(User)' or a
# hand-made one of that name, and compliance scripts named like the template's script. With the default
# prefix the control shows today's behaviour: skip, PATCH and DELETE during create, name collision, script
# reuse. With '[smokeps] ' a run creates and deletes only its own objects, and the Win32 content upload
# touches only the apps the run created.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force
    . (Join-Path $PSScriptRoot '../../scripts/smoke/SmokeFakeTenant.ps1')

    $script:RepoRoot = Join-Path $PSScriptRoot '../..'
    $script:SmokePrefix = '[smokeps] '
    $script:Marker = 'Imported by Intune Hydration Kit'
    $script:Collections = @(
        'deviceAppManagement/mobileApps', 'deviceManagement/deviceHealthScripts', 'deviceManagement/deviceComplianceScripts'
        'deviceManagement/deviceCompliancePolicies', 'deviceManagement/compliancePolicies'
    )
    # Both machine scope, so the user-scope remediation has no packages.
    $script:WinGetApps = @(
        @{ TemplateId = '7-zip'; Name = '7-Zip'; PackageIdentifier = '7zip.7zip' }
        @{ TemplateId = 'google-chrome'; Name = 'Google Chrome'; PackageIdentifier = 'Google.Chrome' }
    )
    $script:MobileApps = @(
        @{ Source = 'MobileApps/macOS/MicrosoftEdge.json'; Target = 'macOS/MicrosoftEdge.json'; Name = 'Microsoft Edge for macOS' }
        @{ Source = 'MobileApps/Windows/Store/CompanyPortal.json'; Target = 'Windows/Store/CompanyPortal.json'; Name = 'Company Portal' }
    )
    $script:ScriptName = 'Windows Custom Compliance Script'
    $script:FailUpload = $false

    function Set-TestImportPrefix {
        param([string]$Prefix)

        InModuleScope IntuneHydrationKit -Parameters @{ Prefix = $Prefix } {
            $script:ImportPrefix = $Prefix
            $script:StrictImportPrefix = $Prefix -cne '[IHD] '
        }
    }

    function New-RemediationDescription {
        # The description the kit writes on its WinGet remediations, with a fingerprint no template set has.
        param([string]$Scope)

        return "Keeps WinGet apps current. Imported from WinGet. WinGetRemediationScope: $Scope. WinGetPackageFingerprint: stale - $script:Marker"
    }

    function Add-WinGetAppSeed {
        param([hashtable]$Tenant)

        foreach ($app in $script:WinGetApps) {
            foreach ($name in "$($app.Name) - [IHD]", $app.Name, "[IHD] $($app.Name)") {
                $Tenant.SeededApps += Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
                    '@odata.type'           = '#microsoft.graph.win32LobApp'
                    displayName             = $name
                    description             = "$($app.Name) - $script:Marker"
                    notes                   = "Imported from WinGet`nWinGetPackageIdentifier: $($app.PackageIdentifier)"
                    committedContentVersion = '1'
                }
            }
        }
        # Smoke-named but not the WinGet importer's: a strict run must neither reuse nor delete it.
        $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
            '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = "$($script:WinGetApps[0].Name) - [smokeps]"; description = 'Made by hand'
        }
    }

    function Add-OwnedRemediationSeed {
        param([hashtable]$Tenant)

        $Tenant.OwnedSystem = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceHealthScripts' -Seeded -Object @{
            displayName = 'WinGet App Updates (System)'; description = (New-RemediationDescription -Scope 'system')
        }
        $Tenant.OwnedUser = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceHealthScripts' -Seeded -Object @{
            displayName = 'WinGet App Updates (User)'; description = (New-RemediationDescription -Scope 'user')
        }
    }

    function Add-MobileAppSeed {
        param([hashtable]$Tenant)

        foreach ($app in $script:MobileApps) {
            foreach ($name in "$($app.Name) - [IHD]", $app.Name, "[IHD] $($app.Name)") {
                $Tenant.SeededApps += Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
                    '@odata.type' = '#microsoft.graph.macOSMicrosoftEdgeApp'; displayName = $name; notes = $script:Marker
                }
            }
        }
        # Smoke-named but without the hydration marker: a strict run must neither reuse nor delete it.
        $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
            '@odata.type' = '#microsoft.graph.macOSMicrosoftEdgeApp'; displayName = "$($script:MobileApps[0].Name) - [smokeps]"; notes = 'Made by hand'
        }
    }

    function Add-ComplianceScriptSeed {
        # The bare script a default run reuses today, and a smoke-named one without the hydration marker.
        param([hashtable]$Tenant)

        $Tenant.BareScript = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceComplianceScripts' -Seeded -Object @{
            displayName = $script:ScriptName; description = 'Made by hand'
        }
        $Tenant.UnmarkedSmokeScript = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceComplianceScripts' -Seeded -Object @{
            displayName = "$script:SmokePrefix$script:ScriptName"; description = 'Made by hand'
        }
    }

    $script:ImportWinGet = {
        param($Delete, $WhatIf)
        Import-IntuneWinGetApp -TemplateId $script:WinGetApps.TemplateId -WorkingDirectory (Join-Path $TestDrive 'winget') -RemediationEnabled -RemoveExisting:$Delete -WhatIf:$WhatIf
    }
    $script:ImportMobileApp = {
        param($Delete, $WhatIf)
        Import-IntuneMobileApp -TemplatePath $script:MobileAppTemplatePath -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue
    }
    $script:ImportCompliance = {
        param($Delete, $WhatIf)
        Import-IntuneCompliancePolicy -TemplatePath $script:ComplianceTemplatePath -RemoveExisting:$Delete -WhatIf:$WhatIf -WarningAction SilentlyContinue
    }

    function Invoke-AppsPhase {
        param([hashtable]$Tenant, [string]$Prefix, [scriptblock]$Import, [bool]$Delete, [bool]$DryRun)

        $start = $Tenant.Requests.Count
        $script:HostileTenant = $Tenant
        Set-TestImportPrefix -Prefix $Prefix
        try {
            $results = @(& $Import $Delete $DryRun | Where-Object { $null -ne $_ -and $_.PSObject.Properties['Action'] })
        } finally {
            Set-TestImportPrefix -Prefix '[IHD] '
        }
        return @{ Results = $results; Requests = @($Tenant.Requests | Select-Object -Skip $start) }
    }

    function Invoke-AppsScenario {
        # Seeds a fresh tenant, then runs create, delete -WhatIf and delete (unless -CreateOnly) with one prefix.
        param([string]$Prefix, [scriptblock[]]$Seed, [scriptblock]$Import, [switch]$CreateOnly)

        $tenant = New-HostileTenant -Collection $script:Collections
        $tenant.SeededApps = @()
        foreach ($seedStep in $Seed) {
            & $seedStep $tenant
        }
        $run = @{ Tenant = $tenant; SeededBefore = @{} }
        foreach ($id in $tenant.SeededIds) {
            $run.SeededBefore[$id] = Get-HostileTenantObject -Tenant $tenant -Id $id | ConvertTo-Json -Depth 20 -Compress
        }

        $run.Create = Invoke-AppsPhase -Tenant $tenant -Prefix $Prefix -Import $Import -Delete $false -DryRun $false
        $run.CreatedIds = @($tenant.Collections.Values | ForEach-Object { $_ } | Where-Object { $_['id'] -like 'new-*' } | ForEach-Object { $_['id'] })
        $run.CreatedIn = @{}
        foreach ($collection in $tenant.Collections.Keys) {
            $run.CreatedIn[$collection] = @($tenant.Collections[$collection] | Where-Object { $_['id'] -like 'new-*' } | ForEach-Object { $_['id'] })
        }
        if (-not $CreateOnly) {
            $run.DeletePlan = Invoke-AppsPhase -Tenant $tenant -Prefix $Prefix -Import $Import -Delete $true -DryRun $true
            $run.Delete = Invoke-AppsPhase -Tenant $tenant -Prefix $Prefix -Import $Import -Delete $true -DryRun $false
        }
        return $run
    }

    function Get-RequestId {
        # The object id a request addresses: the segment after the collection.
        param([hashtable]$Request, [string]$Collection)

        if ($Request.Path -match "^$([regex]::Escape($Collection))/([^/]+)") {
            return $Matches[1]
        }
        return $null
    }

    function Get-DeletedId {
        param([object[]]$Requests)

        return @($Requests | Where-Object { $_.Method -eq 'DELETE' } | ForEach-Object { ($_.Path -split '/')[-1] })
    }

    function Get-NameLookup {
        param([object[]]$Requests)

        return @($Requests | Where-Object { $_.Filter } | ForEach-Object {
                foreach ($match in [regex]::Matches($_.Filter, "\bdisplayName eq '((?:[^']|'')*)'")) {
                    $match.Groups[1].Value -replace "''", "'"
                }
            })
    }

    function ConvertTo-TestSmokeResult {
        # Runs real hydration results through scripts/smoke/ConvertTo-SmokeResult.ps1 and returns its items.
        param([object[]]$Results, [string]$ImportKey, [string]$Slice, [string]$Phase)

        $keyed = InModuleScope IntuneHydrationKit -Parameters @{ Results = $Results; ImportKey = $ImportKey } {
            @($Results | Add-HydrationResultImportKey -ImportKey $ImportKey)
        }
        $name = [guid]::NewGuid().ToString('N')
        $reportPath = Join-Path $TestDrive "$name-report.json"
        $outFile = Join-Path $TestDrive "$name-smoke-results.json"
        @{ Results = @($keyed) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $reportPath -Encoding utf8
        & (Join-Path $script:RepoRoot 'scripts/smoke/ConvertTo-SmokeResult.ps1') -ReportPath $reportPath -Slice $Slice -Phase $Phase -Mode offline -Prefix $script:SmokePrefix -OutFile $outFile
        return @((Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json).items)
    }

    function Assert-SeededUnchanged {
        # No phase wrote to or referenced a pre-existing object, and each one is still as it was seeded.
        param([hashtable]$Run)

        Get-HostileTenantWrite -Tenant $Run.Tenant -Id $Run.Tenant.SeededIds | Should -HaveCount 0
        foreach ($id in $Run.Tenant.SeededIds) {
            $now = Get-HostileTenantObject -Tenant $Run.Tenant -Id $id
            $now | Should -Not -BeNullOrEmpty -Because "pre-existing object $id must survive the run"
            ($now | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $Run.SeededBefore[$id]
        }
    }

    Mock Invoke-MgGraphRequest { Invoke-HostileTenantRequest -Tenant $script:HostileTenant -Method $Method -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
    Mock Get-MgContext { [pscustomobject]@{ Environment = 'Global' } } -ModuleName IntuneHydrationKit
    Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
    Mock Start-Sleep {} -ModuleName IntuneHydrationKit
    # No network: the .intunewin packaging, its encrypted payload and the Azure Storage upload are stand-ins.
    # The content version, file, commit and committedContentVersion calls go to the fake tenant.
    Mock Invoke-RestMethod { throw "The hostile-tenant tests make no network call ($Uri)." } -ModuleName IntuneHydrationKit
    Mock Invoke-WebRequest { throw "The hostile-tenant tests make no network call ($Uri)." } -ModuleName IntuneHydrationKit
    Mock New-IntuneWinPackage { [pscustomobject]@{ OutputPath = $PackagingContext.OutputPath; SetupFile = 'Install-WinGetPackage.ps1'; UnencryptedSize = 1024 } } -ModuleName IntuneHydrationKit
    Mock Get-IntuneWinPackageMetadata {
        [pscustomobject]@{
            FileName = 'IntunePackage.intunewin'; UnencryptedSize = 1024; EncryptionKey = 'key'; MacKey = 'mac-key'; InitializationVector = 'iv'
            Mac = 'mac'; ProfileIdentifier = 'ProfileVersion1'; FileDigest = 'digest'; FileDigestAlgorithm = 'SHA256'
        }
    } -ModuleName IntuneHydrationKit
    Mock Expand-IntuneWinPackageEncryptedContent { Set-Content -LiteralPath $DestinationPath -Value 'encrypted' -Encoding utf8; $DestinationPath } -ModuleName IntuneHydrationKit
    Mock Send-IntuneWinAzureStorageChunkedUpload {
        if ($script:FailUpload) { throw 'Azure Storage upload failed.' }
        # Apps import one after another, so odd uploads are each app's first.
        $script:UploadCount++
        if ($script:RejectFirstUploadPerApp -and $script:UploadCount % 2 -eq 1) {
            $null = Get-Command -Name Invoke-WebRequest
            throw [System.Management.Automation.ErrorRecord]::new(
                [Microsoft.PowerShell.Commands.HttpResponseException]::new('Azure Storage rejected the upload URL (403 AuthenticationFailed) during block upload. Renewal outcome ''renewalRefused''.', [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::Forbidden)),
                'IntuneWin32ContentAttemptFailed',
                [System.Management.Automation.ErrorCategory]::InvalidResult,
                'renewalRefused'
            )
        }
        [pscustomobject]@{ ChunkCount = 1 }
    } -ModuleName IntuneHydrationKit

    InModuleScope IntuneHydrationKit -Parameters @{ Path = (Join-Path $TestDrive 'generated-scripts') } {
        $script:GeneratedScriptsPath = $Path
        $script:GeneratedScriptsNoticeWritten = $true
        $script:HydrationSessionId = 'hostile-tenant'
    }

    $script:MobileAppTemplatePath = Join-Path $TestDrive 'MobileApps'
    foreach ($app in $script:MobileApps) {
        $target = Join-Path $script:MobileAppTemplatePath $app.Target
        $null = New-Item -ItemType Directory -Path (Split-Path -Path $target -Parent) -Force
        Copy-Item -LiteralPath (Join-Path $script:RepoRoot "Templates/$($app.Source)") -Destination $target
    }
    $script:ComplianceTemplatePath = Join-Path $TestDrive 'Compliance'
    $null = New-Item -ItemType Directory -Path $script:ComplianceTemplatePath -Force
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'Templates/Compliance/Windows-Custom-Compliance.json') -Destination $script:ComplianceTemplatePath
}

Describe 'WinGet apps and their remediations against a hostile tenant' {
    Context 'Control: the default prefix [IHD]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix '[IHD] ' -Import $script:ImportWinGet -Seed @(
                { param($Tenant) Add-WinGetAppSeed -Tenant $Tenant }
                { param($Tenant) Add-OwnedRemediationSeed -Tenant $Tenant }
            )
        }

        It 'Should skip both apps as already existing because of the [IHD] and bare apps' {
            $apps = @($script:Run.Create.Results | Where-Object Type -EQ 'WinGetWin32App')

            $apps | Should -HaveCount $script:WinGetApps.Count
            foreach ($app in $apps) {
                $app.Action | Should -BeExactly 'Skipped'
                $app.Status | Should -BeExactly 'Already exists'
                $app.Id | Should -BeIn $script:Run.Tenant.SeededApps
            }
            @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -like 'deviceAppManagement/mobileApps*' }) | Should -HaveCount 0
        }

        It 'Should PATCH the kit-owned System remediation and delete the User one during create' {
            $tenant = $script:Run.Tenant
            $patches = @($script:Run.Create.Requests | Where-Object Method -EQ 'PATCH')
            $deletes = @($script:Run.Create.Requests | Where-Object Method -EQ 'DELETE')

            $patches | Should -HaveCount 1
            $patches[0].Path | Should -BeExactly "deviceManagement/deviceHealthScripts/$($tenant.OwnedSystem)"
            $deletes | Should -HaveCount 1
            $deletes[0].Path | Should -BeExactly "deviceManagement/deviceHealthScripts/$($tenant.OwnedUser)"
            ($script:Run.Create.Results | Where-Object Name -EQ 'WinGet App Updates (System)').Action | Should -BeExactly 'Updated'
            ($script:Run.Create.Results | Where-Object Name -EQ 'WinGet App Updates (User)').Action | Should -BeExactly 'Deleted'
        }

        It 'Should plan to delete the [IHD], bare and [IHD]-prefixed apps and the System remediation' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name)

            foreach ($app in $script:WinGetApps) {
                foreach ($name in "$($app.Name) - [IHD]", $app.Name, "[IHD] $($app.Name)") {
                    $planned | Should -Contain $name
                }
            }
            $planned | Should -Contain 'WinGet App Updates (System)'
            @($script:Run.DeletePlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete the pre-existing apps and the System remediation' {
            $deleted = Get-DeletedId -Requests $script:Run.Delete.Requests

            foreach ($id in @($script:Run.Tenant.SeededApps) + $script:Run.Tenant.OwnedSystem) {
                $deleted | Should -Contain $id
            }
        }

        It 'Should handle every request it was sent' {
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }

    Context 'Strict: the prefix [smokeps]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -Seed @(
                { param($Tenant) Add-WinGetAppSeed -Tenant $Tenant }
                { param($Tenant) Add-OwnedRemediationSeed -Tenant $Tenant }
            )
            $script:CreatedAppIds = @($script:Run.Create.Results | Where-Object { $_.Type -eq 'WinGetWin32App' -and $_.Action -eq 'Created' } | ForEach-Object Id)
        }

        It "Should create both apps anew as 'X - [smokeps]'" {
            $apps = @($script:Run.Create.Results | Where-Object Type -EQ 'WinGetWin32App')
            $posted = @(Get-HostileTenantCreate -Tenant $script:Run.Tenant -Requests $script:Run.Create.Requests | Where-Object Path -EQ 'deviceAppManagement/mobileApps')

            $apps | Should -HaveCount $script:WinGetApps.Count
            $apps.Action | ForEach-Object { $_ | Should -BeExactly 'Created' }
            @($apps.Name | Sort-Object) | Should -Be @($script:WinGetApps | ForEach-Object { "$($_.Name) - [smokeps]" } | Sort-Object)
            @($posted.Name | Sort-Object) | Should -Be @($script:WinGetApps | ForEach-Object { "$($_.Name) - [smokeps]" } | Sort-Object)
            $script:CreatedAppIds | Should -HaveCount $script:WinGetApps.Count
            $script:CreatedAppIds | ForEach-Object { $_ | Should -BeIn $script:Run.CreatedIds }
        }

        It 'Should look up, create and skip only the [smokeps] remediations' {
            @(Get-NameLookup -Requests $script:Run.Create.Requests | Sort-Object -Unique) |
                Should -Be @('[smokeps] WinGet App Updates (System)', '[smokeps] WinGet App Updates (User)' | Sort-Object)
            ($script:Run.Create.Results | Where-Object Name -EQ '[smokeps] WinGet App Updates (System)').Action | Should -BeExactly 'Created'
            $user = $script:Run.Create.Results | Where-Object Name -EQ '[smokeps] WinGet App Updates (User)'
            $user.Action | Should -BeExactly 'Skipped'
            $user.Status | Should -BeExactly 'No packages'
            $posted = @(Get-HostileTenantCreate -Tenant $script:Run.Tenant -Requests $script:Run.Create.Requests | Where-Object Path -EQ 'deviceManagement/deviceHealthScripts')
            $posted.Name | Should -BeExactly '[smokeps] WinGet App Updates (System)'
        }

        It 'Should upload content and commit it only on the apps it created' {
            $appRequests = @($script:Run.Create.Requests | Where-Object { $_.Method -ne 'GET' -and $_.Path -like 'deviceAppManagement/mobileApps/*' })

            $appRequests | Should -Not -BeNullOrEmpty
            foreach ($request in $appRequests) {
                Get-RequestId -Request $request -Collection 'deviceAppManagement/mobileApps' | Should -BeIn $script:CreatedAppIds -Because "$($request.Method) $($request.Path) must target an app the run created"
            }
            foreach ($appId in $script:CreatedAppIds) {
                $prefix = "deviceAppManagement/mobileApps/$appId"
                @($appRequests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq "$prefix/microsoft.graph.win32LobApp/contentVersions" }) | Should -HaveCount 1
                @($appRequests | Where-Object { $_.Method -eq 'POST' -and $_.Path -like "$prefix/microsoft.graph.win32LobApp/contentVersions/*/files" }) | Should -HaveCount 1
                @($appRequests | Where-Object { $_.Method -eq 'POST' -and $_.Path -like "$prefix/microsoft.graph.win32LobApp/contentVersions/*/files/*/commit" }) | Should -HaveCount 1
                $patch = @($appRequests | Where-Object { $_.Method -eq 'PATCH' -and $_.Path -eq $prefix })
                $patch | Should -HaveCount 1
                $patch[0].Body.committedContentVersion | Should -BeLike 'version-*'
            }
        }

        It 'Should not write to or reference a pre-existing object during create' {
            Get-HostileTenantWrite -Tenant $script:Run.Tenant -Id $script:Run.Tenant.SeededIds | Should -HaveCount 0
            foreach ($write in @($script:Run.Create.Requests | Where-Object Method -In @('PATCH', 'PUT', 'DELETE'))) {
                $write.Path | Should -BeLike 'deviceAppManagement/mobileApps/new-*'
            }
        }

        It 'Should plan to delete only the apps and the remediation the create made' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name | Sort-Object)

            $planned | Should -Be @('[smokeps] WinGet App Updates (System)', '7-Zip - [smokeps]', 'Google Chrome - [smokeps]' | Sort-Object)
            @($script:Run.DeletePlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete exactly the objects the create made' {
            $deleted = Get-DeletedId -Requests $script:Run.Delete.Requests

            @($deleted | Sort-Object) | Should -Be @($script:Run.CreatedIds | Sort-Object)
            @($script:Run.Delete.Requests | Where-Object Method -In @('PATCH', 'PUT', 'POST')) | Should -HaveCount 0
        }

        It 'Should leave every pre-existing object as it was' {
            Assert-SeededUnchanged -Run $script:Run
        }

        It 'Should give the smoke results the app and remediation names without the tag' {
            $items = ConvertTo-TestSmokeResult -Results $script:Run.Create.Results -ImportKey 'mobileApps' -Slice apps -Phase create

            @($items | Where-Object outcome -EQ 'created' | ForEach-Object name | Sort-Object) |
                Should -Be @('7-Zip', 'Google Chrome', 'WinGet App Updates (System)' | Sort-Object)
        }

        It 'Should handle every request it was sent' {
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }
}

Describe 'Kit-owned unprefixed remediations when Graph ignores the $filter' {
    BeforeAll {
        # Ownership does not look at the name, so a strict run must not depend on the server applying the filter.
        Mock Invoke-MgGraphRequest {
            $unfilteredUri = if ($Uri -like '*deviceHealthScripts?*') { $Uri -replace '[?&]\$filter=[^&]*', '' } else { $Uri }
            Invoke-HostileTenantRequest -Tenant $script:HostileTenant -Method $Method -Uri $unfilteredUri -Body $Body
        } -ModuleName IntuneHydrationKit
        $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -Seed @({ param($Tenant) Add-OwnedRemediationSeed -Tenant $Tenant })
    }

    It 'Strict: should create, plan and delete only its own remediation' {
        $remediationRequests = @($script:Run.Tenant.Requests | Where-Object { $_.Path -like 'deviceManagement/deviceHealthScripts*' -and $_.Method -eq 'GET' })
        $planned = @($script:Run.DeletePlan.Results | Where-Object { $_.Type -eq 'WinGetRemediation' -and $_.Action -eq 'WouldDelete' })
        $createdRemediations = $script:Run.CreatedIn['deviceManagement/deviceHealthScripts']

        @($remediationRequests | Where-Object Filter) | Should -HaveCount 0 -Because 'this Graph drops the filter'
        ($script:Run.Create.Results | Where-Object Name -EQ '[smokeps] WinGet App Updates (System)').Action | Should -BeExactly 'Created'
        $planned | Should -HaveCount 1
        $planned[0].Name | Should -BeExactly '[smokeps] WinGet App Updates (System)'
        $createdRemediations | Should -HaveCount 1
        @(Get-DeletedId -Requests $script:Run.Delete.Requests | Where-Object { $_ -notin $script:Run.CreatedIn['deviceAppManagement/mobileApps'] }) | Should -Be @($createdRemediations)
        Assert-SeededUnchanged -Run $script:Run
        $script:Run.Tenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'A hand-made WinGet App Updates (System) remediation' {
    BeforeAll {
        $seed = {
            param($Tenant)
            $Tenant.HandMade = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceHealthScripts' -Seeded -Object @{
                displayName = 'WinGet App Updates (System)'; description = 'Made by hand'
            }
        }
        $script:Control = Invoke-AppsScenario -Prefix '[IHD] ' -Import $script:ImportWinGet -Seed $seed -CreateOnly
        $script:Strict = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -Seed $seed -CreateOnly
    }

    It 'Control: should fail the System remediation with a name collision' {
        $system = $script:Control.Create.Results | Where-Object Name -EQ 'WinGet App Updates (System)'

        $system.Action | Should -BeExactly 'Failed'
        $system.Status | Should -BeExactly 'Name collision'
    }

    It 'Strict: should create its own System remediation and leave the hand-made one alone' {
        $system = $script:Strict.Create.Results | Where-Object Name -EQ '[smokeps] WinGet App Updates (System)'

        $system.Action | Should -BeExactly 'Created'
        @($script:Strict.Create.Results | Where-Object Status -EQ 'Name collision') | Should -HaveCount 0
        Assert-SeededUnchanged -Run $script:Strict
        $script:Strict.Tenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'A failed WinGet content upload with the prefix [smokeps]' {
    BeforeAll {
        $script:FailUpload = $true
        try {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -CreateOnly -Seed @(
                { param($Tenant) Add-WinGetAppSeed -Tenant $Tenant }
            )
        } finally {
            $script:FailUpload = $false
        }
    }

    It 'Should report each app as failed and delete only the app it had just created' {
        # Every 'new-*' app was POSTed by this run, so a cleanup DELETE on 'new-*' is a DELETE on an app the run created.
        $apps = @($script:Run.Create.Results | Where-Object Type -EQ 'WinGetWin32App')
        $appPosts = @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq 'deviceAppManagement/mobileApps' })
        $deletes = @($script:Run.Create.Requests | Where-Object Method -EQ 'DELETE')

        $apps | Should -HaveCount $script:WinGetApps.Count
        $apps.Action | ForEach-Object { $_ | Should -BeExactly 'Failed' }
        $appPosts | Should -HaveCount $script:WinGetApps.Count
        $deletes | Should -HaveCount $script:WinGetApps.Count
        foreach ($delete in $deletes) {
            $delete.Path | Should -BeLike 'deviceAppManagement/mobileApps/new-*'
        }
        @($script:Run.Tenant.Collections['deviceAppManagement/mobileApps'] | Where-Object { $_['id'] -like 'new-*' }) | Should -HaveCount 0
        Assert-SeededUnchanged -Run $script:Run
        $script:Run.Tenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'A WinGet upload whose first URL is rejected, with the prefix [smokeps]' {
    BeforeAll {
        $script:RejectFirstUploadPerApp = $true
        $script:UploadCount = 0
        try {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -Seed @(
                { param($Tenant) Add-WinGetAppSeed -Tenant $Tenant }
            )
        } finally {
            $script:RejectFirstUploadPerApp = $false
        }
    }

    It 'Should recreate the app and leave one app that the delete phase removes' {
        $apps = @($script:Run.Create.Results | Where-Object Type -EQ 'WinGetWin32App')
        $appPosts = @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq 'deviceAppManagement/mobileApps' })
        $createDeletes = @($script:Run.Create.Requests | Where-Object Method -EQ 'DELETE')
        $createdApps = @($script:Run.CreatedIn['deviceAppManagement/mobileApps'])

        $apps | Should -HaveCount $script:WinGetApps.Count
        foreach ($app in $apps) {
            $app.Action | Should -BeExactly 'Created'
            $app.Attempts | Should -Be 2
            $app.Id | Should -BeIn $createdApps
        }
        $appPosts | Should -HaveCount (2 * $script:WinGetApps.Count)
        $createDeletes | Should -HaveCount $script:WinGetApps.Count
        foreach ($delete in $createDeletes) {
            $delete.Path | Should -Match '^deviceAppManagement/mobileApps/new-\d+$'
            ($delete.Path -split '/')[-1] | Should -Not -BeIn $apps.Id
        }
        $createdApps | Should -HaveCount $script:WinGetApps.Count
        @($script:Run.Tenant.Requests | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like '*/contentVersions/*' }) | Should -HaveCount 0
        @(Get-DeletedId -Requests $script:Run.Delete.Requests | Where-Object { $_ -in $createdApps } | Sort-Object) | Should -Be @($createdApps | Sort-Object)
        @($script:Run.Tenant.Collections['deviceAppManagement/mobileApps'] | Where-Object { $_['id'] -like 'new-*' }) | Should -HaveCount 0
        Assert-SeededUnchanged -Run $script:Run
        $script:Run.Tenant.Unhandled | Should -HaveCount 0
    }

    It 'Should have the fake tenant refuse a second content version before the first is committed' {
        $tenant = New-HostileTenant -Collection 'deviceAppManagement/mobileApps'
        $appId = Add-HostileTenantObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Object @{ displayName = 'App' }
        $versionsUri = "beta/deviceAppManagement/mobileApps/$appId/microsoft.graph.win32LobApp/contentVersions"

        $null = Invoke-HostileTenantRequest -Tenant $tenant -Method POST -Uri $versionsUri -Body @{}

        { Invoke-HostileTenantRequest -Tenant $tenant -Method POST -Uri $versionsUri -Body @{} } |
            Should -Throw -ExpectedMessage '*BadRequest*'
        $thrown = try { Invoke-HostileTenantRequest -Tenant $tenant -Method POST -Uri $versionsUri -Body @{} } catch { $_ }
        $thrown.ErrorDetails.Message | Should -BeLike '*cannot be updated before the first content version is committed*'
    }
}

Describe 'Mobile apps against a hostile tenant' {
    Context 'Control: the default prefix [IHD]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix '[IHD] ' -Import $script:ImportMobileApp -Seed @({ param($Tenant) Add-MobileAppSeed -Tenant $Tenant })
        }

        It 'Should skip every template as already existing' {
            $script:Run.Create.Results | Should -HaveCount $script:MobileApps.Count
            foreach ($result in $script:Run.Create.Results) {
                $result.Action | Should -BeExactly 'Skipped'
                $result.Status | Should -BeExactly 'Already exists'
                $result.Id | Should -BeIn $script:Run.Tenant.SeededApps
            }
            @($script:Run.Create.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete the [IHD], bare and [IHD]-prefixed apps' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name)
            $deleted = Get-DeletedId -Requests $script:Run.Delete.Requests

            foreach ($app in $script:MobileApps) {
                foreach ($name in "$($app.Name) - [IHD]", $app.Name, "[IHD] $($app.Name)") {
                    $planned | Should -Contain $name
                }
            }
            @($deleted | Sort-Object) | Should -Be @($script:Run.Tenant.SeededApps | Sort-Object)
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }

    Context 'Strict: the prefix [smokeps]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportMobileApp -Seed @({ param($Tenant) Add-MobileAppSeed -Tenant $Tenant })
        }

        It "Should create every template anew as 'X - [smokeps]'" {
            $expected = @($script:MobileApps | ForEach-Object { "$($_.Name) - [smokeps]" } | Sort-Object)

            $script:Run.Create.Results.Action | ForEach-Object { $_ | Should -BeExactly 'Created' }
            @($script:Run.Create.Results.Name | Sort-Object) | Should -Be $expected
            @(Get-HostileTenantCreate -Tenant $script:Run.Tenant -Requests $script:Run.Create.Requests | ForEach-Object Name | Sort-Object) | Should -Be $expected
            Get-HostileTenantWrite -Tenant $script:Run.Tenant -Id $script:Run.Tenant.SeededIds | Should -HaveCount 0
        }

        It 'Should plan and delete only the apps the create made' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name | Sort-Object)

            $planned | Should -Be @($script:MobileApps | ForEach-Object { "$($_.Name) - [smokeps]" } | Sort-Object)
            @(Get-DeletedId -Requests $script:Run.Delete.Requests | Sort-Object) | Should -Be @($script:Run.CreatedIds | Sort-Object)
            Assert-SeededUnchanged -Run $script:Run
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }
}

Describe "Owned 'X - [SMOKEPS]' apps next to unowned 'X - [smokeps]' ones with the prefix [smokeps]" {
    # The case variant is listed second, so a name table that ignores case files it under the exact name.
    BeforeAll {
        $script:WinGetCaseRun = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportWinGet -Seed @({
                param($Tenant)
                foreach ($app in $script:WinGetApps) {
                    $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
                        '@odata.type' = '#microsoft.graph.win32LobApp'; displayName = "$($app.Name) - [smokeps]"; description = 'Made by hand'
                    }
                    $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
                        '@odata.type'           = '#microsoft.graph.win32LobApp'
                        displayName             = "$($app.Name) - [SMOKEPS]"
                        description             = "$($app.Name) - $script:Marker"
                        notes                   = "Imported from WinGet`nWinGetPackageIdentifier: $($app.PackageIdentifier)"
                        committedContentVersion = '1'
                    }
                }
            })
        $script:MobileCaseRun = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportMobileApp -Seed @({
                param($Tenant)
                foreach ($app in $script:MobileApps) {
                    foreach ($seed in @(@{ Name = "$($app.Name) - [smokeps]"; Notes = 'Made by hand' }, @{ Name = "$($app.Name) - [SMOKEPS]"; Notes = $script:Marker })) {
                        $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceAppManagement/mobileApps' -Seeded -Object @{
                            '@odata.type' = '#microsoft.graph.macOSMicrosoftEdgeApp'; displayName = $seed.Name; notes = $seed.Notes
                        }
                    }
                }
            })
    }

    It 'Should create, plan and delete only its own <Kind> apps' -ForEach @(
        @{ Kind = 'WinGet'; RunName = 'WinGetCaseRun'; Apps = 'WinGetApps' }
        @{ Kind = 'mobile'; RunName = 'MobileCaseRun'; Apps = 'MobileApps' }
    ) {
        $run = Get-Variable -Name $RunName -Scope Script -ValueOnly
        $templateApps = Get-Variable -Name $Apps -Scope Script -ValueOnly
        $expected = @($templateApps | ForEach-Object { "$($_.Name) - [smokeps]" } | Sort-Object)
        $appResults = @($run.Create.Results | Where-Object Type -In @('WinGetWin32App', 'MobileApp'))

        $appResults | ForEach-Object { $_.Action | Should -BeExactly 'Created' }
        @($appResults.Name | Sort-Object) | Should -BeExactly $expected
        @($run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | Where-Object Type -In @('WinGetWin32App', 'MobileApp') | ForEach-Object Name | Sort-Object) |
            Should -BeExactly $expected
        @(Get-DeletedId -Requests $run.Delete.Requests | Where-Object { $_ -in $run.CreatedIn['deviceAppManagement/mobileApps'] -or $_ -like 'seed-*' } | Sort-Object) |
            Should -BeExactly @($run.CreatedIn['deviceAppManagement/mobileApps'] | Sort-Object)
        Assert-SeededUnchanged -Run $run
        $run.Tenant.Unhandled | Should -HaveCount 0
    }
}

Describe 'The custom compliance script against a hostile tenant' {
    Context 'Control: the default prefix [IHD]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix '[IHD] ' -Import $script:ImportCompliance -Seed @({ param($Tenant) Add-ComplianceScriptSeed -Tenant $Tenant })
        }

        It 'Should reuse the bare-named script it did not create' {
            $posts = @($script:Run.Create.Requests | Where-Object Method -EQ 'POST')

            @($posts | Where-Object Path -EQ 'deviceManagement/deviceComplianceScripts') | Should -HaveCount 0
            $policy = @($posts | Where-Object Path -EQ 'deviceManagement/deviceCompliancePolicies')
            $policy | Should -HaveCount 1
            $policy[0].Body.displayName | Should -BeExactly '[IHD] Windows Custom Compliance'
            $policy[0].Body.deviceCompliancePolicyScript.deviceComplianceScriptId | Should -BeExactly $script:Run.Tenant.BareScript
        }

        It 'Should never delete a compliance script' {
            @($script:Run.DeletePlan.Results | Where-Object Type -EQ 'ComplianceScript') | Should -HaveCount 0
            @($script:Run.Delete.Requests | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like 'deviceManagement/deviceComplianceScripts/*' }) | Should -HaveCount 0
            Get-DeletedId -Requests $script:Run.Delete.Requests | Should -Be @($script:Run.CreatedIds)
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }

    Context 'Strict: the prefix [smokeps]' {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Seed @({ param($Tenant) Add-ComplianceScriptSeed -Tenant $Tenant })
        }

        It 'Should create its own prefixed and marked script instead of reusing the bare or unmarked one' {
            $scriptPost = @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq 'deviceManagement/deviceComplianceScripts' })
            $policyPost = @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq 'deviceManagement/deviceCompliancePolicies' })
            $scriptIds = $script:Run.CreatedIn['deviceManagement/deviceComplianceScripts']

            $scriptIds | Should -HaveCount 1
            $scriptPost | Should -HaveCount 1
            $scriptPost[0].Body.displayName | Should -BeExactly '[smokeps] Windows Custom Compliance Script'
            $scriptPost[0].Body.description | Should -BeLike "*$script:Marker"
            $policyPost | Should -HaveCount 1
            $policyPost[0].Body.displayName | Should -BeExactly '[smokeps] Windows Custom Compliance'
            $policyPost[0].Body.deviceCompliancePolicyScript.deviceComplianceScriptId | Should -BeExactly $scriptIds[0]
            Get-HostileTenantWrite -Tenant $script:Run.Tenant -Id $script:Run.Tenant.SeededIds | Should -HaveCount 0
        }

        It 'Should plan to delete the policy and its script' {
            $planned = @($script:Run.DeletePlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name | Sort-Object)

            $planned | Should -Be @('[smokeps] Windows Custom Compliance', '[smokeps] Windows Custom Compliance Script' | Sort-Object)
            @($script:Run.DeletePlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete the script after the policy and nothing else' {
            $deletes = @($script:Run.Delete.Requests | Where-Object Method -EQ 'DELETE')
            $policyIndex = [array]::FindIndex([object[]]$deletes, [Predicate[object]] { param($r) $r.Path -like 'deviceManagement/deviceCompliancePolicies/*' })
            $scriptIndex = [array]::FindIndex([object[]]$deletes, [Predicate[object]] { param($r) $r.Path -like 'deviceManagement/deviceComplianceScripts/*' })

            @(Get-DeletedId -Requests $deletes | Sort-Object) | Should -Be @($script:Run.CreatedIds | Sort-Object)
            $policyIndex | Should -BeGreaterOrEqual 0
            $scriptIndex | Should -BeGreaterThan $policyIndex
            ($script:Run.Delete.Results | Where-Object Type -EQ 'ComplianceScript').Action | Should -BeExactly 'Deleted'
            Assert-SeededUnchanged -Run $script:Run
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }

        It 'Should report the script once in the plan and once in the delete, and send one DELETE for it' {
            @($script:Run.DeletePlan.Results | Where-Object Type -EQ 'ComplianceScript') | Should -HaveCount 1
            @($script:Run.Delete.Results | Where-Object Type -EQ 'ComplianceScript') | Should -HaveCount 1
            @($script:Run.Delete.Requests | Where-Object { $_.Method -eq 'DELETE' -and $_.Path -like 'deviceManagement/deviceComplianceScripts/*' }) | Should -HaveCount 1
        }
    }

    Context 'Strict: the script list does not show the script the run created' {
        BeforeAll {
            # A live run listed the compliance scripts 37 seconds after it created one, and the list did
            # not have it. The policy that uses the script still names it.
            $script:HideScriptList = $false
            Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit -ParameterFilter {
                $script:HideScriptList -and $Method -eq 'GET' -and $Uri -like 'beta/deviceManagement/deviceComplianceScripts`?*'
            }

            $script:LagTenant = New-HostileTenant -Collection $script:Collections
            $null = Invoke-AppsPhase -Tenant $script:LagTenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $false -DryRun $false
            $script:LagScriptId = @($script:LagTenant.Collections['deviceManagement/deviceComplianceScripts'] | Where-Object { $_['id'] -like 'new-*' })[0]['id']
            $script:HideScriptList = $true
            try {
                $script:LagPlan = Invoke-AppsPhase -Tenant $script:LagTenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $true -DryRun $true
                $script:LagDelete = Invoke-AppsPhase -Tenant $script:LagTenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $true -DryRun $false
            } finally {
                $script:HideScriptList = $false
            }
        }

        It 'Should still plan to delete the script under -WhatIf, and send no write' {
            $planned = @($script:LagPlan.Results | Where-Object Action -EQ 'WouldDelete' | ForEach-Object Name | Sort-Object)
            $scriptResult = @($script:LagPlan.Results | Where-Object Type -EQ 'ComplianceScript')

            $planned | Should -Be @('[smokeps] Windows Custom Compliance', '[smokeps] Windows Custom Compliance Script' | Sort-Object)
            $scriptResult | Should -HaveCount 1
            $scriptResult[0].Id | Should -BeExactly $script:LagScriptId
            @($script:LagPlan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It 'Should delete the script once, after the policy' {
            $deletes = @($script:LagDelete.Requests | Where-Object Method -EQ 'DELETE')
            $policyIndex = [array]::FindIndex([object[]]$deletes, [Predicate[object]] { param($r) $r.Path -like 'deviceManagement/deviceCompliancePolicies/*' })
            $scriptDeletes = @($deletes | Where-Object Path -EQ "deviceManagement/deviceComplianceScripts/$script:LagScriptId")
            $scriptResult = @($script:LagDelete.Results | Where-Object Type -EQ 'ComplianceScript')

            $scriptDeletes | Should -HaveCount 1
            $policyIndex | Should -BeGreaterOrEqual 0
            [array]::IndexOf($deletes, $scriptDeletes[0]) | Should -BeGreaterThan $policyIndex
            $scriptResult | Should -HaveCount 1
            $scriptResult[0].Action | Should -BeExactly 'Deleted'
            Get-HostileTenantObject -Tenant $script:LagTenant -Id $script:LagScriptId | Should -BeNullOrEmpty
            $script:LagTenant.Unhandled | Should -HaveCount 0
        }
    }

    Context "Strict: a marked '[SMOKEPS] Windows Custom Compliance Script'" {
        BeforeAll {
            $script:Run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Seed @({
                    param($Tenant)
                    $null = Add-HostileTenantObject -Tenant $Tenant -Collection 'deviceManagement/deviceComplianceScripts' -Seeded -Object @{
                        displayName = "[SMOKEPS] $script:ScriptName"; description = "Seeded - $script:Marker"
                    }
                })
        }

        It 'Should create and use its own script, and neither reuse nor delete the variant' {
            $scriptIds = $script:Run.CreatedIn['deviceManagement/deviceComplianceScripts']
            $policyPost = @($script:Run.Create.Requests | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq 'deviceManagement/deviceCompliancePolicies' })

            $scriptIds | Should -HaveCount 1
            $policyPost | Should -HaveCount 1
            $policyPost[0].Body.deviceCompliancePolicyScript.deviceComplianceScriptId | Should -BeExactly $scriptIds[0]
            @(Get-DeletedId -Requests $script:Run.Delete.Requests | Sort-Object) | Should -BeExactly @($script:Run.CreatedIds | Sort-Object)
            Assert-SeededUnchanged -Run $script:Run
            $script:Run.Tenant.Unhandled | Should -HaveCount 0
        }
    }

    Context 'Strict: the run left its script but no policy' {
        BeforeAll {
            $script:LeftoverTenant = New-HostileTenant -Collection $script:Collections
            $script:LeftoverScript = Add-HostileTenantObject -Tenant $script:LeftoverTenant -Collection 'deviceManagement/deviceComplianceScripts' -Object @{
                displayName = "$script:SmokePrefix$script:ScriptName"; description = "Left over - $script:Marker"
            }
        }

        It 'Should only plan to delete the script under -WhatIf' {
            $plan = Invoke-AppsPhase -Tenant $script:LeftoverTenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $true -DryRun $true

            @($plan.Results | ForEach-Object { "$($_.Action) $($_.Name)" }) | Should -BeExactly @("WouldDelete $script:SmokePrefix$script:ScriptName")
            @($plan.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
        }

        It "Should delete nothing when the caller's ShouldProcess declines, as -Confirm answered No or No to All does" {
            function Invoke-DecliningCaller {
                # Run with -WhatIf, its ShouldProcess returns $false while it runs; the cleanup is told this is no dry run.
                [CmdletBinding(SupportsShouldProcess)]
                [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'The cleanup calls ShouldProcess on this cmdlet')]
                param([string]$Path)

                InModuleScope IntuneHydrationKit -Parameters @{ Caller = $PSCmdlet; Path = $Path } {
                    Remove-HydrationComplianceScript -TemplateFiles @(Get-ChildItem -Path $Path -Filter '*.json' -File) -CommandRuntime $Caller -WhatIfEnabled $false
                }
            }
            $start = $script:LeftoverTenant.Requests.Count
            $script:HostileTenant = $script:LeftoverTenant
            Set-TestImportPrefix -Prefix $script:SmokePrefix
            try {
                $results = Invoke-DecliningCaller -Path $script:ComplianceTemplatePath -WhatIf
            } finally {
                Set-TestImportPrefix -Prefix '[IHD] '
            }

            @($results) | Should -HaveCount 0
            @($script:LeftoverTenant.Requests | Select-Object -Skip $start | Where-Object Method -NE 'GET') | Should -HaveCount 0
            Get-HostileTenantObject -Tenant $script:LeftoverTenant -Id $script:LeftoverScript | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Strict: a policy outside the template set still uses the script' {
        BeforeAll {
            $tenant = New-HostileTenant -Collection $script:Collections
            Add-ComplianceScriptSeed -Tenant $tenant
            $script:Create = Invoke-AppsPhase -Tenant $tenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $false -DryRun $false
            $scriptId = @($tenant.Collections['deviceManagement/deviceComplianceScripts'] | Where-Object { $_['id'] -like 'new-*' })[0]['id']
            $script:HandMadePolicy = Add-HostileTenantObject -Tenant $tenant -Collection 'deviceManagement/deviceCompliancePolicies' -Seeded -Object @{
                displayName = '[smokeps] Hand-made custom compliance'; description = 'Made by hand'
                deviceCompliancePolicyScript = @{ deviceComplianceScriptId = $scriptId }
            }
            $script:Delete = Invoke-AppsPhase -Tenant $tenant -Prefix $script:SmokePrefix -Import $script:ImportCompliance -Delete $true -DryRun $false
            $script:InUseTenant = $tenant
            $script:InUseScriptId = $scriptId
        }

        It 'Should report the script as skipped because it is in use, not throw' {
            $result = $script:Delete.Results | Where-Object Type -EQ 'ComplianceScript'

            $result.Action | Should -BeExactly 'Skipped'
            $result.Status | Should -BeExactly 'Not deleted: in use by a compliance policy'
            $result.HttpStatus | Should -Be 400
            Get-HostileTenantWrite -Tenant $script:InUseTenant -Id $script:InUseTenant.SeededIds | Should -HaveCount 0
            Get-HostileTenantObject -Tenant $script:InUseTenant -Id $script:InUseScriptId | Should -Not -BeNullOrEmpty
            Get-HostileTenantObject -Tenant $script:InUseTenant -Id $script:HandMadePolicy | Should -Not -BeNullOrEmpty
            ($script:Delete.Results | Where-Object Type -EQ 'CompliancePolicy').Action | Should -BeExactly 'Deleted'
        }

        It 'Should turn the skip into skipped-inuse and the names into tag-free names in the smoke results' {
            $items = ConvertTo-TestSmokeResult -Results $script:Delete.Results -ImportKey 'complianceTemplates' -Slice core -Phase delete

            ($items | Where-Object rawName -EQ '[smokeps] Windows Custom Compliance Script').outcome | Should -BeExactly 'skipped-inuse'
            ($items | Where-Object rawName -EQ '[smokeps] Windows Custom Compliance Script').name | Should -BeExactly 'Windows Custom Compliance Script'
            ($items | Where-Object rawName -EQ '[smokeps] Windows Custom Compliance').outcome | Should -BeExactly 'deleted'
        }
    }
}

Describe 'Assert-SeededUnchanged' {
    It 'Should fail on a write whose body names a pre-existing object below level 20' {
        # A settings catalog body nests children deeper than 20 levels; put the seeded id at level 25.
        # The import stands in for the create phase: it records one write and ignores the phase arguments.
        $deepWrite = {
            $body = @{ id = $script:HostileTenant.SeededIds[0] }
            foreach ($level in 1..25) { $body = @{ children = @($body) } }
            $script:HostileTenant.Requests.Add(@{ Method = 'POST'; Path = 'deviceManagement/deviceCompliancePolicies'; Body = $body })
        }
        $run = Invoke-AppsScenario -Prefix $script:SmokePrefix -Import $deepWrite -CreateOnly -Seed @({ param($Tenant) Add-ComplianceScriptSeed -Tenant $Tenant })

        { Assert-SeededUnchanged -Run $run } | Should -Throw -ExpectedMessage '*but got collection with size 1*'
    }
}
