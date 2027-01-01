#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-WinGetRemediationFingerprint.ps1

    function New-WinGetRemediationScriptContent {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the real function signature.')]
        param($PackageIdentifiers, $Scope, $ScriptType)
    }
}

Describe 'Get-WinGetRemediationFingerprint' {
    BeforeEach {
        $script:ScriptBody = "line one`nline two"
        Mock New-WinGetRemediationScriptContent { "$Scope $ScriptType $PackageIdentifiers`n$script:ScriptBody" }
        $script:Baseline = Get-WinGetRemediationFingerprint -PackageIdentifiers 'Contoso.App' -Scope system
    }

    It 'Should produce a stable 16-character fingerprint' {
        $script:Baseline | Should -Match '^[0-9A-F]{16}$'
        Get-WinGetRemediationFingerprint -PackageIdentifiers 'Contoso.App' -Scope system | Should -Be $script:Baseline
    }

    It 'Should change when the packages change' {
        Get-WinGetRemediationFingerprint -PackageIdentifiers 'Contoso.Other' -Scope system | Should -Not -Be $script:Baseline
    }

    It 'Should change when the script changes for the same packages' {
        $script:ScriptBody = "line one`nline three"

        Get-WinGetRemediationFingerprint -PackageIdentifiers 'Contoso.App' -Scope system | Should -Not -Be $script:Baseline
    }

    It 'Should not depend on line endings' {
        $script:ScriptBody = "line one`r`nline two"

        Get-WinGetRemediationFingerprint -PackageIdentifiers 'Contoso.App' -Scope system | Should -Be $script:Baseline
    }

    It 'Should use PowerShell 7.0 compatible SHA256 APIs' {
        $source = Get-Content -Path "$PSScriptRoot/../../Private/WinGet/Get-WinGetRemediationFingerprint.ps1" -Raw

        $source | Should -Match 'ComputeHash'
        $source | Should -Not -Match 'HashData'
    }
}
