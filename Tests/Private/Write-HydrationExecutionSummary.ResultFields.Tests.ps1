#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    function New-ReportResult {
        param([switch]$WithResultFields)

        $result = [pscustomobject]@{
            Name      = '[IHD] Block all agent users from accessing resources'
            Action    = 'Failed'
            Status    = '1267: Cannot create or update Conditional Access policies that target agents.'
            Timestamp = '2026-12-07 08:58:01'
            Type      = 'ConditionalAccessPolicy'
        }
        if ($WithResultFields) {
            $result | Add-Member -NotePropertyName 'HttpStatus' -NotePropertyValue 400
            $result | Add-Member -NotePropertyName 'ErrorCode' -NotePropertyValue 'BadRequest'
            $result | Add-Member -NotePropertyName 'TemplatePath' -NotePropertyValue 'ConditionalAccess/Block all agent users from accessing resources.json'
            $result | Add-Member -NotePropertyName 'ImportKey' -NotePropertyValue 'conditionalAccess'
            $result | Add-Member -NotePropertyName 'Attempts' -NotePropertyValue 2
        }
        return $result
    }

    function Invoke-SummaryWriter {
        param([string]$OutputPath, [object[]]$Results)

        $settings = @{
            tenant         = @{ tenantId = '00000000-0000-0000-0000-000000000000' }
            authentication = @{ environment = 'Global' }
            reporting      = @{ outputPath = $OutputPath; formats = @('markdown', 'json') }
        }
        InModuleScope IntuneHydrationKit -Parameters @{ Settings = $settings; Results = $Results } {
            Write-HydrationExecutionSummary -Settings $Settings -Results $Results -StartTime ([datetime]'2026-12-07T08:55:00') -WhatIfEnabled $false
        }
    }
}

Describe 'Write-HydrationExecutionSummary result fields' {
    BeforeAll {
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Write-Information {} -ModuleName IntuneHydrationKit
        Mock Get-Date { [datetime]'2026-12-07T09:00:00' } -ModuleName IntuneHydrationKit

        $script:WithFields = Join-Path $TestDrive 'with-fields'
        $script:WithoutFields = Join-Path $TestDrive 'without-fields'
        $null = Invoke-SummaryWriter -OutputPath $script:WithFields -Results @(New-ReportResult -WithResultFields)
        $null = Invoke-SummaryWriter -OutputPath $script:WithoutFields -Results @(New-ReportResult)
        $script:Report = Get-Content -Path (Join-Path $script:WithFields 'Hydration-Summary.json') -Raw | ConvertFrom-Json
    }

    It 'Should write HttpStatus, ErrorCode, TemplatePath, ImportKey and Attempts on each JSON result' {
        $result = @($script:Report.Results)[0]

        $result.HttpStatus | Should -Be 400
        $result.ErrorCode | Should -BeExactly 'BadRequest'
        $result.TemplatePath | Should -BeExactly 'ConditionalAccess/Block all agent users from accessing resources.json'
        $result.ImportKey | Should -BeExactly 'conditionalAccess'
        $result.Attempts | Should -Be 2
        $result.Status | Should -BeExactly '1267: Cannot create or update Conditional Access policies that target agents.'
    }

    It 'Should write the same markdown report with or without the new fields' {
        $withFields = Get-Content -Path (Join-Path $script:WithFields 'Hydration-Summary.md') -Raw
        $withoutFields = Get-Content -Path (Join-Path $script:WithoutFields 'Hydration-Summary.md') -Raw

        $withFields | Should -BeExactly $withoutFields
        $withFields | Should -Not -Match 'BadRequest|Block all agent users from accessing resources\.json'
    }
}
