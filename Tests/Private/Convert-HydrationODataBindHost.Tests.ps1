#Requires -Modules Pester

BeforeAll {
    $functionPath = Join-Path $PSScriptRoot '..\..\Private\Utilities\Convert-HydrationODataBindHost.ps1'
    . $functionPath

    $script:DefinitionPath = "/beta/deviceManagement/groupPolicyDefinitions('def-1')"
    $script:PresentationPath = "/beta/deviceManagement/groupPolicyDefinitions('def-1')/presentations('pres-1')"

    function New-DefinitionValuesJson {
        param(
            [Parameter(Mandatory)]
            [string]$GraphHost
        )

        return @{
            '@odata.type'    = '#microsoft.graph.groupPolicyConfiguration'
            displayName      = 'VS Code Policy'
            definitionValues = @(
                @{
                    enabled                 = $true
                    'definition@odata.bind' = "$GraphHost$script:DefinitionPath"
                    presentationValues      = @(
                        @{
                            '@odata.type'             = '#microsoft.graph.groupPolicyPresentationValueText'
                            value                     = 'default'
                            'presentation@odata.bind' = "$GraphHost$script:PresentationPath"
                        }
                    )
                }
                @{
                    enabled                 = $false
                    'definition@odata.bind' = "$GraphHost/beta/deviceManagement/groupPolicyDefinitions('def-2')"
                }
            )
        } | ConvertTo-Json -Depth 20
    }
}

