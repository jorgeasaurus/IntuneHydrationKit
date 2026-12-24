#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Get-Module -Name IntuneHydrationKit -All | Remove-Module -Force -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
    $script:HydrationModule = Get-Module IntuneHydrationKit
}

AfterAll {
    Remove-Module IntuneHydrationKit -Force -ErrorAction SilentlyContinue
}

Describe 'Group lookup OData $filter URL encoding' {
    It 'Get-HydrationGroupLookupUri URL-encodes &, +, #, %, and single quotes in group names' {
        $uri = & $script:HydrationModule {
            Get-HydrationGroupLookupUri -GroupDefinition @{
                displayName          = "[IHD] R&D + C# Team's 100%"
                _OriginalDisplayName = "R&D + C# Team's 100%"
            }
        }

        $uri | Should -Match '^/groups\?\$filter=[^&#+]+&\$select=id,displayName,description$'
        $filterParam = ([regex]::Match($uri, '\$filter=([^&]+)')).Groups[1].Value
        $filterParam | Should -Match '%26'
        $filterParam | Should -Match '%2B'
        $filterParam | Should -Match '%23'
        $filterParam | Should -Match '%25'
        [System.Uri]::UnescapeDataString($filterParam) | Should -Be "displayName eq '[IHD] R&D + C# Team''s 100%' or displayName eq 'R&D + C# Team''s 100%'"
    }

    It 'New-IntuneDynamicGroup URL-encodes &, +, and # in its Graph group lookup URI' {
        $script:capturedUri = $null
        Mock Get-GraphPagedResults {
            param($Uri)
            $script:capturedUri = $Uri
            return @(@{ id = 'grp-1'; displayName = '[IHD] R&D + C# Devices'; description = 'Imported by Intune Hydration Kit' })
        } -ModuleName IntuneHydrationKit

        $result = New-IntuneDynamicGroup -DisplayName 'R&D + C# Devices' -MembershipRule '(device.deviceOSType -eq "Windows")'

        $result.Action | Should -Be 'Skipped'
        $script:capturedUri | Should -Not -Match '#'
        $filterParam = ([regex]::Match($script:capturedUri, '\$filter=([^&]+)')).Groups[1].Value
        $filterParam | Should -Match '%26'
        $filterParam | Should -Match '%2B'
        $filterParam | Should -Match '%23'
        [System.Uri]::UnescapeDataString($filterParam) | Should -Be "displayName eq '[IHD] R&D + C# Devices' or displayName eq 'R&D + C# Devices'"
    }

    It 'New-IntuneStaticGroup URL-encodes &, +, and # in its Graph group lookup URI' {
        $script:capturedUri = $null
        Mock Get-GraphPagedResults {
            param($Uri)
            $script:capturedUri = $Uri
            return @(@{ id = 'grp-2'; displayName = '[IHD] R&D + C# Users'; description = 'Imported by Intune Hydration Kit' })
        } -ModuleName IntuneHydrationKit

        $result = New-IntuneStaticGroup -DisplayName 'R&D + C# Users'

        $result.Action | Should -Be 'Skipped'
        $script:capturedUri | Should -Not -Match '#'
        $filterParam = ([regex]::Match($script:capturedUri, '\$filter=([^&]+)')).Groups[1].Value
        $filterParam | Should -Match '%26'
        $filterParam | Should -Match '%2B'
        $filterParam | Should -Match '%23'
        [System.Uri]::UnescapeDataString($filterParam) | Should -Be "displayName eq '[IHD] R&D + C# Users' or displayName eq 'R&D + C# Users'"
    }
}
