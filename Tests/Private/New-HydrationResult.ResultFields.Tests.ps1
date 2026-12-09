#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force
}

Describe 'New-HydrationResult result fields' {
    It 'Should add HttpStatus, ErrorCode, ImportKey and Attempts when given' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Policy' -Action 'Failed' -Status 'Bad' -HttpStatus 400 -ErrorCode 'BadRequest' -ImportKey 'conditionalAccess' -Attempts 2
        }

        $result.Attempts | Should -Be 2

        $result.HttpStatus | Should -Be 400
        $result.ErrorCode | Should -BeExactly 'BadRequest'
        $result.ImportKey | Should -BeExactly 'conditionalAccess'
    }

    It 'Should not add the new fields when they are not given, or given as null' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Policy' -Action 'Created' -Status 'Success' -HttpStatus $null -ErrorCode $null -TemplatePath $null -Attempts 0
        }

        $result.PSObject.Properties.Name | Should -Be @('Name', 'Action', 'Status', 'Timestamp')
    }

    It "Should store a template file under Templates as '<Expected>'" -ForEach @(
        @{ ChildPath = 'ConditionalAccess/Block legacy authentication.json'; Expected = 'ConditionalAccess/Block legacy authentication.json' }
        @{ ChildPath = 'ConditionalAccess\Block legacy authentication.json'; Expected = 'ConditionalAccess/Block legacy authentication.json' }
        @{ ChildPath = 'OpenIntuneBaseline/WINDOWS/IntuneManagement/Settings Catalog/Policy.json'; Expected = 'OpenIntuneBaseline/WINDOWS/IntuneManagement/Settings Catalog/Policy.json' }
    ) {
        $result = InModuleScope IntuneHydrationKit -Parameters @{ ChildPath = $ChildPath } {
            New-HydrationResult -Name 'Policy' -TemplatePath (Join-Path $script:TemplatesPath $ChildPath)
        }

        $result.TemplatePath | Should -BeExactly $Expected
    }

    It 'Should take the template file from Path and leave Path as it is' {
        $result = InModuleScope IntuneHydrationKit {
            $path = Join-Path $script:TemplatesPath 'Compliance/Windows-Compliance.json'
            [pscustomobject]@{
                Result = New-HydrationResult -Name 'Policy' -Path $path
                Path   = $path
            }
        }

        $result.Result.Path | Should -BeExactly $result.Path
        $result.Result.TemplatePath | Should -BeExactly 'Compliance/Windows-Compliance.json'
    }

    It 'Should prefer TemplatePath over Path' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Policy' -Path (Join-Path $script:TemplatesPath 'Filters/A.json') -TemplatePath (Join-Path $script:TemplatesPath 'Filters/B.json')
        }

        $result.TemplatePath | Should -BeExactly 'Filters/B.json'
    }

    It 'Should give no TemplatePath for a file outside Templates' {
        $outside = Join-Path $TestDrive 'Templates/ConditionalAccess/Policy.json'
        $result = InModuleScope IntuneHydrationKit -Parameters @{ Outside = $outside } {
            New-HydrationResult -Name 'Policy' -Path $Outside -TemplatePath $Outside
        }

        $result.Path | Should -BeExactly $outside
        $result.PSObject.Properties.Name | Should -Not -Contain 'TemplatePath'
    }

    It 'Should keep a path that is already relative to Templates, with / separators' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Policy' -TemplatePath 'ConditionalAccess\Block legacy authentication.json'
        }

        $result.TemplatePath | Should -BeExactly 'ConditionalAccess/Block legacy authentication.json'
    }

    It 'Should not take a relative Path as the template file' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Policy' -Path 'ConditionalAccess/Block legacy authentication.json'
        }

        $result.PSObject.Properties.Name | Should -Not -Contain 'TemplatePath'
    }

    It 'Should give no TemplatePath for the Templates folder itself' {
        $result = InModuleScope IntuneHydrationKit {
            New-HydrationResult -Name 'Root' -TemplatePath $script:TemplatesPath
        }

        $result.PSObject.Properties.Name | Should -Not -Contain 'TemplatePath'
    }
}
