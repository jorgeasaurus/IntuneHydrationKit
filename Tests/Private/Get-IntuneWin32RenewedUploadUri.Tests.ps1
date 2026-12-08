#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
    . $PSScriptRoot/../../Public/Logging/Write-HydrationLog.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32ContentState.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32RenewedUploadUri.ps1

    $script:ContentFileUri = 'beta/deviceAppManagement/mobileApps/app-1/microsoft.graph.win32LobApp/contentVersions/version-1/files'
    $script:RejectedUri = 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=OLD'

    # Fake content file. Each renewUpload POST queues the states the next GETs read; the last read stays.
    function Initialize-FakeContentFile {
        param([object[][]]$RenewalReads)

        $script:currentFile = @{ uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = $script:RejectedUri }
        $script:pendingReads = [System.Collections.Generic.Queue[hashtable]]::new()
        $script:renewalReads = [System.Collections.Generic.Queue[object[]]]::new()
        foreach ($reads in $RenewalReads) { $script:renewalReads.Enqueue($reads) }

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                foreach ($read in $script:renewalReads.Dequeue()) {
                    $state, $uri = "$read" -split '\|', 2
                    $script:pendingReads.Enqueue(@{ uploadState = $state; azureStorageUri = $(if ($uri) { $uri } else { $script:currentFile.azureStorageUri }) })
                }
                return @{}
            }

            if ($script:pendingReads.Count -gt 0) {
                $script:currentFile = $script:pendingReads.Dequeue()
            }
            return [pscustomobject]$script:currentFile
        }
    }

    function Invoke-Renewal {
        Get-IntuneWin32RenewedUploadUri -AppId 'app-1' -ContentVersionId 'version-1' -ContentFileId 'file-1' -ContentFileUri $script:ContentFileUri -RejectedUploadUri $script:RejectedUri -TimeoutSeconds 4
    }
}

Describe 'Get-IntuneWin32RenewedUploadUri' {
    BeforeEach {
        Mock Start-Sleep {}
        Mock Write-HydrationLog {}
    }

    It 'Should retry renewUpload after azureStorageUriRenewalFailed and return the renewed URI' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalSuccess|https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW')
        )

        $result = Invoke-Renewal

        $result | Should -BeExactly 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2 -ParameterFilter { $Method -eq 'POST' -and $Uri -eq "$script:ContentFileUri/file-1/renewUpload" }
        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Milliseconds -eq 2000 }
        Should -Invoke Write-HydrationLog -Exactly 1 -ParameterFilter { $Level -eq 'Warning' -and $Message -match 'attempt=1/3 state=azureStorageUriRenewalFailed stateChanged=True$' }
    }

    It 'Should ignore a stale azureStorageUriRenewalFailed read after the second POST' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalFailed', 'azureStorageUriRenewalPending', 'azureStorageUriRenewalSuccess|https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW')
        )

        $result = Invoke-Renewal

        $result | Should -BeExactly 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should count a renewed URI equal to the rejected URI as a failed attempt' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', "azureStorageUriRenewalSuccess|$script:RejectedUri")
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalSuccess|https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW')
        )

        $result = Invoke-Renewal

        $result | Should -BeExactly 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 2 -ParameterFilter { $Method -eq 'POST' }
        Should -Invoke Write-HydrationLog -Exactly 1 -ParameterFilter { $Message -match 'reason=unchangedUri' }
    }

    It 'Should fail after 3 renewal attempts and name the state and counts' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
        )

        $thrown = $null
        try { Invoke-Renewal } catch { $thrown = $_ }

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalExhausted*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalFailed'
        $thrown.Exception.Message | Should -Match "'azureStorageUriRenewalFailed'"
        $thrown.Exception.Message | Should -Match '3 of 3 renewal attempts'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 3 -ParameterFilter { $Method -eq 'POST' }
        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Milliseconds -eq 2000 }
        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Milliseconds -eq 4000 }
    }

    It 'Should count an attempt whose state never changes from the earlier failure and log stateChanged=False' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalFailed')
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalSuccess|https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW')
        )

        $result = Invoke-Renewal

        $result | Should -BeExactly 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 3 -ParameterFilter { $Method -eq 'POST' }
        Should -Invoke Write-HydrationLog -Exactly 1 -ParameterFilter { $Message -match 'attempt=2/3 state=azureStorageUriRenewalFailed stateChanged=False$' }
        Should -Invoke Start-Sleep -Exactly 6 -ParameterFilter { $Milliseconds -eq 2000 }
    }

    It 'Should not retry azureStorageUriRenewalTimedOut' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending', 'azureStorageUriRenewalTimedOut')
        )

        $thrown = $null
        try { Invoke-Renewal } catch { $thrown = $_ }

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentTerminalState*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalTimedOut'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should not retry a wait timeout' {
        Initialize-FakeContentFile -RenewalReads @(
            , @('azureStorageUriRenewalPending')
        )

        { Invoke-Renewal } | Should -Throw "*Timed out waiting for upload state 'azureStorageUriRenewalSuccess'*"
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }
}
