#Requires -Modules Pester

BeforeAll {
    # Import the module
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force

    # Get reference to the module
    $script:TestModule = Get-Module -Name IntuneHydrationKit

    if (-not $script:TestModule) {
        throw "Failed to import IntuneHydrationKit module"
    }
}

Describe 'New-IntuneStaticGroup' {
    Context 'Parameter Validation' {
        It 'Should have mandatory DisplayName parameter' {
            $command = Get-Command New-IntuneStaticGroup
            $param = $command.Parameters['DisplayName']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([string])
            ($param.Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] }).Mandatory | Should -BeTrue
        }

        It 'Should have RequiresServicePrincipalOwner switch parameter' {
            $command = Get-Command New-IntuneStaticGroup
            $param = $command.Parameters['RequiresServicePrincipalOwner']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }

        It 'Should support ShouldProcess (WhatIf)' {
            $command = Get-Command New-IntuneStaticGroup
            $command.Parameters.ContainsKey('WhatIf') | Should -Be $true
        }
    }

    Context 'When group already exists with prefixed name' {
        BeforeEach {
            Mock Get-GraphPagedResults {
                @(@{ id = 'existing-group-id'; displayName = '[IHD] Update Ring Pilot' })
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
        }

        It 'Should return Skipped result' {
            $result = New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Skipped'
            $result.Status | Should -BeLike '*already exists*'
        }

        It 'Should return existing group id' {
            $result = New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $result.Id | Should -Be 'existing-group-id'
        }

        It 'Should not call Invoke-MgGraphRequest for group creation' {
            New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            Should -Invoke Invoke-MgGraphRequest -Exactly 0 -ModuleName IntuneHydrationKit
        }
    }

    Context 'When group already exists with unprefixed legacy name' {
        BeforeEach {
            Mock Get-GraphPagedResults {
                @(@{ id = 'legacy-group-id'; displayName = 'Update Ring Pilot'; description = 'Imported by Intune Hydration Kit' })
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
        }

        It 'Should return Skipped result for backward compatibility' {
            $result = New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Skipped'
            $result.Id | Should -Be 'legacy-group-id'
        }
    }

    Context 'When group does not exist' {
        BeforeEach {
            Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                @{ id = 'new-group-id'; displayName = '[IHD] Update Ring Pilot' }
            } -ModuleName IntuneHydrationKit

            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
        }

        It 'Should create the group and return Created result' {
            $result = New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Created'
            $result.Id | Should -Be 'new-group-id'
        }

        It 'Should call Invoke-MgGraphRequest with POST to v1.0 groups endpoint' {
            New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'v1.0/groups'
            }
        }

        It 'Should include [IHD] prefix in displayName' {
            $script:capturedBody = $null
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -eq 'v1.0/groups') {
                    $script:capturedBody = $Body
                }
                @{ id = 'new-group-id'; displayName = '[IHD] Update Ring Pilot' }
            } -ModuleName IntuneHydrationKit

            New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $script:capturedBody.displayName | Should -Be '[IHD] Update Ring Pilot'
        }

        It 'Should include hydration kit marker in description' {
            $script:capturedBody = $null
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -eq 'v1.0/groups') {
                    $script:capturedBody = $Body
                }
                @{ id = 'new-group-id'; displayName = '[IHD] Update Ring Pilot' }
            } -ModuleName IntuneHydrationKit

            New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $script:capturedBody.description | Should -BeLike '*Imported by Intune Hydration Kit*'
        }

        It 'Should not include DynamicMembership in groupTypes' {
            $script:capturedBody = $null
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -eq 'v1.0/groups') {
                    $script:capturedBody = $Body
                }
                @{ id = 'new-group-id'; displayName = '[IHD] Update Ring Pilot' }
            } -ModuleName IntuneHydrationKit

            New-IntuneStaticGroup -DisplayName 'Update Ring Pilot'

            $script:capturedBody.Keys | Should -Not -Contain 'groupTypes'
        }

        It 'Should make mailNickname deterministic and collision-resistant after sanitizing displayName' {
            $script:capturedNicknames = @()
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -eq 'v1.0/groups') {
                    $script:capturedNicknames += $Body.mailNickname
                }
                @{ id = [guid]::NewGuid().ToString(); displayName = $Body.displayName }
            } -ModuleName IntuneHydrationKit

            New-IntuneStaticGroup -DisplayName 'Test-Group'
            New-IntuneStaticGroup -DisplayName 'Test_Group'

            $script:capturedNicknames | Should -HaveCount 2
            $script:capturedNicknames[0] | Should -Not -Be $script:capturedNicknames[1]
            $script:capturedNicknames[0].Length | Should -BeLessOrEqual 64
            $script:capturedNicknames[1].Length | Should -BeLessOrEqual 64
        }
    }

    Context 'With RequiresServicePrincipalOwner when group does not exist' {
        BeforeEach {
            Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit

            # Track all Invoke-MgGraphRequest calls
            $script:graphCalls = @()
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                $script:graphCalls += @{ Method = $Method; Uri = $Uri; Body = $Body }

                # GET service principals
                if ($Method -eq 'GET' -and $Uri -like '*servicePrincipals*') {
                    return @{ value = @(@{ id = 'sp-id-123'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }) }
                }
                # POST create group
                if ($Method -eq 'POST' -and $Uri -eq 'v1.0/groups') {
                    return @{ id = 'new-group-id'; displayName = '[IHD] Autopilot Prep' }
                }
                # POST add owner
                if ($Method -eq 'POST' -and $Uri -like '*owners*') {
                    return $null
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should query for the Intune Provisioning Client service principal' {
            New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'GET' -and $Uri -like '*servicePrincipals*'
            }
        }

        It 'Should add service principal as owner after group creation' {
            New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*owners*'
            }
        }

        It 'Should return Created result with service principal owner status' {
            $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Created'
            $result.Status | Should -BeLike '*service principal*'
        }
    }

    Context 'When existing group needs service principal owner added' {
        BeforeEach {
            Mock Get-GraphPagedResults {
                @(@{ id = 'existing-group-id'; displayName = '[IHD] Autopilot Prep' })
            } -ModuleName IntuneHydrationKit

            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)

                # GET service principals
                if ($Method -eq 'GET' -and $Uri -like '*servicePrincipals*') {
                    return @{ value = @(@{ id = 'sp-id-123'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }) }
                }
                # POST add owner - succeeds (SP not already owner)
                if ($Method -eq 'POST' -and $Uri -like '*owners*') {
                    return $null
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return Updated result when adding SP owner to existing group' {
            $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Updated'
            $result.Status | Should -BeLike '*service principal*'
        }

        It 'Should return existing group id' {
            $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            $result.Id | Should -Be 'existing-group-id'
        }
    }

    Context 'When existing group already has service principal owner' {
        BeforeEach {
            Mock Get-GraphPagedResults {
                @(@{ id = 'existing-group-id'; displayName = '[IHD] Autopilot Prep' })
            } -ModuleName IntuneHydrationKit

            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)

                # GET service principals
                if ($Method -eq 'GET' -and $Uri -like '*servicePrincipals*') {
                    return @{ value = @(@{ id = 'sp-id-123'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }) }
                }
                # GET owners - the service principal is already an owner
                if ($Method -eq 'GET' -and $Uri -like 'v1.0/groups/*/owners*') {
                    return @{ value = @(@{ id = 'sp-id-123' }) }
                }
                # POST add owner - Graph answers 400 because it already exists
                if ($Method -eq 'POST' -and $Uri -like '*owners*') {
                    $exception = [System.Exception]::new("One or more added object references already exist")
                    $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue 400
                    throw $exception
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return Skipped result when SP is already owner' {
            $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Skipped'
            $result.Status | Should -BeLike '*already exists*'
        }
    }

    Context 'Service principal owner reference Graph environment' {
        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                @{ value = @(@{ id = 'sp-id-123'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }) }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups/*/owners*' } {
                @{ value = @() }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                @{ id = 'new-group-id'; displayName = '[IHD] Autopilot Prep' }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } { }
        }

        It 'Should build the owner reference of <Group> group on the <Environment> Graph host' -ForEach @(
            @{ Group = 'a new'; GroupId = 'new-group-id'; Environment = 'Global'; GraphHost = 'https://graph.microsoft.com' }
            @{ Group = 'a new'; GroupId = 'new-group-id'; Environment = 'USGovDoD'; GraphHost = 'https://dod-graph.microsoft.us' }
            @{ Group = 'a new'; GroupId = 'new-group-id'; Environment = 'China'; GraphHost = 'https://microsoftgraph.chinacloudapi.cn' }
            @{ Group = 'an existing'; GroupId = 'existing-group-id'; Environment = 'Global'; GraphHost = 'https://graph.microsoft.com' }
            @{ Group = 'an existing'; GroupId = 'existing-group-id'; Environment = 'USGovDoD'; GraphHost = 'https://dod-graph.microsoft.us' }
            @{ Group = 'an existing'; GroupId = 'existing-group-id'; Environment = 'China'; GraphHost = 'https://microsoftgraph.chinacloudapi.cn' }
        ) {
            $existing = if ($Group -eq 'an existing') { @(@{ id = 'existing-group-id'; displayName = '[IHD] Autopilot Prep' }) } else { @() }
            Mock Get-GraphPagedResults { $existing } -ModuleName IntuneHydrationKit
            Mock Get-MgContext { @{ Environment = $Environment; TenantId = '00000000-0000-0000-0000-000000000000' } } -ModuleName IntuneHydrationKit

            New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner | Out-Null

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq "v1.0/groups/$GroupId/owners/`$ref" -and
                $Body['@odata.id'] -eq "$GraphHost/v1.0/servicePrincipals/sp-id-123"
            }
        }

        It 'Should build the owner reference on the commercial Graph host when there is no Graph context' {
            Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit
            Mock Get-MgContext { $null } -ModuleName IntuneHydrationKit

            $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

            $result.Action | Should -Be 'Created'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'v1.0/groups/new-group-id/owners/$ref' -and
                $Body['@odata.id'] -eq 'https://graph.microsoft.com/v1.0/servicePrincipals/sp-id-123'
            }
        }
    }

    Context 'Service principal owner add retries and failures' {
        BeforeAll {
            # A Graph error as Invoke-MgGraphRequest throws it: the status is on the exception.
            function New-OwnerAddError {
                param([int]$Status, [string]$Message)
                $exception = [System.Exception]::new($Message)
                $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $Status
                return $exception
            }
            $script:alreadyOwnerMessage = "One or more added object references already exist for the following modified properties: 'owners'."
        }

        BeforeEach {
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Start-Sleep { } -ModuleName IntuneHydrationKit
            # Owner add answers, one per attempt; an attempt past the list succeeds.
            $script:ownerAddErrors = @()
            $script:ownerAddCalls = 0
            $script:existingOwners = @()
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -like '*servicePrincipals*' } {
                @{ value = @(@{ id = 'sp-id-123'; appId = 'f1346770-5b25-470b-88bd-d5744ab7952c' }) }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups/*/owners*' } {
                @{ value = @($script:existingOwners | ForEach-Object { @{ id = $_ } }) }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' } {
                @{ id = 'new-group-id'; displayName = '[IHD] Autopilot Prep' }
            }
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'POST' -and $Uri -like '*owners/$ref' } {
                $script:ownerAddCalls++
                if ($script:ownerAddCalls -le $script:ownerAddErrors.Count) {
                    throw $script:ownerAddErrors[$script:ownerAddCalls - 1]
                }
            }
        }

        Context 'When the group is created' {
            BeforeEach {
                Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit
            }

            It 'Should retry the owner add of the new group after a <Status> and succeed' -ForEach @(
                @{ Status = 404 }
                @{ Status = 429 }
                @{ Status = 500 }
                @{ Status = 503 }
            ) {
                $script:ownerAddErrors = @(New-OwnerAddError -Status $Status -Message 'Transient')

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Created'
                $result.Id | Should -Be 'new-group-id'
                $result.Status | Should -BeExactly 'Created with service principal owner'
                $script:ownerAddCalls | Should -Be 2
                Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Scope It -Times 1 -Exactly -ParameterFilter { $Seconds -eq 1 }
            }

            It 'Should not retry a 403 and report the group as created with a warning' {
                $script:ownerAddErrors = @(New-OwnerAddError -Status 403 -Message 'Insufficient privileges to complete the operation.')

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Created'
                $result.Id | Should -Be 'new-group-id'
                $result.Status | Should -BeLike 'Created, but the service principal owner was not added: *Insufficient privileges*'
                $script:ownerAddCalls | Should -Be 1
                Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Scope It -Times 0 -Exactly
                Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -Scope It -Times 1 -Exactly -ParameterFilter {
                    $Level -eq 'Warning' -and $Message -like '*service principal owner was not added*'
                }
            }

            It 'Should report the group as created with a warning when every owner add attempt answers 404' {
                $script:ownerAddErrors = @(1..4 | ForEach-Object { New-OwnerAddError -Status 404 -Message 'Resource does not exist' })

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Created'
                $result.Status | Should -BeLike 'Created, but the service principal owner was not added: *'
                $script:ownerAddCalls | Should -Be 4
                Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -Scope It -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri -eq 'v1.0/groups' }
            }

            It 'Should count a 400 already exist answer as the owner in place' {
                $script:ownerAddErrors = @(New-OwnerAddError -Status 400 -Message $script:alreadyOwnerMessage)

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Created'
                $result.Status | Should -BeExactly 'Created with service principal owner'
                $script:ownerAddCalls | Should -Be 1
            }
        }

        Context 'When the group already exists' {
            BeforeEach {
                Mock Get-GraphPagedResults { @(@{ id = 'existing-group-id'; displayName = '[IHD] Autopilot Prep' }) } -ModuleName IntuneHydrationKit
            }

            It 'Should retry the owner add of the existing group after a <Status> and report it updated' -ForEach @(
                @{ Status = 404 }
                @{ Status = 429 }
                @{ Status = 502 }
            ) {
                $script:ownerAddErrors = @(New-OwnerAddError -Status $Status -Message 'Transient')

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Updated'
                $result.Id | Should -Be 'existing-group-id'
                $result.Status | Should -BeExactly 'Added service principal owner'
                $script:ownerAddCalls | Should -Be 2
            }

            It 'Should skip without an owner add when the owners already include the service principal' {
                $script:existingOwners = @('sp-id-123')

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Skipped'
                $result.Status | Should -BeExactly 'Group already exists with correct owner'
                $script:ownerAddCalls | Should -Be 0
            }

            # The owners read decides Skipped. When it misses the service principal (another writer added it
            # since, or the read failed), the helper counts the 400 as done and cannot say which, so the result is Updated.
            It 'Should report the owner as in place when the owners read <Case> and the owner add answers 400 already exist' -ForEach @(
                @{ Case = 'does not list it'; ReadThrows = $false }
                @{ Case = 'fails'; ReadThrows = $true }
            ) {
                if ($ReadThrows) {
                    Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -like 'v1.0/groups/*/owners*' } {
                        throw (New-OwnerAddError -Status 403 -Message 'Owners read refused')
                    }
                }
                $script:ownerAddErrors = @(New-OwnerAddError -Status 400 -Message $script:alreadyOwnerMessage)

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Updated'
                $result.Status | Should -BeExactly 'Added service principal owner'
                $result.Id | Should -Be 'existing-group-id'
                $script:ownerAddCalls | Should -Be 1
            }

            It 'Should not retry a 403 and return Failed with the Graph message' {
                $script:ownerAddErrors = @(New-OwnerAddError -Status 403 -Message 'Insufficient privileges to complete the operation.')

                $result = New-IntuneStaticGroup -DisplayName 'Autopilot Prep' -RequiresServicePrincipalOwner

                $result.Action | Should -Be 'Failed'
                $result.Name | Should -Be 'Autopilot Prep'
                $result.Status | Should -BeLike '*Insufficient privileges*'
                $script:ownerAddCalls | Should -Be 1
                Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Scope It -Times 0 -Exactly
                Should -Invoke Write-HydrationLog -ModuleName IntuneHydrationKit -Scope It -Times 1 -Exactly -ParameterFilter {
                    $Level -eq 'Warning' -and $Message -like '  Failed: Autopilot Prep - *Insufficient privileges*'
                }
            }
        }
    }

    Context 'WhatIf support' {
        BeforeEach {
            Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest { } -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
        }

        It 'Should return WouldCreate action without calling Graph API for group creation' {
            $result = New-IntuneStaticGroup -DisplayName 'Test Group' -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'WouldCreate'

            Should -Invoke Invoke-MgGraphRequest -Exactly 0 -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -eq 'v1.0/groups'
            }
        }
    }

    Context 'Error handling' {
        BeforeEach {
            Mock Get-GraphPagedResults { @() } -ModuleName IntuneHydrationKit
            Mock Write-HydrationLog { } -ModuleName IntuneHydrationKit
            Mock Get-GraphErrorMessage { "HTTP 403 - Access denied" } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                throw "Graph API error: Forbidden"
            } -ModuleName IntuneHydrationKit
        }

        It 'Should return Failed result when Graph API throws' {
            $result = New-IntuneStaticGroup -DisplayName 'Failing Group'

            $result | Should -Not -BeNullOrEmpty
            $result.Action | Should -Be 'Failed'
        }

        It 'Should include error message in status via Get-GraphErrorMessage' {
            $result = New-IntuneStaticGroup -DisplayName 'Failing Group'

            $result.Status | Should -Not -BeNullOrEmpty
        }
    }
}
