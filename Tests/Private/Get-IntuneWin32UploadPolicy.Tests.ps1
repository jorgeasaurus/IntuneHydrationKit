#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
}

Describe 'Get-IntuneWin32UploadPolicy' {
    It 'Should return the shared upload policy values' {
        $policy = Get-IntuneWin32UploadPolicy

        @($policy.Keys) | Should -Be @(
            'terminalStateSuffixes'
            'retryableRenewalState'
            'sameUrlAuthRetries'
            'sameUrlAuthRetryDelayMs'
            'renewalAttempts'
            'renewalBackoffMs'
            'renewalSettleMs'
            'renewalCyclesPerFile'
        )
        $policy.terminalStateSuffixes | Should -Be @('Failed', 'TimedOut')
        $policy.retryableRenewalState | Should -BeExactly 'azureStorageUriRenewalFailed'
        $policy.sameUrlAuthRetries | Should -Be 1
        $policy.sameUrlAuthRetryDelayMs | Should -Be 2000
        $policy.renewalAttempts | Should -Be 3
        $policy.renewalBackoffMs | Should -Be @(2000, 4000)
        $policy.renewalSettleMs | Should -Be 10000
        $policy.renewalCyclesPerFile | Should -Be 2
    }
}
