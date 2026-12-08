#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
}

Describe 'Get-IntuneWin32UploadPolicy' {
    It 'Should return exactly the 5 shared upload policy keys and values' {
        $policy = Get-IntuneWin32UploadPolicy

        @($policy.Keys) | Should -Be @(
            'terminalStateSuffixes'
            'sameUrlAuthRetries'
            'sameUrlAuthRetryDelayMs'
            'contentAttempts'
            'renewalRefusedMessage'
        )
        $policy.terminalStateSuffixes | Should -Be @('Failed', 'TimedOut')
        $policy.sameUrlAuthRetries | Should -Be 1
        $policy.sameUrlAuthRetryDelayMs | Should -Be 2000
        $policy.contentAttempts | Should -Be 3
        $policy.renewalRefusedMessage | Should -BeExactly 'SAS renewal can not be started'
    }
}
