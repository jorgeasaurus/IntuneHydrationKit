#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32ContentState.ps1
}

Describe 'Wait-IntuneWin32ContentState' {
    BeforeEach {
        Mock Invoke-HydrationGraphRequest {
            [pscustomobject]@{ uploadState = 'commitFileSuccess' }
        }

        Mock Start-Sleep {}
    }

    It 'Should check upload state before sleeping' {
        $result = Wait-IntuneWin32ContentState -AppId 'app-1' -ContentVersionId 'version-1' -FileId 'file-1' -DesiredState 'commitFileSuccess' -PollIntervalSeconds 5 -TimeoutSeconds 10

        $result.uploadState | Should -Be 'commitFileSuccess'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1
        Should -Invoke Start-Sleep -Exactly 0
    }

    It 'Should sleep only between unsuccessful polls' {
        $script:pollCount = 0
        Mock Invoke-HydrationGraphRequest {
            $script:pollCount++
            if ($script:pollCount -eq 1) {
                return [pscustomobject]@{ uploadState = 'azureStorageUriRequestPending' }
            }

            [pscustomobject]@{ uploadState = 'azureStorageUriRequestSuccess' }
        }

        $result = Wait-IntuneWin32ContentState -AppId 'app-1' -ContentVersionId 'version-1' -FileId 'file-1' -DesiredState 'azureStorageUriRequestSuccess' -PollIntervalSeconds 5 -TimeoutSeconds 10

        $result.uploadState | Should -Be 'azureStorageUriRequestSuccess'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2
        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 5 }
    }

    It 'Should cap sleep to the remaining timeout window' {
        Mock Invoke-HydrationGraphRequest {
            [pscustomobject]@{ uploadState = 'azureStorageUriRequestPending' }
        }

        { Wait-IntuneWin32ContentState -AppId 'app-1' -ContentVersionId 'version-1' -FileId 'file-1' -DesiredState 'azureStorageUriRequestSuccess' -PollIntervalSeconds 5 -TimeoutSeconds 2 } |
            Should -Throw "*Timed out waiting for upload state 'azureStorageUriRequestSuccess' for file 'file-1'*"

        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2
        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 2 }
    }

    It 'Should fail fast on <State>' -ForEach @(
        @{ State = 'azureStorageUriRequestFailed' }
        @{ State = 'azureStorageUriRequestTimedOut' }
        @{ State = 'azureStorageUriRenewalFailed' }
        @{ State = 'azureStorageUriRenewalTimedOut' }
        @{ State = 'commitFileFailed' }
        @{ State = 'commitFileTimedOut' }
    ) {
        $script:terminalState = $State
        Mock Invoke-HydrationGraphRequest {
            [pscustomobject]@{ uploadState = $script:terminalState }
        }

        $thrown = $null
        try {
            Wait-IntuneWin32ContentState -AppId 'app-1' -ContentVersionId 'version-1' -FileId 'file-1' -DesiredState 'azureStorageUriRenewalSuccess' -PollIntervalSeconds 5 -TimeoutSeconds 180
        } catch {
            $thrown = $_
        }

        $thrown | Should -Not -BeNullOrEmpty
        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentTerminalState*'
        $thrown.TargetObject | Should -BeExactly $State
        $thrown.Exception.Message | Should -BeExactly "Intune reported Win32 content upload state '$State' for file 'file-1' while waiting for 'azureStorageUriRenewalSuccess'."
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1
        Should -Invoke Start-Sleep -Exactly 0
    }

    It "Should not treat '<State>' as terminal" -ForEach @(
        @{ State = 'azurestorageurirenewalfailed' }
        @{ State = 'azureStorageUriRenewalPending' }
        @{ State = 'commitFilePending' }
    ) {
        $script:pollCount = 0
        $script:firstState = $State
        Mock Invoke-HydrationGraphRequest {
            $script:pollCount++
            if ($script:pollCount -eq 1) {
                return [pscustomobject]@{ uploadState = $script:firstState }
            }

            [pscustomobject]@{ uploadState = 'azureStorageUriRenewalSuccess' }
        }

        $result = Wait-IntuneWin32ContentState -AppId 'app-1' -ContentVersionId 'version-1' -FileId 'file-1' -DesiredState 'azureStorageUriRenewalSuccess' -PollIntervalSeconds 5 -TimeoutSeconds 10

        $result.uploadState | Should -Be 'azureStorageUriRenewalSuccess'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2
    }
}
