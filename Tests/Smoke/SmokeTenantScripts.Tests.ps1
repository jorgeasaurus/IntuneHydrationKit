#Requires -Modules Pester

# The harness scripts that read or change the tenant: the inventory, the sweeper, the inventory compare and
# the delete plan check. Graph is the in-process fake tenant of scripts/smoke/SmokeFakeTenant.ps1.

BeforeAll {
    $script:ScriptDir = Join-Path $PSScriptRoot '../../scripts/smoke'
    Import-Module (Join-Path $script:ScriptDir 'SmokeCommon.psm1') -Force
    Import-Module (Join-Path $script:ScriptDir 'SmokeTenant.psm1') -Force
    . (Join-Path $script:ScriptDir 'SmokeFakeTenant.ps1')

    $script:Token = ConvertTo-SecureString -String ([guid]::NewGuid().ToString('N')) -AsPlainText -Force
    $script:CollectionOrder = @((Get-SmokeCollection).Path)

    # Mock bodies run in a child scope of the script under test, so they read the tenant by this unqualified name.
    Mock Invoke-RestMethod {
        Set-StrictMode -Off
        Invoke-HostileTenantRequest -Tenant $HarnessTestTenant -Method $Method -Uri $Uri -Body $Body
    } -ModuleName SmokeTenant
    Mock Start-Sleep {} -ModuleName SmokeTenant

    function New-TestTenant {
        $tenant = New-HostileTenant -Collection ($script:CollectionOrder + 'subscribedSkus')
        $null = Add-HostileTenantObject -Tenant $tenant -Collection 'subscribedSkus' -Object @{ skuPartNumber = 'SPE_E3' }
        $script:HarnessTestTenant = $tenant
        return $tenant
    }

    function Add-TestObject {
        param([hashtable]$Tenant, [string]$Collection, [string]$Name, [hashtable]$Extra = @{})

        $nameProperty = if ($Collection -in 'deviceManagement/configurationPolicies', 'deviceManagement/compliancePolicies') { 'name' } else { 'displayName' }
        $object = @{ $nameProperty = $Name; lastModifiedDateTime = '2026-01-01T00:00:00Z' }
        foreach ($key in $Extra.Keys) { $object[$key] = $Extra[$key] }
        return Add-HostileTenantObject -Tenant $Tenant -Collection $Collection -Object $object -Seeded
    }

    function Invoke-TestScript {
        param([string]$Name, [hashtable]$Parameters)

        $global:LASTEXITCODE = 0
        $output = & (Join-Path $script:ScriptDir $Name) @Parameters 6>&1 | Out-String
        return @{ ExitCode = $LASTEXITCODE; Output = $output }
    }

    function Get-DeletedPath {
        param([hashtable]$Tenant)
        return @($Tenant.Requests | Where-Object Method -EQ 'DELETE' | ForEach-Object Path)
    }

    function Write-TestJson {
        param($InputObject, [string]$Name)
        $path = Join-Path $TestDrive $Name
        Write-SmokeJson -InputObject $InputObject -Path $path
        return $path
    }
}

Describe 'Get-HostileTenantWrite' {
    BeforeAll {
        # A settings catalog body nests children deeper than 20 levels; put the id at level 25.
        $deep = @{ id = 'seeded-deep' }
        foreach ($level in 1..25) { $deep = @{ children = @($deep) } }
        $script:WriteTenant = New-HostileTenant -Collection @('groups')
        $script:WriteTenant.Requests.Add(@{ Method = 'POST'; Path = 'deviceManagement/configurationPolicies'; Body = $deep })
        $script:WriteTenant.Requests.Add(@{ Method = 'PATCH'; Path = 'groups/seeded-path'; Body = @{ displayName = 'x' } })
        $script:WriteTenant.Requests.Add(@{ Method = 'GET'; Path = 'groups/seeded-path'; Body = $null })
        $script:WriteTenant.Requests.Add(@{ Method = 'POST'; Path = 'groups'; Body = @{ displayName = 'unrelated' } })
    }

    It 'Should return each write whose path or body names an id, at any body depth, without a warning' {
        $writes = @(Get-HostileTenantWrite -Tenant $script:WriteTenant -Id @('seeded-deep', 'seeded-path') -WarningVariable jsonWarnings)

        $writes | ForEach-Object { "$($_.Method) $($_.Path)" } | Should -Be @('POST deviceManagement/configurationPolicies', 'PATCH groups/seeded-path')
        $jsonWarnings | Should -BeNullOrEmpty
    }

    It 'Should return nothing when no write names an id' {
        @(Get-HostileTenantWrite -Tenant $script:WriteTenant -Id @('other-id')) | Should -HaveCount 0
    }
}

Describe 'Test-SmokeName -CaseSensitive' {
    It 'Tests <Name> for <Tag>: <Expected>' -ForEach @(
        @{ Name = '[smokeps] X'; Tag = '[smokeps]'; Expected = $true }
        @{ Name = 'X - [smokeweb]'; Tag = '[smokeweb] '; Expected = $true }
        @{ Name = '[SMOKEPS] X'; Tag = '[smokeps]'; Expected = $false }
        @{ Name = 'X - [SmokeWeb]'; Tag = '[smokeweb]'; Expected = $false }
    ) {
        Test-SmokeName -Name $Name -Tag $Tag -CaseSensitive | Should -Be $Expected
        Test-SmokeName -Name $Name -Tag $Tag | Should -BeTrue
    }
}

Describe 'Invoke-SmokeGraphRequest' {
    BeforeEach {
        $script:RequestState = @{ Calls = 0; FailFirst = 1; Exception = $null }
        Mock Invoke-RestMethod {
            $RequestState.Calls++
            if ($RequestState.Calls -le $RequestState.FailFirst) { throw $RequestState.Exception }
            return @{ id = 'object-1' }
        } -ModuleName SmokeTenant
    }

    It 'Sends <Method> again after <Case>' -ForEach @(
        @{ Method = 'GET'; Case = 'a lost connection'; Exception = [System.Net.Http.HttpRequestException]::new('An error occurred while sending the request.') }
        @{ Method = 'GET'; Case = 'a timeout'; Exception = [System.Threading.Tasks.TaskCanceledException]::new('The request was canceled.') }
    ) {
        $script:RequestState.Exception = $Exception

        (Invoke-SmokeGraphRequest -Method $Method -Uri 'https://graph.microsoft.com/beta/groups/1' -AccessToken $script:Token).id | Should -Be 'object-1'

        $script:RequestState.Calls | Should -Be 2
        Should -Invoke Invoke-RestMethod -ModuleName SmokeTenant -Times 2 -Exactly -ParameterFilter { $TimeoutSec -eq 60 }
    }

    It 'Sends DELETE only once when the connection is lost' {
        $script:RequestState.Exception = [System.Net.Http.HttpRequestException]::new('Connection lost')

        { Invoke-SmokeGraphRequest -Method DELETE -Uri 'https://graph.microsoft.com/beta/groups/1' -AccessToken $script:Token } | Should -Throw '*Connection lost*'

        $script:RequestState.Calls | Should -Be 1
    }

    It 'Stops after three retries of a lost connection' {
        $script:RequestState.FailFirst = 99
        $script:RequestState.Exception = [System.Net.Http.HttpRequestException]::new('Connection lost')

        { Invoke-SmokeGraphRequest -Method GET -Uri 'https://graph.microsoft.com/beta/groups/1' -AccessToken $script:Token } | Should -Throw '*Connection lost*'

        $script:RequestState.Calls | Should -Be 4
    }

    It 'Does not retry an error that is not from the connection' {
        $script:RequestState.Exception = [System.InvalidOperationException]::new('Bad input')

        { Invoke-SmokeGraphRequest -Method GET -Uri 'https://graph.microsoft.com/beta/groups/1' -AccessToken $script:Token } | Should -Throw '*Bad input*'

        $script:RequestState.Calls | Should -Be 1
    }
}

