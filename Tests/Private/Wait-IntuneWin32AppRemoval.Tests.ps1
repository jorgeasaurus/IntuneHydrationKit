#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-ExistingWinGetApps.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
    . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32AppRemoval.ps1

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
        Mock Start-Sleep {}
        Mock Invoke-HydrationGraphRequest {
            $answer = $script:fake.GetAnswers[[Math]::Min($script:fake.Gets, $script:fake.GetAnswers.Count - 1)]
            $script:fake.Gets++
            switch ($answer) {
                'gone' { throw (New-GraphError -Status 404 -Code 'NotFound') }
                'resourceNotFound' { throw (New-GraphError -Status 400 -Code 'ResourceNotFound') }
                'forbidden' { throw (New-GraphError -Status 403 -Code 'Forbidden') }
                default { return [pscustomobject]@{ id = 'app-1' } }
            }
        } -ParameterFilter { $Method -eq 'GET' -and $Uri -eq 'beta/deviceAppManagement/mobileApps/app-1' }
        Mock Get-ExistingWinGetApps {
            $script:fake.Lists++
            $ids = if ($script:fake.Lists -le $script:fake.ListedPolls) { @('app-0', 'app-1') } else { @('app-0') }
            [pscustomobject]@{ Items = @($ids | ForEach-Object { [pscustomobject]@{ Id = $_ } }); Lookup = @{} }
        }
    }
}

Describe 'Wait-IntuneWin32AppRemoval' {
    It 'Should return true when GET answers 404 and the app list lacks the id' {
        Initialize-FakeTenant -GetAnswers 'gone'

        Wait-IntuneWin32AppRemoval -AppId 'app-1' | Should -BeTrue

        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Milliseconds -eq 2000 }
        Should -Invoke Get-ExistingWinGetApps -Exactly 1 -ParameterFilter { $KnownTemplateNames.Count -eq 0 }
    }

    It 'Should treat a 400 ResourceNotFound as not found' {
        Initialize-FakeTenant -GetAnswers 'resourceNotFound'

        Wait-IntuneWin32AppRemoval -AppId 'app-1' | Should -BeTrue
    }

    It 'Should keep waiting while GET still finds the app or the list still shows it' {
        Initialize-FakeTenant -GetAnswers 'present', 'gone' -ListedPolls 1

        Wait-IntuneWin32AppRemoval -AppId 'app-1' | Should -BeTrue

        $script:fake.Gets | Should -Be 3
        $script:fake.Lists | Should -Be 2
        Should -Invoke Start-Sleep -Exactly 3
    }

    It 'Should return false after the last delay and sleep the policy delays' {
        Initialize-FakeTenant -GetAnswers 'present'
        $script:slept = [System.Collections.Generic.List[int]]::new()
        Mock Start-Sleep { $script:slept.Add($Milliseconds) }

        Wait-IntuneWin32AppRemoval -AppId 'app-1' | Should -BeFalse

        @($script:slept) | Should -Be @((Get-IntuneWin32UploadPolicy).appRemovalWaitDelaysMs)
        $script:fake.Gets | Should -Be 5
    }

    It 'Should rethrow another GET error' {
        Initialize-FakeTenant -GetAnswers 'forbidden'

        { Wait-IntuneWin32AppRemoval -AppId 'app-1' } | Should -Throw '*403*'
        Should -Invoke Get-ExistingWinGetApps -Exactly 0
    }
}
