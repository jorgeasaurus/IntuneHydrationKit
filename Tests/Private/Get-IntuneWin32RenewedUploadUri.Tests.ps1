#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Get-HydrationGraphEnvironmentInfo.ps1
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
    . $PSScriptRoot/../../Public/Logging/Write-HydrationLog.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32ContentState.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32RenewedUploadUri.ps1

    # Loads the web cmdlet assembly that defines HttpResponseException.
    $null = Get-Command -Name Invoke-WebRequest

    $script:ContentFileUri = 'beta/deviceAppManagement/mobileApps/app-1/microsoft.graph.win32LobApp/contentVersions/version-1/files'
    $script:RejectedUri = 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=OLD'
    $script:NewUri = 'https://fakeacct01.blob.core.windows.net/c/fake.bin?sv=1&sig=NEW'

    # The shape Invoke-MgGraphRequest throws: a generic exception message and the Graph body in ErrorDetails.
    function New-GraphError {
        param([int]$Status, [string]$Message)

        $response = [System.Net.Http.HttpResponseMessage]::new($Status)
        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Status.", $response)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Microsoft.PowerShell.Commands.InvokeGraphRequest', 'InvalidOperation', $null)
        $body = @{ error = @{ code = 'BadRequest'; message = "$Message - Operation ID (for customer support): 00000000-0000-0000-0000-000000000000" } } | ConvertTo-Json -Compress
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($body)
        return $record
    }

    # Fake content file. renewUpload queues the states the next GETs read, or throws RenewError; the last read stays.
    function Initialize-FakeContentFile {
        param([string[]]$RenewalReads, [System.Management.Automation.ErrorRecord]$RenewError)

        $script:currentFile = @{ uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = $script:RejectedUri }
        $script:pendingReads = [System.Collections.Generic.Queue[hashtable]]::new()
        $script:renewalReads = $RenewalReads
        $script:renewError = $RenewError

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                if ($script:renewError) { throw $script:renewError }
                foreach ($read in $script:renewalReads) {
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

    function Get-RenewalError {
        try { Invoke-Renewal } catch { return $_ }
    }
}

Describe 'Get-IntuneWin32RenewedUploadUri' {
    BeforeEach {
        Mock Start-Sleep {}
        Mock Write-HydrationLog {}
    }

    It 'Should return the renewed URI after one renewUpload' {
        Initialize-FakeContentFile -RenewalReads @('azureStorageUriRenewalPending', "azureStorageUriRenewalSuccess|$script:NewUri")

        Invoke-Renewal | Should -BeExactly $script:NewUri
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' -and $Uri -eq "$script:ContentFileUri/file-1/renewUpload" }
    }

    It "Should report renewalRefused when Graph answers 400 'SAS renewal can not be started'" {
        Initialize-FakeContentFile -RenewError (New-GraphError -Status 400 -Message "SAS renewal can not be started until status for SAS request or prior a renewal has transitioned to 'Success'.")

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.TargetObject | Should -BeExactly 'renewalRefused'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should report azureStorageUriRenewalFailed after one renewUpload and not post again' {
        Initialize-FakeContentFile -RenewalReads @('azureStorageUriRenewalPending', 'azureStorageUriRenewalFailed')

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalFailed'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
        Should -Invoke Start-Sleep -Exactly 0 -ParameterFilter { $Milliseconds -gt 0 }
    }

    It 'Should report azureStorageUriRenewalTimedOut as a failed renewal' {
        Initialize-FakeContentFile -RenewalReads @('azureStorageUriRenewalPending', 'azureStorageUriRenewalTimedOut')

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalTimedOut'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should report unchangedUri when the renewed URI equals the rejected URI' {
        Initialize-FakeContentFile -RenewalReads @('azureStorageUriRenewalPending', "azureStorageUriRenewalSuccess|$script:RejectedUri")

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.TargetObject | Should -BeExactly 'unchangedUri'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should pass a wait timeout through' {
        Initialize-FakeContentFile -RenewalReads @('azureStorageUriRenewalPending')

        { Invoke-Renewal } | Should -Throw "*Timed out waiting for upload state 'azureStorageUriRenewalSuccess'*"
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter { $Method -eq 'POST' }
    }

    It 'Should pass another Graph 400 through' {
        Initialize-FakeContentFile -RenewError (New-GraphError -Status 400 -Message 'Some other bad request.')

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -Not -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.ErrorDetails.Message | Should -Match 'Some other bad request'
    }

    It 'Should wait without re-posting renewUpload when 5xx occurs after server already started renewal' {
        $script:renewPosts = 0
        $script:stateReads = [System.Collections.Generic.Queue[hashtable]]::new()
        $script:stateReads.Enqueue(@{ uploadState = 'azureStorageUriRenewalPending'; azureStorageUri = $script:RejectedUri })
        $script:stateReads.Enqueue(@{ uploadState = 'azureStorageUriRenewalSuccess'; azureStorageUri = $script:NewUri })

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                $script:renewPosts++
                throw (New-GraphError -Status 503 -Message 'Service unavailable')
            }
            if ($script:stateReads.Count -gt 0) {
                $script:lastRead = $script:stateReads.Dequeue()
            }
            return [pscustomobject]$script:lastRead
        }

        Invoke-Renewal | Should -BeExactly $script:NewUri
        $script:renewPosts | Should -Be 1
    }

    It 'Should retry renewUpload once when 5xx occurs and uploadState is still azureStorageUriRequestSuccess' {
        $script:renewPosts = 0
        $script:currentState = @{ uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = $script:RejectedUri }

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                $script:renewPosts++
                if ($script:renewPosts -eq 1) {
                    throw (New-GraphError -Status 503 -Message 'Service unavailable')
                }
                $script:currentState = @{ uploadState = 'azureStorageUriRenewalSuccess'; azureStorageUri = $script:NewUri }
                return @{}
            }
            return [pscustomobject]$script:currentState
        }

        Invoke-Renewal | Should -BeExactly $script:NewUri
        $script:renewPosts | Should -Be 2
    }

    It 'Should throw IntuneWin32UploadRenewalFailed when 5xx reveals a terminal renewal state' {
        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                throw (New-GraphError -Status 503 -Message 'Service unavailable')
            }
            return [pscustomobject]@{ uploadState = 'azureStorageUriRenewalFailed'; azureStorageUri = $script:RejectedUri }
        }

        $thrown = Get-RenewalError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32UploadRenewalFailed*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalFailed'
    }

    It 'Should inspect uploadState after a 5xx on the retry attempt too and wait if renewal started' {
        $script:renewPosts = 0
        $script:stateReads = [System.Collections.Generic.Queue[hashtable]]::new()
        $script:stateReads.Enqueue(@{ uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = $script:RejectedUri })
        $script:stateReads.Enqueue(@{ uploadState = 'azureStorageUriRenewalPending'; azureStorageUri = $script:RejectedUri })
        $script:stateReads.Enqueue(@{ uploadState = 'azureStorageUriRenewalSuccess'; azureStorageUri = $script:NewUri })

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/renewUpload') {
                $script:renewPosts++
                throw (New-GraphError -Status 503 -Message 'Service unavailable')
            }
            if ($script:stateReads.Count -gt 0) {
                $script:lastRead = $script:stateReads.Dequeue()
            }
            return [pscustomobject]$script:lastRead
        }

        Invoke-Renewal | Should -BeExactly $script:NewUri
        $script:renewPosts | Should -Be 2
    }
}