Describe 'Get-SmokeInventory' {
    BeforeAll {
        $tenant = New-TestTenant
        $script:PolicyId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[IHD] Policy'
        $script:CaId = Add-TestObject -Tenant $tenant -Collection 'identity/conditionalAccess/policies' -Name 'Hand-made CA' -Extra @{ state = 'enabledForReportingButNotEnforced'; modifiedDateTime = '2026-02-02T00:00:00Z' }
        $script:AppId = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name '7-Zip - [IHD]' -Extra @{ committedContentVersion = '3'; size = 4096 }
        foreach ($index in 1..5) {
            $null = Add-TestObject -Tenant $tenant -Collection 'groups' -Name "Group $index"
        }
        $tenant.PageSize = 2
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq 'deviceManagement/deviceHealthScripts') {
                    return @{ Status = 403; Body = @{ error = @{ code = 'Forbidden'; message = 'No licence' } } }
                }
            })
        $script:InventoryPath = Join-Path $TestDrive 'inventory.json'
        $script:Run = Invoke-TestScript -Name 'Get-SmokeInventory.ps1' -Parameters @{ AccessToken = $script:Token; OutFile = $script:InventoryPath }
        $script:Inventory = Read-SmokeJson -Path $script:InventoryPath
    }

    It 'Reads every collection of the fixed list and nothing else' {
        $script:Run.ExitCode | Should -Be 0
        @($script:Inventory.collections.Keys) | Should -Be $script:CollectionOrder
        @($script:HarnessTestTenant.Requests | Where-Object Method -NE 'GET') | Should -HaveCount 0
    }

    It 'Records id, name and the change timestamp, with the name property of each type' {
        $policy = $script:Inventory.collections['deviceManagement/configurationPolicies'].objects[0]

        $policy.id | Should -Be $script:PolicyId
        $policy.name | Should -BeExactly '[IHD] Policy'
        ([datetime]$policy.modified).ToUniversalTime().ToString('o') | Should -Be '2026-01-01T00:00:00.0000000Z'
    }

    It 'Records the state and modifiedDateTime of Conditional Access policies' {
        $policy = $script:Inventory.collections['identity/conditionalAccess/policies'].objects[0]

        $policy.state | Should -BeExactly 'enabledForReportingButNotEnforced'
        ([datetime]$policy.modified).ToUniversalTime().ToString('o') | Should -Be '2026-02-02T00:00:00.0000000Z'
    }

    It 'Records committedContentVersion and size of mobile apps' {
        $app = $script:Inventory.collections['deviceAppManagement/mobileApps'].objects[0]

        $app.committedContentVersion | Should -Be '3'
        $app.size | Should -Be '4096'
    }

    It 'Follows @odata.nextLink so no page is lost' {
        @($script:Inventory.collections['groups'].objects) | Should -HaveCount 5
        @($script:HarnessTestTenant.Requests | Where-Object { $_.Path -eq 'groups' }).Count | Should -Be 3
    }

    It 'Records a collection it cannot read as not readable, with the status' {
        $entry = $script:Inventory.collections['deviceManagement/deviceHealthScripts']

        $entry.readable | Should -BeFalse
        $entry.status | Should -Be 403
    }

    It 'Records a licence-gated collection that answers <Status> as not readable' -ForEach @(
        @{ Collection = 'deviceManagement/windowsDriverUpdateProfiles'; Status = 400 }
        @{ Collection = 'deviceManagement/deviceHealthScripts'; Status = 404 }
    ) {
        $tenant = New-TestTenant
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq $Collection) {
                    return @{ Status = $Status; Body = @{ error = @{ code = 'BadRequest'; message = 'Feature not enabled' } } }
                }
            }.GetNewClosure())
        $outFile = Join-Path $TestDrive "gated-$Status.json"

        & (Join-Path $script:ScriptDir 'Get-SmokeInventory.ps1') -AccessToken $script:Token -OutFile $outFile 3>$null 6>$null

        (Read-SmokeJson -Path $outFile).collections[$Collection].status | Should -Be $Status
    }

    It 'Fails without writing the inventory, after reading every other collection, when <Case>' -ForEach @(
        @{ Case = 'the token is refused'; Collection = 'deviceManagement/deviceHealthScripts'; Status = 401 }
        @{ Case = 'throttling outlasts the retries'; Collection = 'deviceManagement/configurationPolicies'; Status = 429 }
        @{ Case = 'Graph keeps failing'; Collection = 'groups'; Status = 503 }
        @{ Case = 'a collection that needs no licence is forbidden'; Collection = 'identity/conditionalAccess/policies'; Status = 403 }
    ) {
        $tenant = New-TestTenant
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq $Collection) {
                    return @{ Status = $Status; Body = @{ error = @{ code = 'Failure'; message = 'Failure' } } }
                }
            }.GetNewClosure())
        $outFile = Join-Path $TestDrive "failed-$Status.json"

        { & (Join-Path $script:ScriptDir 'Get-SmokeInventory.ps1') -AccessToken $script:Token -OutFile $outFile 3>$null 6>$null } | Should -Throw "*$Collection*HTTP $Status*"

        $outFile | Should -Not -Exist
        $listed = @($tenant.Requests | Where-Object Method -EQ 'GET' | ForEach-Object Path | Select-Object -Unique)
        foreach ($path in $script:CollectionOrder) {
            $listed | Should -Contain $path
        }
    }

    It 'Records the SKUs' {
        $script:Inventory.skus | Should -Be @('SPE_E3')
    }

    It 'Refuses an @odata.nextLink to another host' {
        $tenant = New-TestTenant
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                $null = $Method
                if ($Path -eq 'groups') {
                    return @{ Status = 200; Body = @{ value = @(); '@odata.nextLink' = 'https://attacker.example/groups?page=2' } }
                }
            })

        { & (Join-Path $script:ScriptDir 'Get-SmokeInventory.ps1') -AccessToken $script:Token -OutFile (Join-Path $TestDrive 'foreign.json') 6>$null } | Should -Throw '*another host*'
    }

    It 'Omits stale smoke-named list entries whose point GET reports gone when -ConfirmTag is set' {
        $tenant = New-TestTenant
        $scriptId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceComplianceScripts' -Name '[smokeps] Windows Custom Compliance Script'
        $policyId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[smokeweb] Stale Policy'
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq "deviceManagement/deviceComplianceScripts/$scriptId") {
                    return @{ Status = 404; Body = @{ error = @{ code = 'NotFound'; message = 'Resource not found' } } }
                }
                if ($Method -eq 'GET' -and $Path -eq "deviceManagement/configurationPolicies/$policyId") {
                    return @{ Status = 400; Body = @{ error = @{ code = 'ResourceNotFound'; message = 'An error has occurred' } } }
                }
            }.GetNewClosure())
        $outFile = Join-Path $TestDrive 'confirm-stale.json'

        $run = Invoke-TestScript -Name 'Get-SmokeInventory.ps1' -Parameters @{
            AccessToken = $script:Token; OutFile = $outFile; ConfirmTag = @('[smokeps]', '[smokeweb]')
        }
        $inventory = Read-SmokeJson -Path $outFile

        $run.ExitCode | Should -Be 0
        @($inventory.collections['deviceManagement/deviceComplianceScripts'].objects) | Should -HaveCount 0
        @($inventory.collections['deviceManagement/configurationPolicies'].objects) | Should -HaveCount 0
        @($tenant.Requests | Where-Object { $_.Method -eq 'GET' -and $_.Path -eq "deviceManagement/deviceComplianceScripts/$scriptId" }) | Should -HaveCount 1
        @($tenant.Requests | Where-Object { $_.Method -eq 'GET' -and $_.Path -eq "deviceManagement/configurationPolicies/$policyId" }) | Should -HaveCount 1
        $run.Output | Should -Match ([regex]::Escape("deviceManagement/deviceComplianceScripts/$scriptId") + '.*' + [regex]::Escape('[smokeps] Windows Custom Compliance Script') + '.*HTTP 404')
        $run.Output | Should -Match ([regex]::Escape("deviceManagement/configurationPolicies/$policyId") + '.*' + [regex]::Escape('[smokeweb] Stale Policy') + '.*HTTP 400')
    }

    It 'Keeps confirmed smoke-named objects and skips point GETs for non-smoke objects' {
        $tenant = New-TestTenant
        $liveScriptId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceComplianceScripts' -Name '[smokeps] Live Compliance Script'
        $liveAppId = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name '7-Zip - [smokeweb]' -Extra @{ committedContentVersion = '2'; size = 1024 }
        $kitPolicyId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[IHD] Kit Policy'
        $caseVariantId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[SMOKEPS] Case Variant'
        $outFile = Join-Path $TestDrive 'confirm-live.json'

        $run = Invoke-TestScript -Name 'Get-SmokeInventory.ps1' -Parameters @{
            AccessToken = $script:Token; OutFile = $outFile; ConfirmTag = @('[smokeps] ', '[smokeweb]')
        }
        $inventory = Read-SmokeJson -Path $outFile

        $run.ExitCode | Should -Be 0
        @($inventory.collections['deviceManagement/deviceComplianceScripts'].objects.id) | Should -Be @($liveScriptId)
        @($inventory.collections['deviceAppManagement/mobileApps'].objects.id) | Should -Be @($liveAppId)
        @($inventory.collections['deviceManagement/configurationPolicies'].objects.id | Sort-Object) | Should -Be @($kitPolicyId, $caseVariantId | Sort-Object)
        $pointGets = @($tenant.Requests | Where-Object { $_.Method -eq 'GET' -and $_.Path -notin ($script:CollectionOrder + 'subscribedSkus') } | ForEach-Object Path | Sort-Object)
        $pointGets | Should -Be @("deviceAppManagement/mobileApps/$liveAppId", "deviceManagement/deviceComplianceScripts/$liveScriptId")
    }

    It 'Makes no point GETs for smoke-named objects when -ConfirmTag is omitted' {
        $tenant = New-TestTenant
        $smokeId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceComplianceScripts' -Name '[smokeps] Unconfirmed Script'
        $outFile = Join-Path $TestDrive 'confirm-omitted.json'

        $run = Invoke-TestScript -Name 'Get-SmokeInventory.ps1' -Parameters @{ AccessToken = $script:Token; OutFile = $outFile }

        $run.ExitCode | Should -Be 0
        @($tenant.Requests | Where-Object { $_.Method -eq 'GET' -and $_.Path -eq "deviceManagement/deviceComplianceScripts/$smokeId" }) | Should -HaveCount 0
        @((Read-SmokeJson -Path $outFile).collections['deviceManagement/deviceComplianceScripts'].objects.id) | Should -Be @($smokeId)
    }

    It 'Fails without writing the inventory when confirming a smoke-named object returns <Status> <Code>' -ForEach @(
        @{ Collection = 'deviceManagement/deviceComplianceScripts'; Status = 503; Code = 'ServiceUnavailable' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 401; Code = 'InvalidAuthenticationToken' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 400; Code = 'BadRequest' }
        @{ Collection = 'deviceManagement/deviceHealthScripts'; Status = 403; Code = 'Forbidden' }
    ) {
        $tenant = New-TestTenant
        $id = Add-TestObject -Tenant $tenant -Collection $Collection -Name '[smokeps] Probe Object'
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq "$Collection/$id") {
                    return @{ Status = $Status; Body = @{ error = @{ code = $Code; message = 'Failure' } } }
                }
            }.GetNewClosure())
        $outFile = Join-Path $TestDrive "confirm-failed-$Status-$Code.json"

        { & (Join-Path $script:ScriptDir 'Get-SmokeInventory.ps1') -AccessToken $script:Token -OutFile $outFile -ConfirmTag '[smokeps]', '[smokeweb]' 3>$null 6>$null } | Should -Throw "*$Collection/$id*HTTP $Status*"

        $outFile | Should -Not -Exist
    }

    It 'Refuses a non-smoke tag in -ConfirmTag' {
        $null = New-TestTenant

        { & (Join-Path $script:ScriptDir 'Get-SmokeInventory.ps1') -AccessToken $script:Token -OutFile (Join-Path $TestDrive 'confirm-ihd.json') -ConfirmTag '[IHD]' 6>$null } | Should -Throw '*not a smoke prefix*'
    }
}

