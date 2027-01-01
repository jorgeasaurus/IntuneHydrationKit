#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    $script:BundledTemplatesPath = (Resolve-Path (Join-Path $modulePath 'Templates')).Path
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Import-IntuneNotificationTemplate' {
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
            $command = Get-Command Import-IntuneNotificationTemplate
            $param = $command.Parameters['TemplatePath']

            $param | Should -Not -BeNullOrEmpty
        }

        It 'Should support ShouldProcess' {
            $command = Get-Command Import-IntuneNotificationTemplate
            $cmdletBinding = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }

            $cmdletBinding.SupportsShouldProcess | Should -Be $true
        }

        It 'Should have RemoveExisting switch parameter' {
            $command = Get-Command Import-IntuneNotificationTemplate
            $param = $command.Parameters['RemoveExisting']

            $param | Should -Not -BeNullOrEmpty
            $param.ParameterType | Should -Be ([switch])
        }
    }

    Context 'Template Loading' {
        It 'Should return empty array when template directory does not exist' {
            $result = Import-IntuneNotificationTemplate -TemplatePath 'TestDrive:\NonExistent'

            $result | Should -BeNullOrEmpty
        }

        It 'Should return empty array when no templates found' {
            New-Item -Path 'TestDrive:\EmptyNotifications' -ItemType Directory -Force | Out-Null

            Mock Get-HydrationTemplates { @() } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath 'TestDrive:\EmptyNotifications'

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'Create Mode' {
        BeforeAll {
            $notifDir = Join-Path 'TestDrive:' 'NotifTemplates'
            New-Item -Path $notifDir -ItemType Directory -Force | Out-Null
            $templateJson = @{
                displayName       = 'Compliance Reminder'
                brandingOptions   = 'includeCompanyLogo'
                localizedMessages = @(
                    @{
                        locale          = 'en-us'
                        subject         = 'Device Compliance Required'
                        messageTemplate = 'Your device is not compliant.'
                        isDefault       = $true
                    }
                )
            } | ConvertTo-Json -Depth 10
            Set-Content -Path (Join-Path $notifDir 'ComplianceReminder.json') -Value $templateJson

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'NotifTemplates\ComplianceReminder.json')
                        Name     = 'ComplianceReminder.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Copy-DeepObject {
                param($InputObject)
                return $InputObject
            } -ModuleName IntuneHydrationKit
        }

        It 'Should create notification template and localized messages' {
            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -like '*notificationMessageTemplates') {
                    return @{ id = 'new-template-id'; displayName = '[IHD] Compliance Reminder' }
                }
                if ($Method -eq 'POST' -and $Uri -like '*localizedNotificationMessages*') {
                    return @{ id = 'locale-id' }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifTemplates'))

            # Raw Graph localizedNotificationMessages POST response must not leak into output
            $result.Count | Should -Be 1
            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            $created[0].Name | Should -Be '[IHD] Compliance Reminder'

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST' -and $Uri -like '*localizedNotificationMessages*'
            }
        }

        It 'Should skip template that already exists (verified by targeted GET)' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'existing-id'; displayName = '[IHD] Compliance Reminder' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            # Targeted GET succeeds → template genuinely exists
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*notificationMessageTemplates/existing-id*') {
                    return @{ id = 'existing-id'; displayName = '[IHD] Compliance Reminder' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifTemplates')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -eq 'Already exists' })
            $skipped.Count | Should -Be 1
        }

        It 'Should skip template matching legacy unprefixed name (verified by targeted GET)' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'legacy-id'; displayName = 'Compliance Reminder' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            # Targeted GET succeeds → legacy template genuinely exists
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'GET' -and $Uri -like '*notificationMessageTemplates/legacy-id*') {
                    return @{ id = 'legacy-id'; displayName = 'Compliance Reminder' }
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifTemplates')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -like '*legacy*' })
            $skipped.Count | Should -Be 1
        }

        It 'Should create template when prefetch returns stale data (targeted GET returns <Label>)' -ForEach @(
            @{ Label = '404'; Status = [System.Net.HttpStatusCode]::NotFound; Code = 'NotFound' }
            @{ Label = '400 ResourceNotFound'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'ResourceNotFound' }
        ) {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'stale-id'; displayName = '[IHD] Compliance Reminder' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $getError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Not found' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                # Targeted GET fails → template was deleted (stale listing)
                if ($Method -eq 'GET' -and $Uri -like '*notificationMessageTemplates/stale-id*') {
                    throw $getError
                }
                if ($Method -eq 'POST' -and $Uri -like '*notificationMessageTemplates') {
                    return @{ id = 'new-id'; displayName = '[IHD] Compliance Reminder' }
                }
                if ($Method -eq 'POST' -and $Uri -like '*localizedNotificationMessages*') {
                    return @{ id = 'locale-id' }
                }
            }.GetNewClosure() -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifTemplates'))

            # Raw Graph localizedNotificationMessages POST response must not leak into output
            $result.Count | Should -Be 1
            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            $created[0].Name | Should -Be '[IHD] Compliance Reminder'
        }

        It 'Should report partial success when localized message creation fails' {
            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/notificationMessageTemplates') {
                    return @{ id = 'new-template-id'; displayName = '[IHD] Compliance Reminder' }
                }
                if ($Method -eq 'POST' -and $Uri -like '*localizedNotificationMessages*') {
                    throw [System.Exception]::new('Localized message failed')
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifTemplates')

            $created = @($result | Where-Object { $_.Action -eq 'Created' })
            $created.Count | Should -Be 1
            $created[0].Status | Should -BeLike 'PartialSuccess*'

            $failedLocalizedMessages = @($result | Where-Object {
                    $_.Action -eq 'Failed' -and
                    $_.Type -eq 'NotificationTemplateLocalizedMessage'
                })
            $failedLocalizedMessages.Count | Should -Be 1
            $failedLocalizedMessages[0].Status | Should -BeLike 'Localized message create failed:*'
        }
    }

    Context 'WhatIf Support' {
        BeforeAll {
            $notifDir = Join-Path 'TestDrive:' 'NotifWhatIf'
            New-Item -Path $notifDir -ItemType Directory -Force | Out-Null
            $templateJson = @{
                displayName     = 'WhatIf Template'
                brandingOptions = 'includeCompanyLogo'
            } | ConvertTo-Json -Depth 10
            Set-Content -Path (Join-Path $notifDir 'WhatIfTemplate.json') -Value $templateJson

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'NotifWhatIf\WhatIfTemplate.json')
                        Name     = 'WhatIfTemplate.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
            Mock Copy-DeepObject { param($InputObject) return $InputObject } -ModuleName IntuneHydrationKit
        }

        It 'Should return WouldCreate without calling Graph POST' {
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifWhatIf') -WhatIf

            $result | Should -Not -BeNullOrEmpty
            $result[0].Action | Should -Be 'WouldCreate'
            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -eq 'POST'
            } -Times 0
        }
    }

    Context 'Delete Mode' {
        BeforeAll {
            $notifDir = Join-Path 'TestDrive:' 'NotifDelete'
            New-Item -Path $notifDir -ItemType Directory -Force | Out-Null
            $templateJson = @{
                displayName     = 'Delete Template'
                brandingOptions = 'includeCompanyLogo'
            } | ConvertTo-Json -Depth 10
            $script:notifDeleteTemplateFile = Join-Path $notifDir 'DeleteTemplate.json'
            Set-Content -Path $script:notifDeleteTemplateFile -Value $templateJson

            Mock Get-HydrationTemplates {
                @(Get-Item -Path $script:notifDeleteTemplateFile)
            } -ModuleName IntuneHydrationKit
        }

        It 'Should delete templates matching template file names' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'tmpl-1'; displayName = '[IHD] Delete Template' },
                        @{ id = 'tmpl-2'; displayName = 'Unrelated Template' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'DELETE') { return $null }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifDelete') -RemoveExisting -Confirm:$false

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted.Count | Should -Be 1
            $deleted[0].Name | Should -Be '[IHD] Delete Template'
        }

        It 'Should return WouldDelete in WhatIf mode' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'tmpl-1'; displayName = '[IHD] Delete Template' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifDelete') -RemoveExisting -WhatIf

            $wouldDelete = @($result | Where-Object { $_.Action -eq 'WouldDelete' })
            $wouldDelete.Count | Should -Be 1
        }

        It 'Should not delete a template that only shares the bare template name' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ id = 'admin-tmpl'; displayName = 'Delete Template' })
                }
            } -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifDelete') -RemoveExisting -WhatIf

            @($result) | Should -HaveCount 1
            $result.Action | Should -Be 'Skipped'
            $result.Id | Should -Be 'admin-tmpl'
            $result.Status | Should -BeLike 'Not deleted: name does not carry the import prefix*'
        }

        It 'Should report Skipped Already deleted when DELETE returns <Label>' -ForEach @(
            @{ Label = '404 NotFound'; Status = [System.Net.HttpStatusCode]::NotFound; Code = 'NotFound' }
            @{ Label = '400 ResourceNotFound'; Status = [System.Net.HttpStatusCode]::BadRequest; Code = 'ResourceNotFound' }
        ) {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ id = 'tmpl-1'; displayName = '[IHD] Delete Template' })
                }
            } -ModuleName IntuneHydrationKit

            $deleteError = & {
                $ex = [System.Exception]::new("Response status code does not indicate success: $([int]$Status).")
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = $Status }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = 'Not found' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'DELETE') { throw $deleteError }
            }.GetNewClosure() -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifDelete') -RemoveExisting -Confirm:$false

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Skipped'
            $result[0].Status | Should -Be 'Already deleted'
            $result[0].HttpStatus | Should -Be ([int]$Status)
            $result[0].ErrorCode | Should -BeExactly $Code
        }

        It 'Should report Failed when DELETE returns non-ResourceNotFound 400 BadRequest' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(@{ id = 'tmpl-1'; displayName = '[IHD] Delete Template' })
                }
            } -ModuleName IntuneHydrationKit

            $deleteError = & {
                $ex = [System.Exception]::new('Response status code does not indicate success: 400.')
                $ex | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::BadRequest }) -Force
                $rec = [System.Management.Automation.ErrorRecord]::new($ex, 'GraphError', 'NotSpecified', $null)
                $rec.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = 'BadRequest'; message = 'Invalid request' } } | ConvertTo-Json -Compress))
                return $rec
            }

            Mock Invoke-MgGraphRequest {
                param($Method)
                if ($Method -eq 'DELETE') { throw $deleteError }
            }.GetNewClosure() -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifDelete') -RemoveExisting -Confirm:$false

            $result | Should -HaveCount 1
            $result[0].Action | Should -Be 'Failed'
            $result[0].HttpStatus | Should -Be 400
            $result[0].ErrorCode | Should -BeExactly 'BadRequest'
        }
    }

    Context 'Error Handling' {
        It 'Should handle missing displayName in template' {
            $badDir = Join-Path 'TestDrive:' 'NotifBad'
            New-Item -Path $badDir -ItemType Directory -Force | Out-Null
            Set-Content -Path (Join-Path $badDir 'Bad.json') -Value '{"brandingOptions": "none"}'

            Mock Get-HydrationTemplates {
                @([PSCustomObject]@{
                        FullName = (Join-Path 'TestDrive:' 'NotifBad\Bad.json')
                        Name     = 'Bad.json'
                    })
            } -ModuleName IntuneHydrationKit

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit

            $result = Import-IntuneNotificationTemplate -TemplatePath (Join-Path 'TestDrive:' 'NotifBad')

            $failed = @($result | Where-Object { $_.Action -eq 'Failed' })
            $failed.Count | Should -Be 1
            $failed[0].Status | Should -BeLike '*Missing displayName*'
        }
    }

    Context 'Bundled Notification Templates' {
        BeforeAll {
            $script:PreviousTemplatesPath = InModuleScope IntuneHydrationKit { $script:TemplatesPath }
            InModuleScope IntuneHydrationKit -Parameters @{ Value = $script:BundledTemplatesPath } {
                $script:TemplatesPath = $Value
                $script:ImportPrefix = '[IHD] '
                $script:StrictImportPrefix = $false
            }
        }

        AfterAll {
            InModuleScope IntuneHydrationKit -Parameters @{ Value = $script:PreviousTemplatesPath } {
                $script:TemplatesPath = $Value
            }
        }

        It 'Should preview all bundled notification templates with -WhatIf and make no tenant writes' {
            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneNotificationTemplate -WhatIf)

            $result | Should -HaveCount 3
            @($result | Where-Object { $_.Action -eq 'WouldCreate' -and $_.Status -eq 'DryRun' -and $_.Type -eq 'NotificationTemplate' }) | Should -HaveCount 3
            @($result.Name | Sort-Object) | Should -Be @('[IHD] Final Alert', '[IHD] First Alert', '[IHD] Second Alert')
            @($result.TemplatePath | Sort-Object) | Should -Be @(
                'Notifications/Final-Warning.json',
                'Notifications/First-Warning.json',
                'Notifications/Second-Warning.json'
            )

            Should -Invoke Invoke-MgGraphRequest -ModuleName IntuneHydrationKit -ParameterFilter {
                $Method -in @('POST', 'PATCH', 'PUT', 'DELETE')
            } -Times 0
        }

        It 'Should create all bundled notification templates and localized messages' {
            $script:CreatedTemplates = [System.Collections.Generic.List[object]]::new()
            $script:CreatedLocalizedMessages = [System.Collections.Generic.List[object]]::new()
            $script:NextTemplateIndex = 0

            Mock Get-GraphPagedResults -ModuleName IntuneHydrationKit
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri, $Body)
                if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceManagement/notificationMessageTemplates') {
                    $script:NextTemplateIndex++
                    $parsed = $Body | ConvertFrom-Json
                    $script:CreatedTemplates.Add($parsed)
                    return @{ id = "tmpl-$($script:NextTemplateIndex)"; displayName = $parsed.displayName }
                }
                if ($Method -eq 'POST' -and $Uri -like 'beta/deviceManagement/notificationMessageTemplates/*/localizedNotificationMessages') {
                    $parsed = $Body | ConvertFrom-Json
                    $script:CreatedLocalizedMessages.Add($parsed)
                    return @{ id = "loc-$($parsed.locale)" }
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneNotificationTemplate -Confirm:$false)

            $result | Should -HaveCount 3
            @($result | Where-Object { $_.Action -eq 'Created' -and $_.Status -eq 'Success' }) | Should -HaveCount 3
            @($result.Name | Sort-Object) | Should -Be @('[IHD] Final Alert', '[IHD] First Alert', '[IHD] Second Alert')

            $script:CreatedTemplates | Should -HaveCount 3
            foreach ($tmpl in $script:CreatedTemplates) {
                $tmpl.PSObject.Properties['localizedMessages'] | Should -BeNullOrEmpty
                @($tmpl.roleScopeTagIds) | Should -Be @('0')
                $tmpl.brandingOptions | Should -BeExactly 'includeCompanyLogo,includeCompanyName,includeContactInformation'
            }

            $script:CreatedLocalizedMessages | Should -HaveCount 3
            foreach ($msg in $script:CreatedLocalizedMessages) {
                $msg.isDefault | Should -BeTrue
                $msg.locale | Should -BeExactly 'en-US'
                [string]::IsNullOrWhiteSpace([string]$msg.messageTemplate) | Should -BeFalse
            }
            @($script:CreatedLocalizedMessages.subject | Sort-Object) | Should -Be @('Final Warning', 'First Warning', 'Second Warning')
        }

        It 'Should delete only prefixed bundled notification templates in -RemoveExisting mode' {
            Mock Get-GraphPagedResults {
                param($ProcessItems)
                if ($ProcessItems) {
                    & $ProcessItems @(
                        @{ id = 'id-1'; displayName = '[IHD] First Alert' }
                        @{ id = 'id-2'; displayName = '[IHD] Second Alert' }
                        @{ id = 'id-3'; displayName = '[IHD] Final Alert' }
                        @{ id = 'id-4'; displayName = 'Second Alert' }
                        @{ id = 'id-5'; displayName = 'Final Alert' }
                        @{ id = 'id-6'; displayName = '[IHD] Custom Notification' }
                    )
                }
            } -ModuleName IntuneHydrationKit

            $script:DeletedUris = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-MgGraphRequest {
                param($Method, $Uri)
                if ($Method -eq 'DELETE') {
                    $script:DeletedUris.Add($Uri)
                    return $null
                }
            } -ModuleName IntuneHydrationKit

            $result = @(Import-IntuneNotificationTemplate -RemoveExisting -Confirm:$false)

            $deleted = @($result | Where-Object { $_.Action -eq 'Deleted' })
            $deleted | Should -HaveCount 3
            @($deleted.Name | Sort-Object) | Should -Be @('[IHD] Final Alert', '[IHD] First Alert', '[IHD] Second Alert')

            $skipped = @($result | Where-Object { $_.Action -eq 'Skipped' })
            $skipped | Should -HaveCount 2
            @($skipped.Name | Sort-Object) | Should -Be @('Final Alert', 'Second Alert')
            foreach ($entry in $skipped) {
                $entry.Status | Should -BeLike 'Not deleted: name does not carry the import prefix*'
            }

            @($script:DeletedUris | Sort-Object) | Should -Be @(
                'beta/deviceManagement/notificationMessageTemplates/id-1',
                'beta/deviceManagement/notificationMessageTemplates/id-2',
                'beta/deviceManagement/notificationMessageTemplates/id-3'
            )
        }
    }
}
