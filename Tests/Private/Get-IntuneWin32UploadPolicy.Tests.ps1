#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
}

Describe 'Get-IntuneWin32UploadPolicy' {
    It 'Should return exactly the 6 shared upload policy keys and values' {
        $policy = Get-IntuneWin32UploadPolicy

        @($policy.Keys) | Should -Be @(
            'terminalStateSuffixes'
            'sameUrlAuthRetryDelaysMs'
            'appAttempts'
            'appRemovalWaitDelaysMs'
            'renewalRefusedMessage'
            'contentNotCommittedMessage'
        )
        $policy.terminalStateSuffixes | Should -Be @('Failed', 'TimedOut')
        $policy.sameUrlAuthRetryDelaysMs | Should -Be @(2000, 4000, 8000, 16000, 16000)
        $policy.appAttempts | Should -Be 3
        $policy.appRemovalWaitDelaysMs | Should -Be @(2000, 4000, 8000, 16000, 30000)
        $policy.renewalRefusedMessage | Should -BeExactly 'SAS renewal can not be started'
        $policy.contentNotCommittedMessage | Should -BeExactly 'cannot be updated before the first content version is committed'
    }
}