Describe 'Remove-SmokeObject against a hostile tenant' {
    BeforeAll {
        function New-SweepTenant {
            $tenant = New-TestTenant
            $ids = @{}
            $ids.SmokeScript = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceComplianceScripts' -Name '[smokeps] Compliance script'
            $ids.SmokeCompliance = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceCompliancePolicies' -Name '[smokeps] Compliance policy' -Extra @{
                deviceCompliancePolicyScript = @{ deviceComplianceScriptId = $ids.SmokeScript }
            }
            $ids.PsPolicy = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[smokeps] Policy'
            $ids.WebPolicy = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[smokeweb] Policy'
            $ids.PsApp = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name '7-Zip - [smokeps]'
            $ids.WebApp = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name 'Company Portal - [smokeweb]'
            $ids.DisabledCa = Add-TestObject -Tenant $tenant -Collection 'identity/conditionalAccess/policies' -Name '[smokeps] Block legacy authentication' -Extra @{ state = 'disabled' }
            $ids.EnabledCa = Add-TestObject -Tenant $tenant -Collection 'identity/conditionalAccess/policies' -Name '[smokeweb] Require MFA' -Extra @{ state = 'enabled' }
            $ids.WebFilter = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/assignmentFilters' -Name '[smokeweb] Filter'
            $ids.PsGroup = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[smokeps] Windows - All Devices'

            $ids.CasePolicy = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[SMOKEPS] Policy'
            $ids.CaseApp = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name '7-Zip - [SMOKEPS]'
            $ids.CaseWeb = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/assignmentFilters' -Name '[SmokeWeb] Filter'
            $ids.LeadingSpace = Add-TestObject -Tenant $tenant -Collection 'groups' -Name ' [smokeps] Leading space'
            $ids.KitPolicy = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[IHD] Policy'
            $ids.KitApp = Add-TestObject -Tenant $tenant -Collection 'deviceAppManagement/mobileApps' -Name '7-Zip - [IHD]'
            $ids.BareCa = Add-TestObject -Tenant $tenant -Collection 'identity/conditionalAccess/policies' -Name 'Block legacy authentication' -Extra @{ state = 'disabled' }
            $ids.KitGroup = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[IHD] Windows - All Devices'
            $ids.Renamed = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/deviceConfigurations' -Name 'Renamed by someone'
            return @{ Tenant = $tenant; Ids = $ids }
        }

        $script:SmokeKeys = 'SmokeScript', 'SmokeCompliance', 'PsPolicy', 'WebPolicy', 'PsApp', 'WebApp', 'DisabledCa', 'WebFilter', 'PsGroup'
        $script:ForeignKeys = 'CasePolicy', 'CaseApp', 'CaseWeb', 'LeadingSpace', 'KitPolicy', 'KitApp', 'BareCa', 'KitGroup', 'Renamed'
    }

    Context 'A live sweep of both tags with recorded ids' {
        BeforeAll {
            $script:Sweep = New-SweepTenant
            $ids = $script:Sweep.Ids
            $createdIds = Write-TestJson -Name 'created-ids.json' -InputObject @(
                # Smoke-named and recorded, with a url that points at a kit object: the url must never be used.
                [ordered]@{ category = 'openIntuneBaseline'; objectType = 'deviceManagement/configurationPolicies'; id = $ids.PsPolicy; rawName = '[smokeps] Policy'; url = "https://graph.microsoft.com/beta/deviceManagement/configurationPolicies/$($ids.KitPolicy)" }
                # Recorded but no longer smoke-named.
                [ordered]@{ category = 'openIntuneBaseline'; objectType = $null; id = $ids.Renamed; rawName = '[smokeps] Renamed'; url = $null }
                # A skip-only lookup recorded the id of a case variant.
                [ordered]@{ category = 'openIntuneBaseline'; objectType = 'not/a/collection'; id = $ids.CasePolicy; rawName = '[smokeps] Policy'; url = $null }
                # Gone already.
                [ordered]@{ category = 'deviceFilters'; objectType = 'deviceManagement/assignmentFilters'; id = 'gone-0001'; rawName = '[smokeps] Gone'; url = $null }
                # Not an id.
                [ordered]@{ category = 'deviceFilters'; objectType = $null; id = '../groups/x'; rawName = '[smokeps] Bad'; url = $null }
            )
            $script:ReportPath = Join-Path $TestDrive 'sweep-live.json'
            $script:Run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{
                Tag = '[smokeps]', '[smokeweb]'; AccessToken = $script:Token; OutFile = $script:ReportPath; CreatedIdsPath = $createdIds, (Join-Path $TestDrive 'missing.json')
            }
            $script:Report = Read-SmokeJson -Path $script:ReportPath
            $script:Deleted = Get-DeletedPath -Tenant $script:Sweep.Tenant
        }

        It 'Deletes every smoke-named object of both tags, prefix and suffix form' {
            foreach ($key in $script:SmokeKeys | Where-Object { $_ -ne 'EnabledCa' }) {
                $id = $script:Sweep.Ids[$key]
                @($script:Deleted | Where-Object { $_ -like "*/$id" }) | Should -HaveCount 1 -Because "$key is smoke-named"
                Get-HostileTenantObject -Tenant $script:Sweep.Tenant -Id $id | Should -BeNullOrEmpty
            }
        }

        It 'Never deletes a case variant, a kit object, a bare name or a recorded id that is not smoke-named' {
            foreach ($key in $script:ForeignKeys) {
                $id = $script:Sweep.Ids[$key]
                @($script:Sweep.Tenant.Requests | Where-Object { $_.Method -ne 'GET' -and $_.Path -like "*$id*" }) | Should -HaveCount 0 -Because "$key is not the run's own"
                Get-HostileTenantObject -Tenant $script:Sweep.Tenant -Id $id | Should -Not -BeNullOrEmpty
            }
        }

        It 'Refuses a Conditional Access policy that is not disabled and reports it' {
            Get-HostileTenantObject -Tenant $script:Sweep.Tenant -Id $script:Sweep.Ids.EnabledCa | Should -Not -BeNullOrEmpty
            $script:Report.refused | Should -HaveCount 1
            $script:Report.refused[0].id | Should -Be $script:Sweep.Ids.EnabledCa
            $script:Report.refused[0].reason | Should -Match "'enabled', not 'disabled'"
        }

        It 'Reports the recorded ids that are not smoke-named and the one that is not an id' {
            @($script:Report.notSmokeNamed.id | Sort-Object) | Should -Be @($script:Sweep.Ids.Renamed, $script:Sweep.Ids.CasePolicy, '../groups/x' | Sort-Object)
        }

        It 'Deletes dependents first: compliance policies before scripts, groups last' {
            $order = @($script:Deleted | ForEach-Object {
                    $path = $_
                    [array]::IndexOf($script:CollectionOrder, ($script:CollectionOrder | Where-Object { $path.StartsWith("$_/") } | Select-Object -First 1))
                })
            $order | Should -Be @($order | Sort-Object)
            $script:Deleted[0] | Should -BeLike 'deviceManagement/deviceCompliancePolicies/*'
            $script:Deleted[-1] | Should -BeLike 'groups/*'
            $script:Report.failed | Should -HaveCount 0
        }

        It 'Reads each object again right before deleting it' {
            foreach ($path in $script:Deleted) {
                $requests = @($script:Sweep.Tenant.Requests | Where-Object { $_.Path -eq $path })
                $requests.Count | Should -BeGreaterOrEqual 2
                $requests[-2].Method | Should -Be 'GET'
                $requests[-1].Method | Should -Be 'DELETE'
            }
        }

        It 'Exits 1 because a policy was refused and recorded ids were not smoke-named' {
            $script:Run.ExitCode | Should -Be 1
            $script:Report.findings | Should -Be 4
        }
    }

    It 'Deletes nothing with -WhatIf and lists what it would delete' {
        $sweep = New-SweepTenant
        $reportPath = Join-Path $TestDrive 'sweep-whatif.json'

        $null = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]', '[smokeweb]'; AccessToken = $script:Token; OutFile = $reportPath; WhatIf = $true }
        $report = Read-SmokeJson -Path $reportPath

        Get-DeletedPath -Tenant $sweep.Tenant | Should -HaveCount 0
        @($report.wouldDelete.id | Sort-Object) | Should -Be @($script:SmokeKeys | Where-Object { $_ -ne 'EnabledCa' } | ForEach-Object { $sweep.Ids[$_] } | Sort-Object)
        $report.whatIf | Should -BeTrue
    }

    It 'Sweeps only the tags it is given' {
        $sweep = New-SweepTenant

        $null = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeweb]'; AccessToken = $script:Token; OutFile = (Join-Path $TestDrive 'sweep-web.json') }

        $expected = @(
            "deviceManagement/configurationPolicies/$($sweep.Ids.WebPolicy)"
            "deviceAppManagement/mobileApps/$($sweep.Ids.WebApp)"
            "deviceManagement/assignmentFilters/$($sweep.Ids.WebFilter)"
        )
        @(Get-DeletedPath -Tenant $sweep.Tenant | Sort-Object) | Should -Be @($expected | Sort-Object)
    }

    It 'Refuses every DELETE while SMOKE_GRAPH_READ_ONLY is true' {
        $sweep = New-SweepTenant
        $reportPath = Join-Path $TestDrive 'sweep-read-only.json'
        $env:SMOKE_GRAPH_READ_ONLY = 'true'
        try {
            $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath }
        } finally {
            Remove-Item env:SMOKE_GRAPH_READ_ONLY
        }

        Get-DeletedPath -Tenant $sweep.Tenant | Should -HaveCount 0
        (Read-SmokeJson -Path $reportPath).failed[0].reason | Should -Match 'SMOKE_GRAPH_READ_ONLY'
        $run.ExitCode | Should -Be 1
    }

    It 'Makes every deletion a finding with -ExpectEmpty, because the tool delete missed it' {
        $tenant = New-TestTenant
        $null = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[smokeps] Missed by the tool'
        $reportPath = Join-Path $TestDrive 'sweep-expect-empty.json'

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath; ExpectEmpty = $true }

        $run.ExitCode | Should -Be 1
        (Read-SmokeJson -Path $reportPath).findings | Should -Be 1
        $run.Output | Should -Match 'The tool delete left 1 objects'
    }

    It 'Reports a DELETE with a lost response as <Outcome> when the object is <State>' -ForEach @(
        @{ State = 'gone'; Outcome = 'deleted'; Other = 'failed' }
        @{ State = 'still there'; Outcome = 'failed'; Other = 'deleted' }
    ) {
        $tenant = New-TestTenant
        $id = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[smokeps] Leftover'
        $seen = @{ Deleted = $false }
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Path -ne "groups/$id") { return }
                if ($Method -eq 'DELETE') {
                    $seen.Deleted = $true
                    throw [System.Net.Http.HttpRequestException]::new('Connection lost')
                }
                if ($seen.Deleted -and $State -eq 'gone') {
                    return @{ Status = 404; Body = @{ error = @{ code = 'NotFound'; message = 'gone' } } }
                }
            }.GetNewClosure())
        $reportPath = Join-Path $TestDrive "sweep-lost-$Outcome.json"

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; ExpectEmpty = $true; AccessToken = $script:Token; OutFile = $reportPath }
        $report = Read-SmokeJson -Path $reportPath

        @($report.$Outcome) | Should -HaveCount 1
        @($report.$Outcome)[0].id | Should -Be $id
        @($report.$Other) | Should -HaveCount 0
        $run.ExitCode | Should -Be 1
    }

    It 'Counts a collection it cannot list as a failure, and still sweeps the others' {
        $tenant = New-TestTenant
        $groupId = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[smokeps] Leftover'
        $null = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[smokeps] Not listed'
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq 'deviceManagement/configurationPolicies') {
                    return @{ Status = 401; Body = @{ error = @{ code = 'InvalidAuthenticationToken'; message = 'Expired' } } }
                }
                if ($Method -eq 'GET' -and $Path -eq 'deviceManagement/deviceHealthScripts') {
                    return @{ Status = 403; Body = @{ error = @{ code = 'Forbidden'; message = 'No licence' } } }
                }
            })
        $reportPath = Join-Path $TestDrive 'sweep-unlisted.json'

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath }
        $report = Read-SmokeJson -Path $reportPath

        Get-DeletedPath -Tenant $tenant | Should -Be @("groups/$groupId")
        $report.failed.collection | Should -Be 'deviceManagement/configurationPolicies'
        $report.unreadable.collection | Should -Be 'deviceManagement/deviceHealthScripts'
        $report.findings | Should -Be 1
        $run.ExitCode | Should -Be 1
    }

    It 'Looks a recorded id up in every listing, whatever collection the record names' {
        $sweep = New-SweepTenant
        $createdIds = Write-TestJson -Name 'created-ids-wrong-type.json' -InputObject @(
            [ordered]@{ category = 'openIntuneBaseline'; objectType = 'groups'; id = $sweep.Ids.CasePolicy; rawName = '[smokeps] Policy'; url = $null }
        )
        $reportPath = Join-Path $TestDrive 'sweep-wrong-type.json'

        $null = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath; CreatedIdsPath = $createdIds; WhatIf = $true }

        (Read-SmokeJson -Path $reportPath).notSmokeNamed.id | Should -Be $sweep.Ids.CasePolicy
    }

    It 'Finds a recorded id its listing omits with a GET on the recorded collection' {
        $tenant = New-TestTenant
        $filterId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/assignmentFilters' -Name '[smokeps] Just created'
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq 'deviceManagement/assignmentFilters') {
                    return @{ Status = 200; Body = @{ value = @() } }
                }
            })
        $createdIds = Write-TestJson -Name 'created-ids-unlisted.json' -InputObject @(
            [ordered]@{ category = 'deviceFilters'; objectType = 'deviceManagement/assignmentFilters'; id = $filterId; rawName = '[smokeps] Just created'; url = $null }
        )

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = (Join-Path $TestDrive 'sweep-get.json'); CreatedIdsPath = $createdIds }

        Get-DeletedPath -Tenant $tenant | Should -Be @("deviceManagement/assignmentFilters/$filterId")
        $run.ExitCode | Should -Be 0
    }

    It 'Treats a recorded id that answers <Status> <Code> on <Collection> as <Outcome>' -ForEach @(
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 400; Code = 'ResourceNotFound'; Outcome = 'gone' }
        @{ Collection = 'deviceManagement/compliancePolicies'; Status = 400; Code = 'ResourceNotFound'; Outcome = 'gone' }
        @{ Collection = 'deviceManagement/assignmentFilters'; Status = 400; Code = 'ResourceNotFound'; Outcome = 'gone' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Collection = 'deviceManagement/compliancePolicies'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Collection = 'deviceManagement/assignmentFilters'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Collection = 'deviceManagement/windowsAutopilotDeploymentProfiles'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 404; Code = 'NotFound'; Outcome = 'gone' }
        @{ Collection = 'deviceManagement/assignmentFilters'; Status = 404; Code = 'NotFound'; Outcome = 'gone' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 403; Code = 'Forbidden'; Outcome = 'failed' }
        @{ Collection = 'deviceManagement/configurationPolicies'; Status = 500; Code = 'InternalServerError'; Outcome = 'failed' }
    ) {
        $tenant = New-TestTenant
        $goneRule = {
            param($Tenant, $Method, $Path)
            $null = $Tenant
            if ($Method -eq 'GET' -and $Path -eq "$Collection/deleted-0001") {
                return @{ Status = $Status; Body = @{ error = @{ code = $Code; message = 'An error has occurred' } } }
            }
        }.GetNewClosure()
        $tenant.Rules.Add($goneRule)
        $createdIds = Write-TestJson -Name 'created-ids-deleted.json' -InputObject @(
            [ordered]@{ category = 'test'; objectType = $Collection; id = 'deleted-0001'; rawName = '[smokeps] Deleted by the tool'; url = $null }
        )
        $reportPath = Join-Path $TestDrive 'sweep-deleted.json'

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath; CreatedIdsPath = $createdIds }
        $report = Read-SmokeJson -Path $reportPath

        $expectedGetCount = if ($Status -ge 500) { 4 } else { 1 }
        @($tenant.Requests | Where-Object { $_.Method -eq 'GET' -and $_.Path -eq "$Collection/deleted-0001" }) | Should -HaveCount $expectedGetCount
        Get-DeletedPath -Tenant $tenant | Should -HaveCount 0
        if ($Outcome -eq 'gone') {
            @($report.failed) | Should -HaveCount 0
            $report.findings | Should -Be 0
            $run.ExitCode | Should -Be 0
        } else {
            @($report.failed) | Should -HaveCount 1
            $report.failed[0].collection | Should -Be $Collection
            $report.failed[0].id | Should -Be 'deleted-0001'
            $run.ExitCode | Should -Be 1
        }
    }

    It 'Treats <Step> answering <Status> <Code> during sweep as <Outcome>' -ForEach @(
        @{ Step = 'GET'; Status = 404; Code = 'NotFound'; Outcome = 'gone' }
        @{ Step = 'GET'; Status = 400; Code = 'ResourceNotFound'; Outcome = 'gone' }
        @{ Step = 'GET'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Step = 'GET'; Status = 403; Code = 'Forbidden'; Outcome = 'failed' }
        @{ Step = 'DELETE'; Status = 404; Code = 'NotFound'; Outcome = 'gone' }
        @{ Step = 'DELETE'; Status = 400; Code = 'ResourceNotFound'; Outcome = 'gone' }
        @{ Step = 'DELETE'; Status = 400; Code = 'BadRequest'; Outcome = 'failed' }
        @{ Step = 'DELETE'; Status = 500; Code = 'InternalServerError'; Outcome = 'failed' }
    ) {
        $tenant = New-TestTenant
        $policyId = Add-TestObject -Tenant $tenant -Collection 'deviceManagement/configurationPolicies' -Name '[smokeps] Raced Policy'
        $rule = {
            param($Tenant, $Method, $Path)
            $null = $Tenant
            if ($Method -eq $Step -and $Path -eq "deviceManagement/configurationPolicies/$policyId") {
                return @{ Status = $Status; Body = @{ error = @{ code = $Code; message = 'Simulated error' } } }
            }
        }.GetNewClosure()
        $tenant.Rules.Add($rule)
        $reportPath = Join-Path $TestDrive "sweep-$Step-$Status-$Code.json"

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath }
        $report = Read-SmokeJson -Path $reportPath

        if ($Outcome -eq 'gone') {
            @($report.failed) | Should -HaveCount 0
            $report.findings | Should -Be 0
            $run.ExitCode | Should -Be 0
        } else {
            @($report.failed) | Should -HaveCount 1
            $report.failed[0].collection | Should -Be 'deviceManagement/configurationPolicies'
            $report.failed[0].id | Should -Be $policyId
            $run.ExitCode | Should -Be 1
        }
    }

    It 'Logs stale list entries and treats <Status> <Code> on <Collection> pre-delete GET as gone' -ForEach @(
        @{ Collection = 'deviceManagement/configurationPolicies'; Name = '[smokeps] Stale Policy'; Status = 400; Code = 'ResourceNotFound' }
        @{ Collection = 'deviceManagement/deviceComplianceScripts'; Name = '[smokeps] Stale Compliance Script'; Status = 404; Code = 'NotFound' }
    ) {
        $tenant = New-TestTenant
        $id = Add-TestObject -Tenant $tenant -Collection $Collection -Name $Name
        $tenant.Rules.Add({
                param($Tenant, $Method, $Path)
                $null = $Tenant
                if ($Method -eq 'GET' -and $Path -eq "$Collection/$id") {
                    return @{ Status = $Status; Body = @{ error = @{ code = $Code; message = 'Resource is gone' } } }
                }
            }.GetNewClosure())
        $reportPath = Join-Path $TestDrive "sweep-stale-$Status.json"

        $run = Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = $reportPath }
        $report = Read-SmokeJson -Path $reportPath

        $run.ExitCode | Should -Be 0
        @($report.failed) | Should -HaveCount 0
        @($report.deleted) | Should -HaveCount 0
        Get-DeletedPath -Tenant $tenant | Should -HaveCount 0
        $run.Output | Should -Match ([regex]::Escape("$Collection/$id") + '.*' + [regex]::Escape($Name) + '.*HTTP ' + $Status)
    }

    It 'Exits 0 on a clean sweep' {
        $tenant = New-TestTenant
        $null = Add-TestObject -Tenant $tenant -Collection 'groups' -Name '[smokeps] Leftover'

        (Invoke-TestScript -Name 'Remove-SmokeObject.ps1' -Parameters @{ Tag = '[smokeps]'; AccessToken = $script:Token; OutFile = (Join-Path $TestDrive 'sweep-clean.json') }).ExitCode | Should -Be 0
    }

    It 'Refuses the production tag' {
        $null = New-TestTenant

        { & (Join-Path $script:ScriptDir 'Remove-SmokeObject.ps1') -Tag '[IHD]' -AccessToken $script:Token -OutFile (Join-Path $TestDrive 'ihd.json') } | Should -Throw '*not a smoke prefix*'
    }
}

