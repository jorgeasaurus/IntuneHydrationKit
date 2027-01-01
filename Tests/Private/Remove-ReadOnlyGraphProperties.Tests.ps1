#Requires -Modules Pester

BeforeAll {
    $functionPath = Join-Path $PSScriptRoot '..\..\Private\Utilities\Remove-ReadOnlyGraphProperties.ps1'
    . $functionPath
}

Describe 'Remove-ReadOnlyGraphProperties' {
    Context 'Core read-only properties' {
        It 'Should remove id property' {
            $obj = [PSCustomObject]@{ id = 'abc-123'; displayName = 'Test' }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['id'] | Should -BeNullOrEmpty
        }

        It 'Should remove createdDateTime property' {
            $obj = [PSCustomObject]@{ createdDateTime = '2024-01-01'; displayName = 'Test' }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['createdDateTime'] | Should -BeNullOrEmpty
        }

        It 'Should remove lastModifiedDateTime property' {
            $obj = [PSCustomObject]@{ lastModifiedDateTime = '2024-01-01'; displayName = 'Test' }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['lastModifiedDateTime'] | Should -BeNullOrEmpty
        }

        It 'Should remove version property' {
            $obj = [PSCustomObject]@{ version = '1'; displayName = 'Test' }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['version'] | Should -BeNullOrEmpty
        }

        It 'Should remove @odata.context property' {
            $obj = [PSCustomObject]@{ '@odata.context' = 'https://graph.microsoft.com'; displayName = 'Test' }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['@odata.context'] | Should -BeNullOrEmpty
        }

        It 'Should remove all core read-only properties at once' {
            $obj = [PSCustomObject]@{
                id                   = 'abc-123'
                createdDateTime      = '2024-01-01'
                lastModifiedDateTime = '2024-06-01'
                version              = '3'
                '@odata.context'     = 'https://graph.microsoft.com'
                displayName          = 'Keep This'
                description          = 'Also keep'
            }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['createdDateTime'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['lastModifiedDateTime'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['version'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['@odata.context'] | Should -BeNullOrEmpty
        }
    }

    Context 'Preserving non-read-only properties' {
        It 'Should preserve displayName and description' {
            $obj = [PSCustomObject]@{
                id          = 'abc-123'
                displayName = 'My Policy'
                description = 'Important policy'
            }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.displayName | Should -Be 'My Policy'
            $obj.description | Should -Be 'Important policy'
        }

        It 'Should preserve custom properties' {
            $obj = [PSCustomObject]@{
                id            = 'abc-123'
                customProp    = 'value'
                '@odata.type' = '#microsoft.graph.policy'
            }
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj.customProp | Should -Be 'value'
            $obj.'@odata.type' | Should -Be '#microsoft.graph.policy'
        }
    }

    Context 'AdditionalProperties parameter' {
        It 'Should remove additional specified properties' {
            $obj = [PSCustomObject]@{
                id              = 'abc-123'
                displayName     = 'Test'
                roleScopeTagIds = @('0')
                settingCount    = 5
            }
            Remove-ReadOnlyGraphProperties -InputObject $obj -AdditionalProperties @('roleScopeTagIds', 'settingCount')
            $obj.PSObject.Properties['roleScopeTagIds'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['settingCount'] | Should -BeNullOrEmpty
            $obj.displayName | Should -Be 'Test'
        }

        It 'Should remove both core and additional properties' {
            $obj = [PSCustomObject]@{
                id          = 'abc-123'
                displayName = 'Test'
                customField = 'remove me'
            }
            Remove-ReadOnlyGraphProperties -InputObject $obj -AdditionalProperties @('customField')
            $obj.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $obj.PSObject.Properties['customField'] | Should -BeNullOrEmpty
            $obj.displayName | Should -Be 'Test'
        }
    }

    Context 'Properties that do not exist' {
        It 'Should not error when properties are missing from object' {
            $obj = [PSCustomObject]@{ displayName = 'Test' }
            { Remove-ReadOnlyGraphProperties -InputObject $obj } | Should -Not -Throw
        }

        It 'Should not error when additional properties are missing' {
            $obj = [PSCustomObject]@{ displayName = 'Test' }
            { Remove-ReadOnlyGraphProperties -InputObject $obj -AdditionalProperties @('nonExistent') } | Should -Not -Throw
        }
    }

    Context 'In-place modification' {
        It 'Should modify the original object (not return a copy)' {
            $obj = [PSCustomObject]@{ id = 'abc-123'; displayName = 'Test' }
            $originalRef = $obj
            Remove-ReadOnlyGraphProperties -InputObject $obj
            $obj | Should -Be $originalRef
            $obj.PSObject.Properties['id'] | Should -BeNullOrEmpty
        }
    }

    Context 'Recursive metadata cleanup' {
        It 'Should remove nested ids, action metadata, and invalid odata annotations recursively' {
            $obj = [PSCustomObject]@{
                displayName = 'Test'
                settings    = @(
                    [PSCustomObject]@{
                        id                            = 'setting-1'
                        '@odata.type'                 = '#microsoft.graph.deviceManagementComplexSettingInstance'
                        '@odata.id'                   = 'settings/1'
                        'value@odata.associationLink' = 'https://graph/value/$ref'
                        '#microsoft.graph.assign'     = @{ title = 'assign' }
                        value                         = [PSCustomObject]@{
                            id                                        = 'value-1'
                            '@odata.type'                             = '#microsoft.graph.someType'
                            'definition@odata.bind'                   = 'https://graph/definition'
                            'settingDefinitions@odata.navigationLink' = 'https://graph/settingDefinitions'
                        }
                    }
                )
            }

            Remove-ReadOnlyGraphProperties -InputObject $obj

            $setting = $obj.settings[0]
            $setting.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $setting.PSObject.Properties['@odata.id'] | Should -BeNullOrEmpty
            $setting.PSObject.Properties['value@odata.associationLink'] | Should -BeNullOrEmpty
            $setting.PSObject.Properties['#microsoft.graph.assign'] | Should -BeNullOrEmpty
            $setting.'@odata.type' | Should -Be '#microsoft.graph.deviceManagementComplexSettingInstance'

            $value = $setting.value
            $value.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $value.PSObject.Properties['settingDefinitions@odata.navigationLink'] | Should -BeNullOrEmpty
            $value.'@odata.type' | Should -Be '#microsoft.graph.someType'
            $value.'definition@odata.bind' | Should -Be 'https://graph/definition'
        }

        It 'Should stop revisiting reference cycles while still cleaning note properties' {
            $child = [PSCustomObject]@{
                id          = 'child-1'
                displayName = 'Child'
            }

            $parent = [PSCustomObject]@{
                id          = 'parent-1'
                displayName = 'Parent'
                child       = $child
            }

            $child | Add-Member -NotePropertyName parent -NotePropertyValue $parent

            { Remove-ReadOnlyGraphProperties -InputObject $parent } | Should -Not -Throw

            $parent.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $child.PSObject.Properties['id'] | Should -BeNullOrEmpty
            $parent.displayName | Should -Be 'Parent'
            $child.displayName | Should -Be 'Child'
        }

        It 'Should stop revisiting circular hashtable references while cleaning read-only keys' {
            $child = @{
                id          = 'dict-child-1'
                displayName = 'ChildDict'
            }
            $parent = @{
                id          = 'dict-parent-1'
                displayName = 'ParentDict'
                child       = $child
            }
            $child['parent'] = $parent

            { Remove-ReadOnlyGraphProperties -InputObject $parent } | Should -Not -Throw

            $parent.ContainsKey('id') | Should -BeFalse
            $child.ContainsKey('id') | Should -BeFalse
            $parent['displayName'] | Should -Be 'ParentDict'
            $child['displayName'] | Should -Be 'ChildDict'
        }
    }

    Context 'ODataAnnotationsOnly mode' {
        It 'Should remove plain and prefixed @odata annotations while keeping id and @odata.type' {
            $json = '{"id":"keep-id","@odata.context":"https://graph.microsoft.com/x","grantControls":{"operator":"OR","authenticationStrength@odata.context":"https://graph.microsoft.com/y"},"conditions":{"users":{"targets":[{"@odata.type":"#microsoft.graph.conditionalAccessAllExternalTenants","membershipKind":"all"}]}}}'
            $obj = $json | ConvertFrom-Json

            Remove-ReadOnlyGraphProperties -InputObject $obj -ODataAnnotationsOnly

            $obj.id | Should -Be 'keep-id'
            $obj.PSObject.Properties.Name | Should -Not -Contain '@odata.context'
            $obj.grantControls.PSObject.Properties.Name | Should -Not -Contain 'authenticationStrength@odata.context'
            $obj.grantControls.operator | Should -Be 'OR'
            $obj.conditions.users.targets[0].'@odata.type' | Should -Be '#microsoft.graph.conditionalAccessAllExternalTenants'
        }

        It 'Should handle null input without error' {
            { Remove-ReadOnlyGraphProperties -InputObject $null -ODataAnnotationsOnly } | Should -Not -Throw
        }

        It 'Should strip all annotations except @odata.type from bundled CA templates' {
            $templateDir = Join-Path $PSScriptRoot '..\..\Templates\ConditionalAccess'
            $templates = Get-ChildItem -Path $templateDir -Filter '*.json' -File

            $templates | Should -Not -BeNullOrEmpty

            foreach ($template in $templates) {
                $policy = Get-Content -Path $template.FullName -Raw | ConvertFrom-Json
                Remove-ReadOnlyGraphProperties -InputObject $policy -ODataAnnotationsOnly
                $serialized = $policy | ConvertTo-Json -Depth 20 -Compress
                $withoutType = $serialized -replace '"@odata\.type"', ''
                $withoutType | Should -Not -Match '@odata\.'
            }
        }
    }
}
