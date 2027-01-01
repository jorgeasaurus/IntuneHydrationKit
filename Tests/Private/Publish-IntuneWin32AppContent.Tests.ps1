#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Public/Logging/Write-HydrationLog.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32RenewedUploadUri.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-UploadUriForLogging.ps1
    . $PSScriptRoot/../../Private/WinGet/Publish-IntuneWin32AppContent.ps1
}

Describe 'Publish-IntuneWin32AppContent' {
    BeforeAll {
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinPackageMetadata.ps1
        . $PSScriptRoot/../../Private/WinGet/Expand-IntuneWinPackageEncryptedContent.ps1
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphPost.ps1
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphCreate.ps1
        . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
        . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
        . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
        . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
        . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
        . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
        . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32ContentState.ps1
        . $PSScriptRoot/../../Private/WinGet/Send-IntuneWinAzureStorageChunkedUpload.ps1
    }

    BeforeEach {
        $script:artifactRoot = Join-Path $PSScriptRoot '../../build/PesterArtifacts/Publish-IntuneWin32AppContent'
        if (Test-Path -Path $script:artifactRoot) {
            Remove-Item -Path $script:artifactRoot -Recurse -Force
        }

        $null = New-Item -Path $script:artifactRoot -ItemType Directory -Force
        'encrypted-content' | Set-Content -Path (Join-Path $script:artifactRoot 'app.bin')

        Mock Get-IntuneWinPackageMetadata {
            [pscustomobject]@{
                FileName             = 'app.bin'
                UnencryptedSize      = 321
                EncryptionKey        = 'enc'
                MacKey               = 'mackey'
                InitializationVector = 'iv'
                Mac                  = 'mac'
                ProfileIdentifier    = 'profile'
                FileDigest           = 'digest'
                FileDigestAlgorithm  = 'SHA256'
            }
        }

        Mock Expand-IntuneWinPackageEncryptedContent {
            Get-Item -Path (Join-Path $script:artifactRoot 'app.bin')
        }

        Mock Wait-IntuneWin32ContentState {
            [pscustomobject]@{
                uploadState     = $DesiredState
                azureStorageUri = 'https://storage.example/upload?sig=123'
            }
        }

        Mock Send-IntuneWinAzureStorageChunkedUpload {
            [pscustomobject]@{ ChunkCount = 3 }
        }

        Mock Invoke-HydrationGraphRequest {
            switch ($Uri) {
                'beta/deviceAppManagement/mobileApps/app-123/microsoft.graph.win32LobApp/contentVersions' {
                    return @{ id = 'content-version-1' }
                }
                'beta/deviceAppManagement/mobileApps/app-123/microsoft.graph.win32LobApp/contentVersions/content-version-1/files' {
                    return @{ id = 'file-1' }
                }
                default {
                    return @{}
                }
            }
        }
    }

    AfterEach {
        if (Test-Path -Path $script:artifactRoot) {
            Remove-Item -Path $script:artifactRoot -Recurse -Force
        }
    }

    It 'Should create, upload, commit, and mark committed content' {
        $result = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot

        $result.ContentVersionId | Should -Be 'content-version-1'
        $result.ContentFileId | Should -Be 'file-1'
        $result.UploadedChunkCount | Should -Be 3

        Should -Invoke Get-IntuneWinPackageMetadata -Exactly 1
        Should -Invoke Expand-IntuneWinPackageEncryptedContent -Exactly 1
        Should -Invoke Wait-IntuneWin32ContentState -Exactly 2
        Should -Invoke Send-IntuneWinAzureStorageChunkedUpload -Exactly 1
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter {
            $Method -eq 'POST' -and $Uri -eq 'beta/deviceAppManagement/mobileApps/app-123/microsoft.graph.win32LobApp/contentVersions/content-version-1/files/file-1/commit'
        }
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter {
            $Method -eq 'PATCH' -and $Uri -eq 'beta/deviceAppManagement/mobileApps/app-123'
        }
    }

    It 'Should pass the rejected upload URI to renewUpload and return the renewed URI' {
        $script:renewedUploadUri = $null
        $script:fileState = @{ uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = 'https://storage.example/upload?sig=123' }
        $fileUri = 'beta/deviceAppManagement/mobileApps/app-123/microsoft.graph.win32LobApp/contentVersions/content-version-1/files/file-1'
        Mock Start-Sleep {}

        Mock Send-IntuneWinAzureStorageChunkedUpload {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub matches the Send-IntuneWinAzureStorageChunkedUpload signature.')]
            param(
                [string]$FilePath,
                [string]$UploadUri,
                [scriptblock]$RenewUploadUri
            )

            $null = $FilePath
            $script:renewedUploadUri = & $RenewUploadUri $UploadUri
            [pscustomobject]@{ ChunkCount = 3 }
        }

        Mock Invoke-HydrationGraphRequest {
            switch -Wildcard ($Uri) {
                '*/contentVersions' { return @{ id = 'content-version-1' } }
                '*/content-version-1/files' { return @{ id = 'file-1' } }
                '*/file-1/renewUpload' {
                    $script:fileState = @{ uploadState = 'azureStorageUriRenewalPending'; azureStorageUri = $null }
                    return @{}
                }
                '*/file-1' { return [pscustomobject]$script:fileState }
                default { return @{} }
            }
        }

        Mock Wait-IntuneWin32ContentState {
            if ($DesiredState -eq 'azureStorageUriRenewalSuccess') {
                return [pscustomobject]@{
                    uploadState     = 'azureStorageUriRenewalSuccess'
                    azureStorageUri = 'https://storage.example/renewed?sig=456'
                }
            }

            [pscustomobject]@{
                uploadState     = $DesiredState
                azureStorageUri = 'https://storage.example/upload?sig=123'
            }
        }

        $null = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot

        $script:renewedUploadUri | Should -Be 'https://storage.example/renewed?sig=456'
        Should -Invoke Invoke-HydrationGraphRequest -Exactly 1 -ParameterFilter {
            $Method -eq 'POST' -and $Uri -eq "$fileUri/renewUpload"
        }
        Should -Invoke Wait-IntuneWin32ContentState -Exactly 1 -ParameterFilter {
            $DesiredState -eq 'azureStorageUriRenewalSuccess'
        }
    }

    It 'Should not fail a successful publish when temporary encrypted content cleanup fails' {
        # Pester 6 no longer falls back to the real command when only filtered mocks exist.
        Mock Remove-Item { & (Get-Command -Name Remove-Item -CommandType Cmdlet) @PesterBoundParameters }
        Mock Remove-Item {
            throw 'locked encrypted content'
        } -ParameterFilter { $Path -eq (Join-Path $script:artifactRoot 'app.bin') }

        $previousErrorActionPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Stop'
            $result = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot
        } finally {
            $ErrorActionPreference = $previousErrorActionPreference
        }

        $result.ContentVersionId | Should -Be 'content-version-1'
        $result.ContentFileId | Should -Be 'file-1'
        $result.UploadedChunkCount | Should -Be 3
    }

    It 'Should wait without re-posting commit when 5xx occurs after server already entered commitFilePending' {
        $script:commitPosts = 0
        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/contentVersions') { return @{ id = 'content-version-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/files') { return @{ id = 'file-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/commit') {
                $script:commitPosts++
                $ex = [System.Exception]::new('Service unavailable')
                $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                throw [System.Management.Automation.ErrorRecord]::new($ex, 'ServerError', 'InvalidOperation', $null)
            }
            if ($Method -eq 'GET' -and $Uri -like '*/files/file-1') {
                return [pscustomobject]@{ uploadState = 'commitFilePending' }
            }
            return @{}
        }

        $result = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot

        $result.ContentFileId | Should -Be 'file-1'
        $script:commitPosts | Should -Be 1
    }

    It 'Should retry commit once when 5xx occurs and uploadState is still azureStorageUriRequestSuccess' {
        $script:commitPosts = 0
        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/contentVersions') { return @{ id = 'content-version-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/files') { return @{ id = 'file-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/commit') {
                $script:commitPosts++
                if ($script:commitPosts -eq 1) {
                    $ex = [System.Exception]::new('Service unavailable')
                    $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                    throw [System.Management.Automation.ErrorRecord]::new($ex, 'ServerError', 'InvalidOperation', $null)
                }
                return @{}
            }
            if ($Method -eq 'GET' -and $Uri -like '*/files/file-1') {
                return [pscustomobject]@{ uploadState = 'azureStorageUriRequestSuccess' }
            }
            return @{}
        }

        $result = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot

        $result.ContentFileId | Should -Be 'file-1'
        $script:commitPosts | Should -Be 2
    }

    It 'Should inspect uploadState after a 5xx on the retry commit attempt and succeed when server entered commitFilePending' {
        $script:commitPosts = 0
        $script:commitReads = [System.Collections.Generic.Queue[string]]::new()
        $script:commitReads.Enqueue('azureStorageUriRequestSuccess')
        $script:commitReads.Enqueue('commitFilePending')

        Mock Invoke-HydrationGraphRequest {
            if ($Method -eq 'POST' -and $Uri -like '*/contentVersions') { return @{ id = 'content-version-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/files') { return @{ id = 'file-1' } }
            if ($Method -eq 'POST' -and $Uri -like '*/commit') {
                $script:commitPosts++
                $ex = [System.Exception]::new('Service unavailable')
                $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                throw [System.Management.Automation.ErrorRecord]::new($ex, 'ServerError', 'InvalidOperation', $null)
            }
            if ($Method -eq 'GET' -and $Uri -like '*/files/file-1') {
                return [pscustomobject]@{ uploadState = $script:commitReads.Dequeue() }
            }
            return @{}
        }

        $result = Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot

        $result.ContentFileId | Should -Be 'file-1'
        $script:commitPosts | Should -Be 2
    }
}

