#Requires -Modules Pester

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    # Loads the web cmdlet assembly that defines HttpResponseException.
    $null = Get-Command -Name Invoke-WebRequest

    function New-GraphError {
        param([int]$Status, [string]$Code)

        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Status.", [System.Net.Http.HttpResponseMessage]::new($Status))
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Microsoft.PowerShell.Commands.InvokeGraphRequest', 'InvalidOperation', $null)
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = "$Code for app-1." } } | ConvertTo-Json -Compress))
        return $record
    }

    # Fake tenant. GetAnswers: what each GET of the app answers, in order ('gone', 'resourceNotFound', 'present',
    # 'forbidden'); the last answer repeats. ListedPolls: how many list reads still show the app.
    function Initialize-FakeTenant {
        param([string[]]$GetAnswers, [int]$ListedPolls = 0)

        $script:fake = @{ GetAnswers = $GetAnswers; Gets = 0; ListedPolls = $ListedPolls; Lists = 0 }
        Mock Start-Sleep {} -ModuleName IntuneHydrationKit
        Mock Invoke-HydrationGraphRequest {
            $answer = $script:fake.GetAnswers[[Math]::Min($script:fake.Gets, $script:fake.GetAnswers.Count - 1)]
            $script:fake.Gets++
            switch ($answer) {
                'gone' { throw (New-GraphError -Status 404 -Code 'NotFound') }
                'resourceNotFound' { throw (New-GraphError -Status 400 -Code 'ResourceNotFound') }
                'badRequest' { throw (New-GraphError -Status 400 -Code 'BadRequest') }
                'forbidden' { throw (New-GraphError -Status 403 -Code 'Forbidden') }
                default { return [pscustomobject]@{ id = 'app-1' } }
            }
        } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri -eq 'beta/deviceAppManagement/mobileApps/app-1' }
        # The app list read by the real Get-ExistingWinGetApps.
        Mock Invoke-HydrationGraphRequest {
            $script:fake.Lists++
            $ids = if ($script:fake.Lists -le $script:fake.ListedPolls) { @('app-0', 'app-1') } else { @('app-0') }
            @{ value = @($ids | ForEach-Object { @{ id = $_; displayName = "App $_"; description = 'Made by hand'; notes = '' } }) }
        } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' -and $Uri.StartsWith('beta/deviceAppManagement/mobileApps?') }
    }

    function Invoke-Wait {
        InModuleScope IntuneHydrationKit { Wait-IntuneWin32AppRemoval -AppId 'app-1' }
    }
}

Describe 'Wait-IntuneWin32AppRemoval' {
    It 'Should return true when GET answers 404 and the app list lacks the id' {
        Initialize-FakeTenant -GetAnswers 'gone'

        Invoke-Wait | Should -BeTrue

        Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Exactly 1 -ParameterFilter { $Milliseconds -eq 2000 }
        $script:fake.Lists | Should -Be 1
    }

    It 'Should treat a 400 ResourceNotFound as not found' {
        Initialize-FakeTenant -GetAnswers 'resourceNotFound'

        Invoke-Wait | Should -BeTrue
    }

    It 'Should keep waiting while GET still finds the app or the list still shows it' {
        Initialize-FakeTenant -GetAnswers 'present', 'gone' -ListedPolls 1

        Invoke-Wait | Should -BeTrue

        $script:fake.Gets | Should -Be 3
        $script:fake.Lists | Should -Be 2
        Should -Invoke Start-Sleep -ModuleName IntuneHydrationKit -Exactly 3
    }

    It 'Should return false after the last delay and sleep the policy delays' {
        Initialize-FakeTenant -GetAnswers 'present'
        $script:slept = [System.Collections.Generic.List[int]]::new()
        Mock Start-Sleep { $script:slept.Add($Milliseconds) } -ModuleName IntuneHydrationKit

        Invoke-Wait | Should -BeFalse

        @($script:slept) | Should -Be @(InModuleScope IntuneHydrationKit { (Get-IntuneWin32UploadPolicy).appRemovalWaitDelaysMs })
        $script:fake.Gets | Should -Be 5
    }

    It 'Should rethrow another GET error' {
        Initialize-FakeTenant -GetAnswers 'forbidden'

        { Invoke-Wait } | Should -Throw '*403*'
        $script:fake.Lists | Should -Be 0
    }

    It 'Should rethrow a non-ResourceNotFound 400 GET error' {
        Initialize-FakeTenant -GetAnswers 'badRequest'

        { Invoke-Wait } | Should -Throw '*400*'
        $script:fake.Lists | Should -Be 0
    }
}
