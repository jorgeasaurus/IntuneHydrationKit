#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-IntuneConditionalAccessPolicy' {
    BeforeAll {
        # Catch-all mock prevents real Graph API calls (which would hang on auth)
        Mock Invoke-MgGraphRequest { return @{ value = @() } } -ModuleName IntuneHydrationKit
        Mock Write-HydrationLog -ModuleName IntuneHydrationKit
        Mock Get-GraphErrorMessage { return "Test error message" } -ModuleName IntuneHydrationKit

        InModuleScope IntuneHydrationKit {
            $script:TemplatesPath = 'TestDrive:\Templates'
            $script:ImportPrefix = '[IHD] '
        }
    }

    Context 'Parameter Validation' {
        It 'Should have TemplatePath parameter' {
            $command = Get-Command Import-IntuneConditionalAccessPolicy
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should have Prefix parameter' {
            $command = Get-Command Import-IntuneConditionalAccessPolicy
            $param = $command.Parameters['Prefix']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneConditionalAccessPolicy
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneConditionalAccessPolicy
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Template Path Validation' {
        It 'Should throw terminating error when template path not found' {
            { Import-IntuneConditionalAccessPolicy -TemplatePath 'TestDrive:\NonExistent' -ErrorAction Stop } | Should -Throw '*not found*'
        }
    }

    Context 'Bundled agent users template' {
        It 'Should target agent users through the agents condition' {
            $templateFile = Join-Path $PSScriptRoot '../../Templates/ConditionalAccess/Block all agent users from accessing resources.json'
            $templateText = Get-Content -Path $templateFile -Raw -Encoding utf8
            $template = $templateText | ConvertFrom-Json

            $templateText | Should -Not -Match 'AllAgentIdUsers'
            @($template.conditions.agents.includeAgentUsers) | Should -Be @('All')
            @($template.conditions.users.includeUsers) | Should -Be @('None')
        }
    }

    Context 'Bundled compliant device and app protection templates' {
        BeforeAll {
            $script:bundledTemplatesRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../Templates')).Path
            $script:bundledCaDir = Join-Path $script:bundledTemplatesRoot 'ConditionalAccess'
            $script:compliantDeviceFile = Join-Path $script:bundledCaDir 'Require compliant device.json'
            $script:appProtectionFile = Join-Path $script:bundledCaDir 'Require app protection policy.json'
            $script:dirSyncRoleId = 'd29b2b05-8046-44ba-8758-1e26182fcf32'

            InModuleScope IntuneHydrationKit -Parameters @{ TemplatesRoot = $script:bundledTemplatesRoot } {
                $script:TemplatesPath = $TemplatesRoot
            }
        }

        AfterAll {
            InModuleScope IntuneHydrationKit {
                $script:TemplatesPath = 'TestDrive:\Templates'
            }
        }

        It 'Should define Require compliant device with compliantDevice grant and Directory Synchronization exclusion' {
            Test-Path -LiteralPath $script:compliantDeviceFile | Should -BeTrue
            $template = Get-Content -LiteralPath $script:compliantDeviceFile -Raw -Encoding utf8 | ConvertFrom-Json

            $template.displayName | Should -Be 'Require compliant device'
            if ($template.PSObject.Properties['state'] -and -not [string]::IsNullOrWhiteSpace([string]$template.state)) {
                $template.state | Should -Be 'disabled'
            }
            @($template.conditions.users.includeUsers) | Should -Be @('All')
            @($template.conditions.users.excludeRoles) | Should -Contain $script:dirSyncRoleId
            @($template.conditions.applications.includeApplications) | Should -Be @('All')
            @($template.conditions.clientAppTypes) | Should -Be @('all')
            $template.grantControls.operator | Should -Be 'OR'
            @($template.grantControls.builtInControls) | Should -Be @('compliantDevice')

            InModuleScope IntuneHydrationKit -Parameters @{ Policy = $template } {
                Test-ConditionalAccessPolicyRequiresP2 -Policy $Policy | Should -BeFalse
                Test-ConditionalAccessPolicyRequiresPreview -Policy $Policy | Should -BeNullOrEmpty
            }
        }

        It 'Should define Require app protection policy with compliantApplication grant for iOS and Android' {
            Test-Path -LiteralPath $script:appProtectionFile | Should -BeTrue
            $template = Get-Content -LiteralPath $script:appProtectionFile -Raw -Encoding utf8 | ConvertFrom-Json

            $template.displayName | Should -Be 'Require app protection policy'
            if ($template.PSObject.Properties['state'] -and -not [string]::IsNullOrWhiteSpace([string]$template.state)) {
                $template.state | Should -Be 'disabled'
            }
            @($template.conditions.users.includeUsers) | Should -Be @('All')
            @($template.conditions.users.excludeRoles) | Should -Contain $script:dirSyncRoleId
            @($template.conditions.applications.includeApplications) | Should -Be @('All')
            @($template.conditions.platforms.includePlatforms) | Should -Be @('android', 'iOS')
            @($template.conditions.clientAppTypes) | Should -Be @('browser', 'mobileAppsAndDesktopClients')
            $template.grantControls.operator | Should -Be 'OR'
            @($template.grantControls.builtInControls) | Should -Be @('compliantApplication')
            @($template.grantControls.builtInControls) | Should -Not -Contain 'approvedApplication'

            InModuleScope IntuneHydrationKit -Parameters @{ Policy = $template } {
                Test-ConditionalAccessPolicyRequiresP2 -Policy $Policy | Should -BeFalse
                Test-ConditionalAccessPolicyRequiresPreview -Policy $Policy | Should -BeNullOrEmpty
            }
        }

        It 'Should plan both templates as disabled WouldCreate under -WhatIf without writing to Graph' {
            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'Success' }) }) }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneConditionalAccessPolicy -TemplatePath $script:bundledCaDir -WhatIf -WarningAction SilentlyContinue)

            $compliantResult = $results | Where-Object { $_.Name -eq '[IHD] Require compliant device' }
            $appProtectionResult = $results | Where-Object { $_.Name -eq '[IHD] Require app protection policy' }

            $compliantResult | Should -Not -BeNullOrEmpty
            $compliantResult.Action | Should -Be 'WouldCreate'
            $compliantResult.State | Should -Be 'disabled'
            $compliantResult.TemplatePath | Should -BeExactly 'ConditionalAccess/Require compliant device.json'

            $appProtectionResult | Should -Not -BeNullOrEmpty
            $appProtectionResult.Action | Should -Be 'WouldCreate'
            $appProtectionResult.State | Should -Be 'disabled'
            $appProtectionResult.TemplatePath | Should -BeExactly 'ConditionalAccess/Require app protection policy.json'

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }

        It 'Should send both templates in disabled state when creating policies' {
            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM'; provisioningStatus = 'Success' }) }) }
                }
                return @{ value = @() }
            } -ModuleName IntuneHydrationKit

            $script:capturedBodies = @{}
            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    $script:capturedBodies[$item.Name] = $item.BodyJson | ConvertFrom-Json
                    [PSCustomObject]@{ Name = $item.Name; Type = 'ConditionalAccessPolicy'; Action = 'Created'; Status = 'Success'; State = $item.State }
                }
            } -ModuleName IntuneHydrationKit

            $results = @(Import-IntuneConditionalAccessPolicy -TemplatePath $script:bundledCaDir -WarningAction SilentlyContinue)

            $script:capturedBodies.ContainsKey('[IHD] Require compliant device') | Should -BeTrue
            $script:capturedBodies['[IHD] Require compliant device'].state | Should -Be 'disabled'
            @($script:capturedBodies['[IHD] Require compliant device'].grantControls.builtInControls) | Should -Be @('compliantDevice')

            $script:capturedBodies.ContainsKey('[IHD] Require app protection policy') | Should -BeTrue
            $script:capturedBodies['[IHD] Require app protection policy'].state | Should -Be 'disabled'
            @($script:capturedBodies['[IHD] Require app protection policy'].grantControls.builtInControls) | Should -Be @('compliantApplication')

            @($results | Where-Object { $_.Name -in @('[IHD] Require compliant device', '[IHD] Require app protection policy') -and $_.Action -eq 'Created' }).Count | Should -Be 2
        }
    }

    Context 'Create Mode' {
        BeforeAll {
            # Create template directory and files
            $caDir = Join-Path 'TestDrive:' 'CATemplates'
            New-Item -Path $caDir -ItemType Directory -Force | Out-Null
            $caPolicy = @{
                displayName   = 'Block Legacy Auth'
                state         = 'enabled'
                conditions    = @{ applications = @{ includeApplications = @('All') } }
                grantControls = @{ operator = 'OR'; builtInControls = @('block') }
            } | ConvertTo-Json -Depth 10
            Set-Content -Path (Join-Path $caDir 'Block Legacy Auth.json') -Value $caPolicy

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'CATemplates\Block Legacy Auth.json')
                        Name     = 'Block Legacy Auth.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-PremiumP2ServicePlans { return @('AAD_PREMIUM_P2', 'ENTRA_ID_GOVERNANCE') } -ModuleName IntuneHydrationKit
            Mock Test-ConditionalAccessPolicyRequiresP2 { return $false } -ModuleName IntuneHydrationKit
            Mock Test-ConditionalAccessPolicyRequiresPreview { return $null } -ModuleName IntuneHydrationKit
        }

        It 'Should force all policies to disabled state' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    $bodyObj = $item.BodyJson | ConvertFrom-Json
                    $bodyObj.state | Should -Be 'disabled'
                    [PSCustomObject]@{ Name = $item.Name; Type = 'ConditionalAccessPolicy'; Action = 'Created'; Status = 'Success' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CATemplates')

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
        }

        It 'Should skip policy that already exists' {
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'existing-id'; displayName = '[IHD] Block Legacy Auth'; state = 'disabled' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CATemplates')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -eq 'Already exists' })
            $skipped.Count | Should -Be 1
        }

        It 'Should skip policies requiring P2 when no P2 license' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'BASIC_PLAN'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            Mock Test-ConditionalAccessPolicyRequiresP2 { return $true } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CATemplates')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -like '*Premium P2*' })
            $skipped.Count | Should -Be 1
        }

        It 'Should skip policies requiring private preview features' {
            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            Mock Test-ConditionalAccessPolicyRequiresPreview { return 'networkAccess' } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CATemplates')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -like '*preview*' })
            $skipped.Count | Should -Be 1
        }
    }

    Context 'WhatIf Support' {
        BeforeAll {
            $caDir = Join-Path 'TestDrive:' 'CAWhatIf'
            New-Item -Path $caDir -ItemType Directory -Force | Out-Null
            $caPolicy = @{
                displayName   = 'Require MFA'
                state         = 'enabled'
                conditions    = @{ applications = @{ includeApplications = @('All') } }
                grantControls = @{ operator = 'OR'; builtInControls = @('mfa') }
            } | ConvertTo-Json -Depth 10
            Set-Content -Path (Join-Path $caDir 'Require MFA.json') -Value $caPolicy

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'CAWhatIf\Require MFA.json')
                        Name     = 'Require MFA.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-PremiumP2ServicePlans { return @('AAD_PREMIUM_P2') } -ModuleName IntuneHydrationKit
            Mock Test-ConditionalAccessPolicyRequiresP2 { return $false } -ModuleName IntuneHydrationKit
            Mock Test-ConditionalAccessPolicyRequiresPreview { return $null } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
        }

        It 'Should return WouldCreate when WhatIf is specified' {
            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CAWhatIf') -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
        }

        It 'Should not call batch operation when WhatIf is specified' {
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

            Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CAWhatIf') -WhatIf

            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $caDir = Join-Path 'TestDrive:' 'CADelete'
            New-Item -Path $caDir -ItemType Directory -Force | Out-Null
            $caPolicy = @{
                displayName   = 'Block Legacy Auth'
                state         = 'disabled'
                conditions    = @{ applications = @{ includeApplications = @('All') } }
                grantControls = @{ operator = 'OR'; builtInControls = @('block') }
            } | ConvertTo-Json -Depth 10
            Set-Content -Path (Join-Path $caDir 'Block Legacy Auth.json') -Value $caPolicy

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'CADelete\Block Legacy Auth.json')
                        Name     = 'Block Legacy Auth.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-PremiumP2ServicePlans { return @('AAD_PREMIUM_P2') } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'GET' -and $Uri -like '*subscribedSkus*') {
                    return @{ value = @(@{ capabilityStatus = 'Enabled'; servicePlans = @(@{ servicePlanName = 'AAD_PREMIUM_P2'; provisioningStatus = 'Success' }) }) }
                }
            } -ModuleName IntuneHydrationKit
        }

        It 'Should delete disabled policies matching template names' {
            $script:caDeleteListCallCount = 0

            Mock Get-GraphPagedResults {
                param($ProcessItems)
                $script:caDeleteListCallCount++

                if ($ProcessItems) {
                    if ($script:caDeleteListCallCount -eq 1) {
                        & $ProcessItems @(
                            @{ id = 'ca-1'; displayName = '[IHD] Block Legacy Auth'; state = 'disabled' }
                        )
                    }
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                return @([PSCustomObject]@{ Name = '[IHD] Block Legacy Auth'; Type = 'ConditionalAccessPolicy'; Action = 'Deleted'; Status = 'Success' })
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -Confirm:$false

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted.Count | Should -Be 1
        }

        It 'Should not delete a disabled policy that only shares the bare template name' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ id = 'admin-ca'; displayName = 'Block Legacy Auth'; state = 'disabled' })
                }
            } -ModuleName IntuneHydrationKit
            Mock Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -Confirm:$false

            @($result) | Should -HaveCount 1
            $result.Action | Should -Be 'Skipped'
            $result.Id | Should -Be 'admin-ca'
            $result.Status | Should -BeLike 'Not deleted: name does not carry the import prefix*'
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 0 -Exactly
        }

        It 'Should delete policies that carry a custom -Prefix' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ id = 'ca-1'; displayName = 'Hydration - Block Legacy Auth'; state = 'disabled' })
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -Prefix 'Hydration - ' -RemoveExisting -WhatIf

            $result.Action | Should -Be 'WouldDelete'
        }

        It 'Should skip enabled policies during delete' {
            $script:caListCallCount = 0

            Mock Get-GraphPagedResults {
                param($ProcessItems)
                $script:caListCallCount++

                if ($ProcessItems -and $script:caListCallCount -eq 1) {
                    & $ProcessItems @(
                        @{ id = 'ca-1'; displayName = '[IHD] Block Legacy Auth'; state = 'enabled' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -Confirm:$false

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -BeLike '*must be disabled*'
        }

        It 'Should return WouldDelete in WhatIf mode' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'ca-1'; displayName = '[IHD] Block Legacy Auth'; state = 'disabled' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -WhatIf

            $wouldDelete = @($result | Where-Object { $_.Action -eq 'WouldDelete' })
            $wouldDelete.Count | Should -Be 1
        }

        It 'Should refetch and delete newly visible disabled policies across delete passes' {
            $script:caListCallCount = 0
            $script:caTemplateFiles = @(
                [PSCustomObject]@{
                    FullName = (Join-Path 'TestDrive:' 'CADelete\Block Legacy Auth.json')
                    Name     = 'Block Legacy Auth.json'
                }
                [PSCustomObject]@{
                    FullName = (Join-Path 'TestDrive:' 'CADelete\Require MFA.json')
                    Name     = 'Require MFA.json'
                }
            )

            Mock Get-HydrationTemplates {
                $script:caTemplateFiles
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults {
                param($ProcessItems)
                $script:caListCallCount++

                if (-not $ProcessItems) {
                    return
                }

                switch ($script:caListCallCount) {
                    1 {
                        & $ProcessItems @(
                            @{ id = 'ca-1'; displayName = '[IHD] Block Legacy Auth'; state = 'disabled' }
                        )
                    }
                    2 {
                        & $ProcessItems @(
                            @{ id = 'ca-2'; displayName = '[IHD] Require MFA'; state = 'disabled' }
                        )
                    }
                    default { }
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                param($Items)
                foreach ($item in $Items) {
                    [PSCustomObject]@{
                        Name   = $item.Name
                        Type   = 'ConditionalAccessPolicy'
                        Action = 'Deleted'
                        Status = 'Success'
                    }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -Confirm:$false

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted.Count | Should -Be 2
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 2
        }

        It 'Should not duplicate failed delete results across delete passes' {
            $script:caListCallCount = 0

            Mock Get-GraphPagedResults {
                param($ProcessItems)
                $script:caListCallCount++

                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'ca-1'; displayName = '[IHD] Block Legacy Auth'; state = 'disabled' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-GraphBatchOperation {
                @([PSCustomObject]@{
                        Name   = '[IHD] Block Legacy Auth'
                        Type   = 'ConditionalAccessPolicy'
                        Action = 'Failed'
                        Status = 'Delete failed: Access denied'
                    })
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneConditionalAccessPolicy -TemplatePath (Join-Path 'TestDrive:' 'CADelete') -RemoveExisting -Confirm:$false

            $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
            $failed.Count | Should -Be 1
            Should -Invoke Invoke-GraphBatchOperation -ModuleName IntuneHydrationKit -Times 1
        }
    }
}