Describe 'Compare-SmokeInventory' {
    BeforeAll {
        function New-Inventory {
            param([hashtable]$Collections, [hashtable]$Unreadable = @{})

            $document = [ordered]@{ schema = 'smoke-inventory.v1'; takenAt = '2026-12-07T10:00:00Z'; skus = @('SPE_E3'); collections = [ordered]@{} }
            foreach ($path in $Collections.Keys) {
                $document.collections[$path] = [ordered]@{ readable = $true; status = $null; objects = @($Collections[$path]) }
            }
            foreach ($path in $Unreadable.Keys) {
                $document.collections[$path] = [ordered]@{ readable = $false; status = $Unreadable[$path]; objects = @() }
            }
            return $document
        }

        function Invoke-Compare {
            param($Before, $After, [switch]$AllowLeftover)

            $name = [guid]::NewGuid().ToString('N')
            $parameters = @{
                Before = (Write-TestJson -InputObject $Before -Name "$name-before.json"); After = (Write-TestJson -InputObject $After -Name "$name-after.json")
                Tag = '[smokeps]', '[smokeweb]'; OutFile = (Join-Path $TestDrive "$name-diff.json"); AllowLeftover = [bool]$AllowLeftover
            }
            $run = Invoke-TestScript -Name 'Compare-SmokeInventory.ps1' -Parameters $parameters
            return @{ ExitCode = $run.ExitCode; Diff = (Read-SmokeJson -Path $parameters.OutFile); Raw = (Get-Content -LiteralPath $parameters.OutFile -Raw) }
        }

        $script:Policy = [ordered]@{ id = 'p1'; name = 'Hand-made policy'; modified = '2026-01-01T00:00:00.0000000Z' }
        $script:App = [ordered]@{ id = 'a1'; name = 'Contoso app'; modified = '2026-01-01T00:00:00.0000000Z'; committedContentVersion = '1'; size = '100' }
        $script:Kit = [ordered]@{ id = 'k1'; name = '[IHD] Kit policy'; modified = '2026-01-01T00:00:00.0000000Z' }
        $script:Base = @{ 'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit); 'deviceAppManagement/mobileApps' = @($script:App) }
    }

    It 'Passes when nothing changed, and lists kit objects but no other names' {
        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After (New-Inventory -Collections $script:Base)

        $result.ExitCode | Should -Be 0
        $result.Diff.unchanged | Should -BeTrue
        $result.Diff.kitObjects.name | Should -Be '[IHD] Kit policy'
        $result.Raw | Should -Not -Match 'Hand-made policy|Contoso app'
    }

    It 'Fails on a changed lastModifiedDateTime of a pre-existing object' {
        $changed = [ordered]@{} + $script:Policy
        $changed.modified = '2026-12-07T10:30:00.0000000Z'
        $after = New-Inventory -Collections @{ 'deviceManagement/configurationPolicies' = @($changed, $script:Kit); 'deviceAppManagement/mobileApps' = @($script:App) }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after

        $result.ExitCode | Should -Be 1
        $result.Diff.changed | Should -HaveCount 1
        $result.Diff.changed[0].id | Should -Be 'p1'
        @($result.Diff.changed[0].fields.Keys) | Should -Be @('modified')
    }

    It 'Fails on a changed committedContentVersion of a pre-existing app' {
        $changed = [ordered]@{} + $script:App
        $changed.committedContentVersion = '2'
        $after = New-Inventory -Collections @{ 'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit); 'deviceAppManagement/mobileApps' = @($changed) }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after

        $result.ExitCode | Should -Be 1
        @($result.Diff.changed[0].fields.Keys) | Should -Be @('committedContentVersion')
    }

    It 'Fails on a smoke object left over, of either tag and either form' {
        $after = New-Inventory -Collections @{
            'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit, [ordered]@{ id = 's1'; name = '[smokeps] Left'; modified = 'x' })
            'deviceAppManagement/mobileApps'         = @($script:App, [ordered]@{ id = 's2'; name = 'App - [smokeweb]'; modified = 'x'; committedContentVersion = '1'; size = '1' })
        }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after

        $result.ExitCode | Should -Be 1
        @($result.Diff.leftovers.id | Sort-Object) | Should -Be @('s1', 's2')
        $result.Diff.added | Should -HaveCount 0
    }

    It 'Lists leftovers without failing under keep_objects' {
        $after = New-Inventory -Collections @{
            'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit, [ordered]@{ id = 's1'; name = '[smokeps] Kept'; modified = 'x' })
            'deviceAppManagement/mobileApps'         = @($script:App)
        }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after -AllowLeftover

        $result.ExitCode | Should -Be 0
        $result.Diff.leftovers | Should -HaveCount 1
    }

    It 'Fails on a smoke Conditional Access policy that is not disabled, also under keep_objects' {
        $base = $script:Base + @{ 'identity/conditionalAccess/policies' = @() }
        $kept = @{ 'identity/conditionalAccess/policies' = @(
                [ordered]@{ id = 'ca1'; name = '[smokeps] Kept enabled'; modified = 'x'; state = 'enabled' }
                [ordered]@{ id = 'ca2'; name = '[smokeweb] Kept disabled'; modified = 'x'; state = 'disabled' }
            )
        }

        $result = Invoke-Compare -Before (New-Inventory -Collections $base) -After (New-Inventory -Collections ($script:Base + $kept)) -AllowLeftover

        $result.ExitCode | Should -Be 1
        $result.Diff.notDisabled.id | Should -Be 'ca1'
        $result.Diff.findings | Should -Be 1
    }

    It 'Treats a case variant as a new foreign object, not as a smoke object' {
        $after = New-Inventory -Collections @{
            'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit, [ordered]@{ id = 'c1'; name = '[SMOKEPS] Look-alike'; modified = 'x' })
            'deviceAppManagement/mobileApps'         = @($script:App)
        }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after

        $result.ExitCode | Should -Be 1
        $result.Diff.added.id | Should -Be 'c1'
        $result.Diff.leftovers | Should -HaveCount 0
    }

    It 'Compares a pre-existing object renamed to a smoke name, also under keep_objects' {
        $renamed = [ordered]@{} + $script:Policy
        $renamed.name = '[smokeps] Hand-made policy'
        $after = New-Inventory -Collections @{ 'deviceManagement/configurationPolicies' = @($renamed, $script:Kit); 'deviceAppManagement/mobileApps' = @($script:App) }

        $result = Invoke-Compare -Before (New-Inventory -Collections $script:Base) -After $after -AllowLeftover

        $result.ExitCode | Should -Be 1
        $result.Diff.changed.id | Should -Be 'p1'
        @($result.Diff.changed[0].fields.Keys) | Should -Be @('name')
        $result.Diff.leftovers.id | Should -Be 'p1' -Because 'it is smoke-named now, so the next sweep deletes it'
        $result.Diff.unchanged | Should -BeFalse
    }

    It 'Fails when a pre-existing object is missing, but not when a smoke object is gone' {
        $before = New-Inventory -Collections @{
            'deviceManagement/configurationPolicies' = @($script:Policy, $script:Kit, [ordered]@{ id = 's1'; name = '[smokeps] Swept'; modified = 'x' })
            'deviceAppManagement/mobileApps'         = @($script:App)
        }
        $after = New-Inventory -Collections @{ 'deviceManagement/configurationPolicies' = @($script:Policy); 'deviceAppManagement/mobileApps' = @($script:App) }

        $result = Invoke-Compare -Before $before -After $after

        $result.ExitCode | Should -Be 1
        $result.Diff.missing.id | Should -Be 'k1'
    }

    It 'Fails on a collection readable in one inventory only, not on one readable in neither' {
        $both = Invoke-Compare -Before (New-Inventory -Collections $script:Base -Unreadable @{ 'deviceManagement/deviceHealthScripts' = 403 }) -After (New-Inventory -Collections $script:Base -Unreadable @{ 'deviceManagement/deviceHealthScripts' = 403 })
        $one = Invoke-Compare -Before (New-Inventory -Collections ($script:Base + @{ 'deviceManagement/deviceHealthScripts' = @() })) -After (New-Inventory -Collections $script:Base -Unreadable @{ 'deviceManagement/deviceHealthScripts' = 429 })

        $both.ExitCode | Should -Be 0
        $both.Diff.unreadable[0].finding | Should -BeFalse
        $one.ExitCode | Should -Be 1
        $one.Diff.unreadable[0].finding | Should -BeTrue
    }
}

Describe 'Assert-SmokeDeletePlan' {
    BeforeAll {
        function New-PlanResult {
            param([object[]]$Item, [string]$Phase = 'delete-plan', [bool]$Aborted = $false)

            $items = @(foreach ($entry in $Item) {
                    [ordered]@{
                        category = 'deviceFilters'; templatePath = $null; name = 'X'; rawName = $entry.RawName; objectType = $null
                        outcome = if ($entry.Outcome) { $entry.Outcome } else { 'would-delete' }
                        graphStatus = $null; graphCode = $null; subCode = $null; message = $null; id = $entry.Id
                    }
                })
            $document = [ordered]@{
                schema = 'smoke-results.v1'; tool = 'module'; toolVersion = '1.4.3'; toolSha = $null; catalogSha = $null
                slice = 'core'; phase = $Phase; mode = 'live'; prefix = '[smokeps] '; aborted = $Aborted
                abortMessage = if ($Aborted) { 'Pre-flight failed.' } else { $null }; items = $items
            }
            return Write-TestJson -InputObject $document -Name "plan-$([guid]::NewGuid().ToString('N')).json"
        }

        $script:PlanInventory = Write-TestJson -Name 'plan-inventory.json' -InputObject ([ordered]@{
                schema = 'smoke-inventory.v1'; takenAt = '2026-12-07T10:00:00Z'; skus = @()
                collections = [ordered]@{
                    'deviceManagement/assignmentFilters' = [ordered]@{
                        readable = $true; status = $null
                        objects  = @([ordered]@{ id = 'case-variant'; name = '[SMOKEPS] Windows - Physical Devices'; modified = 'x' })
                    }
                }
            })

        function Invoke-Plan {
            param([string]$ResultsPath, [string]$InventoryPath)

            $parameters = @{ ResultsPath = $ResultsPath; Tag = '[smokeps]' }
            if ($InventoryPath) { $parameters.InventoryPath = $InventoryPath }
            return Invoke-TestScript -Name 'Assert-SmokeDeletePlan.ps1' -Parameters $parameters
        }
    }

    It 'Passes when every would-delete name is smoke-named, prefix or suffix form' {
        $path = New-PlanResult -Item @(
            @{ RawName = '[smokeps] Windows - Physical Devices'; Id = 'new-1' }
            @{ RawName = '7-Zip - [smokeps]'; Id = 'new-2' }
            @{ RawName = 'Block legacy authentication'; Outcome = 'skipped-other' }
        )

        (Invoke-Plan -ResultsPath $path -InventoryPath $script:PlanInventory).ExitCode | Should -Be 0
    }

    It 'Fails when the plan holds <Case>' -ForEach @(
        @{ Case = 'a bare name'; RawName = 'Windows - Physical Devices' }
        @{ Case = 'a kit name'; RawName = '[IHD] Windows - Physical Devices' }
        @{ Case = 'a case variant'; RawName = '[SMOKEPS] Windows - Physical Devices' }
        @{ Case = 'the other tool''s tag'; RawName = '[smokeweb] Windows - Physical Devices' }
    ) {
        $run = Invoke-Plan -ResultsPath (New-PlanResult -Item @(@{ RawName = $RawName; Id = 'x' }))

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match '::error title=Delete plan::'
    }

    It 'Fails when a smoke-named item resolves to a pre-existing object that is not smoke-named' {
        $path = New-PlanResult -Item @(@{ RawName = '[smokeps] Windows - Physical Devices'; Id = 'case-variant' })

        $run = Invoke-Plan -ResultsPath $path -InventoryPath $script:PlanInventory

        $run.ExitCode | Should -Be 1
        $run.Output | Should -Match 'existed before the run'
    }

    It 'Fails when the delete plan aborted' {
        (Invoke-Plan -ResultsPath (New-PlanResult -Item @() -Aborted $true)).ExitCode | Should -Be 1
    }

    It 'Throws for a results file of another phase' {
        { & (Join-Path $script:ScriptDir 'Assert-SmokeDeletePlan.ps1') -ResultsPath (New-PlanResult -Item @() -Phase 'delete') -Tag '[smokeps]' } | Should -Throw '*not a delete-plan phase*'
    }
}