Describe 'Publish-IntuneWin32AppContent single content version' {
    BeforeAll {
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinPackageMetadata.ps1
        . $PSScriptRoot/../../Private/WinGet/Expand-IntuneWinPackageEncryptedContent.ps1
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
        . $PSScriptRoot/../../Private/Graph/Resolve-GraphErrorRecord.ps1
        . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphErrorMessage.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphErrorDetail.ps1
        . $PSScriptRoot/../../Private/WinGet/Wait-IntuneWin32ContentState.ps1
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinAzureStorageFailure.ps1
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinUploadUriDiagnostic.ps1
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinUploadChunkLength.ps1
        . $PSScriptRoot/../../Private/WinGet/Invoke-IntuneWinAzureStorageBlockUpload.ps1
        . $PSScriptRoot/../../Private/WinGet/Send-IntuneWinAzureStorageChunkedUpload.ps1

        # Loads the web cmdlet assembly that defines HttpResponseException.
        $null = Get-Command -Name Invoke-WebRequest

        $script:VersionsUri = 'beta/deviceAppManagement/mobileApps/app-123/microsoft.graph.win32LobApp/contentVersions'
        $script:ContentNotCommittedText = 'The mobile app content cannot be updated before the first content version is committed.'

        function New-AzureAuthError {
            $response = [System.Net.Http.HttpResponseMessage]::new(403)
            $response.Headers.Add('x-ms-error-code', 'AuthenticationFailed')
            $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 403.', $response)
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('<?xml version="1.0"?><Error><Code>AuthenticationFailed</Code><AuthenticationErrorDetail>Signature did not match.</AuthenticationErrorDetail></Error>')
            return $record
        }

        function New-GraphBadRequest {
            param([string]$Message)

            $response = [System.Net.Http.HttpResponseMessage]::new(400)
            $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: BadRequest (Bad Request).', $response)
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Microsoft.PowerShell.Commands.InvokeGraphRequest', 'InvalidOperation', $null)
            $body = @{ error = @{ code = 'BadRequest'; message = "$Message - Operation ID (for customer support): 00000000-0000-0000-0000-000000000000" } } | ConvertTo-Json -Compress
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($body)
            return $record
        }

        # Fake tenant. The first content version follows one scripted outcome:
        #   refused             Azure Storage rejects the URL and renewUpload answers 400.
        #   renewalFailed       Azure Storage rejects the URL and the renewal ends in azureStorageUriRenewalFailed.
        #   unchangedUri        Azure Storage rejects the URL and the renewal returns the same URL.
        #   renewedRejected     Azure Storage rejects the URL and the renewed URL too.
        #   requestTimeout      The file never reaches azureStorageUriRequestSuccess.
        #   notCommitted        POST contentVersions answers the content-not-committed 400.
        #   otherBadRequest     POST contentVersions answers another 400.
        #   commitFile*         The commit is accepted and the file ends in that state.
        # Later content versions get an upload URL that Azure Storage accepts.
        function Initialize-FakeTenant {
            param([string]$Outcome, [switch]$CommitAnswers503)

            $script:outcome = $Outcome
            $script:commitAnswers503 = [bool]$CommitAnswers503
            $script:files = @{}
            $script:versionCount = 0
            $script:graphCalls = [System.Collections.Generic.List[string]]::new()
            $script:logged = [System.Collections.Generic.List[string]]::new()

            Mock Invoke-HydrationGraphRequest {
                $script:graphCalls.Add("$Method $Uri")
                $versionsUri = $script:VersionsUri
                if ($Method -eq 'POST' -and $Uri -eq $versionsUri) {
                    if ($script:outcome -eq 'notCommitted') { throw (New-GraphBadRequest -Message $script:ContentNotCommittedText) }
                    if ($script:outcome -eq 'otherBadRequest') { throw (New-GraphBadRequest -Message 'The app is not valid.') }
                    $script:versionCount++
                    return @{ id = "content-$($script:versionCount)" }
                }
                if ($Method -eq 'PATCH') {
                    return @{}
                }
                if ($Method -ne 'DELETE' -and $Uri -match '/contentVersions/content-(?<n>\d+)/files(?:/file-\d+(?<action>/renewUpload|/commit)?)?$') {
                    $n = [int]$Matches['n']
                    $outcome = if ($n -eq 1) { $script:outcome } else { 'ok' }
                    $action = $Matches['action']
                    if ($Method -eq 'POST' -and -not $Uri.Contains('/file-')) {
                        $sig = if ($outcome -eq 'ok' -or $outcome -like 'commitFile*') { "GOODSIG$n" } else { "BADSIG$n" }
                        $state = if ($outcome -eq 'requestTimeout') { 'azureStorageUriRequestPending' } else { 'azureStorageUriRequestSuccess' }
                        $script:files[$n] = @{ uploadState = $state; azureStorageUri = "https://fakeacct01.blob.core.windows.net/c/v$n.bin?sv=1&sr=b&sig=$sig" }
                        return @{ id = "file-$n" }
                    }
                    if ($action -eq '/renewUpload') {
                        switch ($outcome) {
                            'refused' { throw (New-GraphBadRequest -Message "SAS renewal can not be started until status for SAS request or prior a renewal has transitioned to 'Success'.") }
                            'renewalFailed' { $script:files[$n].uploadState = 'azureStorageUriRenewalFailed' }
                            'unchangedUri' { $script:files[$n].uploadState = 'azureStorageUriRenewalSuccess' }
                            'renewedRejected' {
                                $script:files[$n].uploadState = 'azureStorageUriRenewalSuccess'
                                $script:files[$n].azureStorageUri = "https://fakeacct01.blob.core.windows.net/c/v$n.bin?sv=2&sr=b&sig=BADSIGRENEWED$n"
                            }
                        }
                        return @{}
                    }
                    if ($action -eq '/commit') {
                        $script:files[$n].uploadState = if ($outcome -like 'commitFile*') { $outcome } else { 'commitFileSuccess' }
                        if ($script:commitAnswers503) {
                            $ex = [System.Exception]::new('Service unavailable')
                            $ex | Add-Member -NotePropertyName 'ResponseStatusCode' -NotePropertyValue 503 -Force
                            throw [System.Management.Automation.ErrorRecord]::new($ex, 'ServerError', 'InvalidOperation', $null)
                        }
                        return @{}
                    }
                    return [pscustomobject]$script:files[$n]
                }
                throw "The fake tenant does not handle $Method $Uri."
            }

            Mock Invoke-IntuneWinAzureStorageBlockUpload {
                if ($Uri -match 'BADSIG') { throw (New-AzureAuthError) }
                return @{ StatusCode = 201 }
            }
            Mock Invoke-RestMethod { return @{} }
            Mock Write-HydrationLog { $script:logged.Add($Message) }
        }

        function Get-PublishError {
            try {
                Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot -TimeoutSeconds 4
            } catch {
                return $_
            }
            throw 'Publish-IntuneWin32AppContent did not throw.'
        }
    }

    BeforeEach {
        $script:artifactRoot = Join-Path $PSScriptRoot '../../build/PesterArtifacts/Publish-IntuneWin32AppContent-Single'
        $null = New-Item -Path $script:artifactRoot -ItemType Directory -Force
        'encrypted-content' | Set-Content -Path (Join-Path $script:artifactRoot 'app.bin')

        Mock Get-IntuneWinPackageMetadata {
            [pscustomobject]@{ FileName = 'app.bin'; UnencryptedSize = 321; EncryptionKey = 'enc'; MacKey = 'mackey'; InitializationVector = 'iv'; Mac = 'mac'; ProfileIdentifier = 'profile'; FileDigest = 'digest'; FileDigestAlgorithm = 'SHA256' }
        }
        Mock Expand-IntuneWinPackageEncryptedContent { Get-Item -Path (Join-Path $script:artifactRoot 'app.bin') }
        Mock Start-Sleep {}
    }

    AfterEach {
        if (Test-Path -Path $script:artifactRoot) {
            Remove-Item -Path $script:artifactRoot -Recurse -Force
        }
    }

    It 'Should post one content version and throw IntuneWin32ContentAttemptFailed with reason <Reason>' -ForEach @(
        @{ Outcome = 'refused'; Reason = 'renewalRefused' }
        @{ Outcome = 'renewalFailed'; Reason = 'azureStorageUriRenewalFailed' }
        @{ Outcome = 'unchangedUri'; Reason = 'unchangedUri' }
        @{ Outcome = 'renewedRejected'; Reason = 'renewedUrlRejected' }
    ) {
        Initialize-FakeTenant -Outcome $Outcome

        $thrown = Get-PublishError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptFailed*'
        $thrown.TargetObject | Should -BeExactly $Reason
        [int]$thrown.Exception.Response.StatusCode | Should -Be 403
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }) | Should -HaveCount 1
        @($script:graphCalls | Where-Object { $_ -like 'POST */renewUpload' }) | Should -HaveCount 1
        @($script:graphCalls | Where-Object { $_ -like 'POST */commit' -or $_ -like 'PATCH *' }) | Should -HaveCount 0

        $allText = ($script:logged -join "`n") + "`n" + ($thrown | Out-String) + "`n" + $thrown.Exception.Message
        $allText | Should -Not -Match 'BADSIG|sig='
    }

    It 'Should throw IntuneWin32ContentAttemptFailed when Intune ends the commit with <State> (commit answers 503: <Answers503>)' -ForEach @(
        @{ State = 'commitFileFailed'; Answers503 = $false }
        @{ State = 'commitFileTimedOut'; Answers503 = $false }
        @{ State = 'commitFileFailed'; Answers503 = $true }
        @{ State = 'commitFileTimedOut'; Answers503 = $true }
    ) {
        Initialize-FakeTenant -Outcome $State -CommitAnswers503:$Answers503

        $thrown = Get-PublishError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptFailed*'
        $thrown.TargetObject | Should -BeExactly $State
        $thrown.Exception.Message | Should -BeLike "*upload state '$State'*"
        @($script:graphCalls | Where-Object { $_ -like 'POST */commit' }) | Should -HaveCount 1
        @($script:graphCalls | Where-Object { $_ -like 'PATCH *' }) | Should -HaveCount 0
    }

    It 'Should pass a commit wait timeout through' {
        Initialize-FakeTenant -Outcome 'commitFilePending'

        $thrown = Get-PublishError

        $thrown.Exception.Message | Should -BeLike "*Timed out waiting for upload state 'commitFileSuccess'*"
        $thrown.FullyQualifiedErrorId | Should -Not -BeLike 'IntuneWin32ContentAttempt*'
    }

    It 'Should classify the content-not-committed 400 and post contentVersions once' {
        Initialize-FakeTenant -Outcome 'notCommitted'

        $thrown = Get-PublishError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptFailed*'
        $thrown.TargetObject | Should -BeExactly 'contentNotCommitted'
        [int]$thrown.Exception.Response.StatusCode | Should -Be 400
        $thrown.Exception.Message | Should -BeLike "*$script:ContentNotCommittedText*"
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }) | Should -HaveCount 1
        $script:graphCalls | Should -HaveCount 1
    }

    It 'Should never send DELETE for a content version' {
        foreach ($outcome in 'refused', 'renewalFailed', 'unchangedUri', 'renewedRejected', 'notCommitted', 'requestTimeout') {
            Initialize-FakeTenant -Outcome $outcome
            $null = Get-PublishError
            @($script:graphCalls | Where-Object { $_ -like 'DELETE *' }) | Should -HaveCount 0 -Because "outcome $outcome"
        }
    }

    It 'Should pass another Graph 400 on contentVersions through' {
        Initialize-FakeTenant -Outcome 'otherBadRequest'

        $thrown = Get-PublishError

        $thrown.FullyQualifiedErrorId | Should -Not -BeLike 'IntuneWin32ContentAttempt*'
        $thrown.ErrorDetails.Message | Should -BeLike '*The app is not valid.*'
        $script:graphCalls | Should -HaveCount 1
    }

    It 'Should pass a wait timeout through' {
        Initialize-FakeTenant -Outcome 'requestTimeout'

        $thrown = Get-PublishError

        $thrown.Exception.Message | Should -BeLike "*Timed out waiting for upload state 'azureStorageUriRequestSuccess'*"
        $thrown.FullyQualifiedErrorId | Should -Not -BeLike 'IntuneWin32ContentAttempt*'
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }) | Should -HaveCount 1
    }
}
