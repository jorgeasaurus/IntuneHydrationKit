#Requires -Modules Pester

BeforeAll {
    Import-Module Microsoft.Graph.Authentication
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1

    function New-TestHttpException {
        param([int]$Status)
        return [System.Net.Http.HttpRequestException]::new("HTTP $Status", $null, [System.Net.HttpStatusCode]$Status)
    }
}

Describe 'Invoke-HydrationGraphPost' {
    BeforeEach {
        $script:originalMaxRetry = (Get-MgRequestContext).MaxRetry
        $null = Set-MgRequestContext -MaxRetry 4
        $script:calls = 0
        Mock Start-Sleep {}
    }

    AfterEach {
        $null = Set-MgRequestContext -MaxRetry $script:originalMaxRetry
    }

    It 'Should turn off the SDK resend during the call and restore it afterwards' {
        Mock Invoke-MgGraphRequest { $script:maxRetryDuringCall = (Get-MgRequestContext).MaxRetry; @{ id = 'x' } }

        (Invoke-HydrationGraphPost -Uri 'beta/groups' -Body @{ a = 1 }).id | Should -Be 'x'

        $script:maxRetryDuringCall | Should -Be 0
        (Get-MgRequestContext).MaxRetry | Should -Be 4
    }

    It 'Should send the POST once and restore the setting after HTTP <Status>' -ForEach @(@{ Status = 500 }, @{ Status = 503 }, @{ Status = 504 }) {
        $exception = New-TestHttpException -Status $Status
        Mock Invoke-MgGraphRequest { $script:calls++; throw $exception }

        { Invoke-HydrationGraphPost -Uri 'beta/groups' -Body @{} } | Should -Throw

        $script:calls | Should -Be 1
        (Get-MgRequestContext).MaxRetry | Should -Be 4
    }

    It 'Should leave the SDK resend on with -AllowResend' {
        Mock Invoke-MgGraphRequest { $script:maxRetryDuringCall = (Get-MgRequestContext).MaxRetry; @{ id = 'x' } }

        $null = Invoke-HydrationGraphPost -Uri 'beta/$batch' -Body @{} -AllowResend

        $script:maxRetryDuringCall | Should -Be 4
        (Get-MgRequestContext).MaxRetry | Should -Be 4
    }

    It 'Should retry a throttled POST' {
        $exception = New-TestHttpException -Status 429
        Mock Invoke-MgGraphRequest { $script:calls++; if ($script:calls -lt 3) { throw $exception }; @{ id = 'x' } }

        (Invoke-HydrationGraphPost -Uri 'beta/groups' -Body @{}).id | Should -Be 'x'

        $script:calls | Should -Be 3
    }

    It 'Should retry a throttled POST when the Graph error is wrapped in another exception' {
        $record = [System.Management.Automation.ErrorRecord]::new((New-TestHttpException -Status 429), 'Throttled', 'LimitsExceeded', $null)
        $wrapper = [System.Exception]::new('Wrapped Graph error')
        $wrapper | Add-Member -NotePropertyName ErrorRecord -NotePropertyValue $record
        Mock Invoke-MgGraphRequest { $script:calls++; if ($script:calls -lt 2) { throw $wrapper }; @{ id = 'x' } }

        (Invoke-HydrationGraphPost -Uri 'beta/groups' -Body @{}).id | Should -Be 'x'

        $script:calls | Should -Be 2
    }

    It 'Should leave throttling to the caller with -MaxThrottleRetries 0' {
        $exception = New-TestHttpException -Status 429
        Mock Invoke-MgGraphRequest { $script:calls++; throw $exception }

        { Invoke-HydrationGraphPost -Uri 'beta/$batch' -Body @{} -MaxThrottleRetries 0 } | Should -Throw

        $script:calls | Should -Be 1
    }
}