Describe 'Convert-HydrationODataBindHost' {
    Context 'Sovereign cloud rewrite' {
        It 'Should rewrite nested definition and presentation binds in a ConvertFrom-Json body for <Environment>' -ForEach @(
            @{ Environment = 'USGov'; Endpoint = 'https://graph.microsoft.us' }
            @{ Environment = 'USGovDoD'; Endpoint = 'https://dod-graph.microsoft.us' }
            @{ Environment = 'China'; Endpoint = 'https://microsoftgraph.chinacloudapi.cn' }
        ) {
            $body = New-DefinitionValuesJson -GraphHost 'https://graph.microsoft.com' | ConvertFrom-Json -Depth 20

            $count = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri $Endpoint

            $count | Should -Be 3
            $body.definitionValues[0].'definition@odata.bind' | Should -BeExactly "$Endpoint$script:DefinitionPath"
            $body.definitionValues[0].presentationValues[0].'presentation@odata.bind' | Should -BeExactly "$Endpoint$script:PresentationPath"
            $body.definitionValues[1].'definition@odata.bind' | Should -BeExactly "$Endpoint/beta/deviceManagement/groupPolicyDefinitions('def-2')"
        }

        It 'Should rewrite nested binds in a hashtable body for <Environment>' -ForEach @(
            @{ Environment = 'USGov'; Endpoint = 'https://graph.microsoft.us' }
            @{ Environment = 'USGovDoD'; Endpoint = 'https://dod-graph.microsoft.us' }
            @{ Environment = 'China'; Endpoint = 'https://microsoftgraph.chinacloudapi.cn' }
        ) {
            $body = New-DefinitionValuesJson -GraphHost 'https://graph.microsoft.com' | ConvertFrom-Json -Depth 20 -AsHashtable

            $count = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri $Endpoint

            $count | Should -Be 3
            $body.definitionValues[0]['definition@odata.bind'] | Should -BeExactly "$Endpoint$script:DefinitionPath"
            $body.definitionValues[0].presentationValues[0]['presentation@odata.bind'] | Should -BeExactly "$Endpoint$script:PresentationPath"
            $body.definitionValues[1]['definition@odata.bind'] | Should -BeExactly "$Endpoint/beta/deviceManagement/groupPolicyDefinitions('def-2')"
        }

        It 'Should leave the body unchanged for the Global endpoint' {
            $json = New-DefinitionValuesJson -GraphHost 'https://graph.microsoft.com'
            $body = $json | ConvertFrom-Json -Depth 20

            $count = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.com'

            $count | Should -Be 3
            ($body | ConvertTo-Json -Depth 20) | Should -BeExactly ($json | ConvertFrom-Json -Depth 20 | ConvertTo-Json -Depth 20)
        }

        It 'Should only count commercial binds when no GraphBaseUri is given' {
            $json = New-DefinitionValuesJson -GraphHost 'https://graph.microsoft.com'
            $body = $json | ConvertFrom-Json -Depth 20

            $count = Convert-HydrationODataBindHost -InputObject $body

            $count | Should -Be 3
            ($body | ConvertTo-Json -Depth 20) | Should -BeExactly ($json | ConvertFrom-Json -Depth 20 | ConvertTo-Json -Depth 20)
        }

        It 'Should not double the slash when the base URI ends with one' {
            $body = [PSCustomObject]@{ 'definition@odata.bind' = "https://graph.microsoft.com$script:DefinitionPath" }

            $null = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.us/'

            $body.'definition@odata.bind' | Should -BeExactly "https://graph.microsoft.us$script:DefinitionPath"
        }
    }

    Context 'String array bind values' {
        It 'Should rewrite commercial entries of a string array bind and keep the others' {
            $body = [PSCustomObject]@{
                displayName         = 'Group'
                'owners@odata.bind' = @(
                    'https://graph.microsoft.com/v1.0/directoryObjects/owner-1'
                    'directoryObjects/owner-2'
                    'https://graph.microsoft.com/v1.0/directoryObjects/owner-3'
                )
            }

            $count = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.us'

            $count | Should -Be 2
            $body.'owners@odata.bind' | Should -Be @(
                'https://graph.microsoft.us/v1.0/directoryObjects/owner-1'
                'directoryObjects/owner-2'
                'https://graph.microsoft.us/v1.0/directoryObjects/owner-3'
            )
        }

        It 'Should keep a single-entry bind array an array' {
            $body = @{ 'members@odata.bind' = @('https://graph.microsoft.com/v1.0/directoryObjects/member-1') }

            $null = Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://dod-graph.microsoft.us'

            , $body['members@odata.bind'] | Should -BeOfType [array]
            $body['members@odata.bind'][0] | Should -BeExactly 'https://dod-graph.microsoft.us/v1.0/directoryObjects/member-1'
        }
    }

    Context 'Values that must stay unchanged' {
        It 'Should leave <Case> alone' -ForEach @(
            @{ Case = 'a bind to another host'; Name = 'definition@odata.bind'; Value = "https://graph.microsoft.us/beta/deviceManagement/groupPolicyDefinitions('def-1')" }
            @{ Case = 'a relative bind'; Name = 'definition@odata.bind'; Value = "deviceManagement/groupPolicyDefinitions('def-1')" }
            @{ Case = 'a look-alike host with a longer domain'; Name = 'definition@odata.bind'; Value = 'https://graph.microsoft.com.evil.example/beta/x' }
            @{ Case = 'a look-alike host with a suffix'; Name = 'definition@odata.bind'; Value = 'https://graph.microsoft.comx/beta/x' }
            @{ Case = 'a commercial host that is not at the start'; Name = 'definition@odata.bind'; Value = 'https://proxy.example/https://graph.microsoft.com/beta/x' }
            @{ Case = '@odata.id'; Name = '@odata.id'; Value = 'https://graph.microsoft.com/beta/deviceManagement/x' }
            @{ Case = '@odata.context'; Name = '@odata.context'; Value = 'https://graph.microsoft.com/beta/$metadata#deviceManagement/x' }
            @{ Case = 'a plain property'; Name = 'url'; Value = 'https://graph.microsoft.com/beta/x' }
        ) {
            $body = [PSCustomObject]@{ nested = [PSCustomObject]@{ $Name = $Value } }
            $table = @{ nested = @{ $Name = $Value } }

            Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.us' | Should -Be 0
            Convert-HydrationODataBindHost -InputObject $table -GraphBaseUri 'https://graph.microsoft.us' | Should -Be 0

            $body.nested.$Name | Should -BeExactly $Value
            $table.nested[$Name] | Should -BeExactly $Value
        }

        It 'Should leave non-string bind values alone' {
            $body = [PSCustomObject]@{ 'definition@odata.bind' = 42; 'other@odata.bind' = $null }

            Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.us' | Should -Be 0

            $body.'definition@odata.bind' | Should -Be 42
            $body.'other@odata.bind' | Should -BeNullOrEmpty
        }
    }

    Context 'Host matching' {
        It 'Should match the commercial host case-insensitively' {
            $body = [PSCustomObject]@{ 'definition@odata.bind' = "HTTPS://Graph.Microsoft.COM$script:DefinitionPath" }

            Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://microsoftgraph.chinacloudapi.cn' | Should -Be 1

            $body.'definition@odata.bind' | Should -BeExactly "https://microsoftgraph.chinacloudapi.cn$script:DefinitionPath"
        }

        It 'Should rewrite a bind that is exactly the commercial host' {
            $body = @{ 'definition@odata.bind' = 'https://graph.microsoft.com' }

            Convert-HydrationODataBindHost -InputObject $body -GraphBaseUri 'https://graph.microsoft.us' | Should -Be 1

            $body['definition@odata.bind'] | Should -BeExactly 'https://graph.microsoft.us'
        }
    }

    Context 'Empty input' {
        It 'Should return 0 for <Case>' -ForEach @(
            @{ Case = 'null'; Value = $null }
            @{ Case = 'an empty array'; Value = @() }
            @{ Case = 'an empty hashtable'; Value = @{} }
            @{ Case = 'an empty object'; Value = [PSCustomObject]@{} }
            @{ Case = 'a string'; Value = 'https://graph.microsoft.com/beta/x' }
        ) {
            Convert-HydrationODataBindHost -InputObject $Value -GraphBaseUri 'https://graph.microsoft.us' | Should -Be 0
        }
    }
}
