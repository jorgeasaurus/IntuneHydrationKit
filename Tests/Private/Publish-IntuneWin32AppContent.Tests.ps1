#Requires -Modules Pester

BeforeAll {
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
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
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
            param(
                [string]$FilePath,
                [string]$UploadUri,
                [scriptblock]$RenewUploadUri
            )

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
}

Describe 'Publish-IntuneWin32AppContent content attempts' {
    BeforeAll {
        . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinPackageMetadata.ps1
        . $PSScriptRoot/../../Private/WinGet/Expand-IntuneWinPackageEncryptedContent.ps1
        . $PSScriptRoot/../../Private/Graph/Invoke-HydrationGraphRequest.ps1
        . $PSScriptRoot/../../Private/Graph/Get-GraphStatusCode.ps1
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

        function New-AzureAuthError {
            $response = [System.Net.Http.HttpResponseMessage]::new(403)
            $response.Headers.Add('x-ms-error-code', 'AuthenticationFailed')
            $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: 403.', $response)
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('<?xml version="1.0"?><Error><Code>AuthenticationFailed</Code><AuthenticationErrorDetail>Signature did not match.</AuthenticationErrorDetail></Error>')
            return $record
        }

        function New-SasRenewalRefusedError {
            $response = [System.Net.Http.HttpResponseMessage]::new(400)
            $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Response status code does not indicate success: BadRequest (Bad Request).', $response)
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Microsoft.PowerShell.Commands.InvokeGraphRequest', 'InvalidOperation', $null)
            $body = @{ error = @{ code = 'BadRequest'; message = "SAS renewal can not be started until status for SAS request or prior a renewal has transitioned to 'Success'. - Operation ID (for customer support): 00000000-0000-0000-0000-000000000000" } } | ConvertTo-Json -Compress
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($body)
            return $record
        }

        # Fake tenant. Each content version follows one scripted outcome:
        #   ok              Azure Storage accepts the upload URL.
        #   refused         Azure Storage rejects the URL and renewUpload answers 400.
        #   renewalFailed   Azure Storage rejects the URL and the renewal ends in azureStorageUriRenewalFailed.
        #   requestTimeout  The file never reaches azureStorageUriRequestSuccess.
        function Initialize-FakeTenant {
            param([string[]]$Outcomes, [switch]$DeleteFails)

            $script:outcomes = $Outcomes
            $script:deleteFails = [bool]$DeleteFails
            $script:files = @{}
            $script:versionCount = 0
            $script:graphCalls = [System.Collections.Generic.List[string]]::new()
            $script:patchBodies = [System.Collections.Generic.List[object]]::new()
            $script:logged = [System.Collections.Generic.List[string]]::new()

            Mock Invoke-HydrationGraphRequest {
                $script:graphCalls.Add("$Method $Uri")
                $versionsUri = $script:VersionsUri
                if ($Method -eq 'POST' -and $Uri -eq $versionsUri) {
                    $script:versionCount++
                    return @{ id = "content-$($script:versionCount)" }
                }
                if ($Method -eq 'DELETE' -and $Uri -like "$versionsUri/content-*") {
                    if ($script:deleteFails) { throw 'content version delete refused' }
                    return $null
                }
                if ($Method -eq 'PATCH') {
                    $script:patchBodies.Add($Body)
                    return @{}
                }
                if ($Uri -match '/contentVersions/content-(?<n>\d+)/files(?:/file-\d+(?<action>/renewUpload|/commit)?)?$') {
                    $n = [int]$Matches['n']
                    $outcome = $script:outcomes[$n - 1]
                    $action = $Matches['action']
                    if ($Method -eq 'POST' -and -not $Uri.Contains('/file-')) {
                        $sig = if ($outcome -eq 'ok') { "GOODSIG$n" } else { "BADSIG$n" }
                        $state = if ($outcome -eq 'requestTimeout') { 'azureStorageUriRequestPending' } else { 'azureStorageUriRequestSuccess' }
                        $script:files[$n] = @{ uploadState = $state; azureStorageUri = "https://fakeacct01.blob.core.windows.net/c/v$n.bin?sv=1&sr=b&sig=$sig" }
                        return @{ id = "file-$n" }
                    }
                    if ($action -eq '/renewUpload') {
                        if ($outcome -eq 'refused') { throw (New-SasRenewalRefusedError) }
                        $script:files[$n].uploadState = 'azureStorageUriRenewalFailed'
                        return @{}
                    }
                    if ($action -eq '/commit') {
                        $script:files[$n].uploadState = 'commitFileSuccess'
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

        function Invoke-Publish {
            Publish-IntuneWin32AppContent -AppId 'app-123' -IntuneWinPath './fake.intunewin' -WorkingDirectory $script:artifactRoot -TimeoutSeconds 4
        }

        function Get-PublishError {
            try { Invoke-Publish } catch { return $_ }
        }
    }

    BeforeEach {
        $script:artifactRoot = Join-Path $PSScriptRoot '../../build/PesterArtifacts/Publish-IntuneWin32AppContent-Attempts'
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

    It 'Should upload a fresh content version on the same app after renewal is refused' {
        Initialize-FakeTenant -Outcomes 'refused', 'ok'

        $result = Invoke-Publish

        $result.ContentVersionId | Should -BeExactly 'content-2'
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }).Count | Should -Be 2
        @($script:graphCalls | Where-Object { $_ -like 'POST */renewUpload' }) | Should -Be @("POST $script:VersionsUri/content-1/files/file-1/renewUpload")
        @($script:graphCalls | Where-Object { $_ -like 'POST */commit' }) | Should -Be @("POST $script:VersionsUri/content-2/files/file-2/commit")
        @($script:graphCalls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @("DELETE $script:VersionsUri/content-1")
        $script:patchBodies.Count | Should -Be 1
        $script:patchBodies[0].committedContentVersion | Should -BeExactly 'content-2'
        $script:logged | Should -Contain '  Win32 upload content attempt: attempt=1/3 reason=renewalRefused contentVersionCleanup=deleted'
    }

    It 'Should upload a fresh content version after azureStorageUriRenewalFailed' {
        Initialize-FakeTenant -Outcomes 'renewalFailed', 'ok'

        $result = Invoke-Publish

        $result.ContentVersionId | Should -BeExactly 'content-2'
        @($script:graphCalls | Where-Object { $_ -like 'POST */renewUpload' }).Count | Should -Be 1
        @($script:graphCalls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @("DELETE $script:VersionsUri/content-1")
        $script:patchBodies[0].committedContentVersion | Should -BeExactly 'content-2'
        $script:logged | Should -Contain '  Win32 upload content attempt: attempt=1/3 reason=azureStorageUriRenewalFailed contentVersionCleanup=deleted'
    }

    It 'Should fail after 3 content attempts and name each attempt' {
        Initialize-FakeTenant -Outcomes 'renewalFailed', 'refused', 'renewalFailed'

        $thrown = Get-PublishError

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptsExhausted*'
        $thrown.Exception.Message | Should -BeExactly 'Win32 content upload failed: Azure Storage rejected the upload URL (403 AuthenticationFailed) in 3 of 3 content attempts. Attempts: 1=azureStorageUriRenewalFailed, 2=renewalRefused, 3=azureStorageUriRenewalFailed (same-URL retries 1 of 1, one renewUpload per attempt).'
        [int]$thrown.Exception.Response.StatusCode | Should -Be 403
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }).Count | Should -Be 3
        @($script:graphCalls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @("DELETE $script:VersionsUri/content-1", "DELETE $script:VersionsUri/content-2")
        @($script:graphCalls | Where-Object { $_ -like 'POST */commit' -or $_ -like 'PATCH *' }).Count | Should -Be 0
        $script:logged | Should -Contain '  Win32 upload content attempt: attempt=3/3 reason=azureStorageUriRenewalFailed contentVersionCleanup=skipped'

        $allText = ($script:logged -join "`n") + "`n" + ($thrown | Out-String) + "`n" + $thrown.Exception.Message
        $allText | Should -Not -Match 'BADSIG|sig='
    }

    It 'Should continue when the abandoned content version cannot be deleted' {
        Initialize-FakeTenant -Outcomes 'refused', 'ok' -DeleteFails

        $result = Invoke-Publish

        $result.ContentVersionId | Should -BeExactly 'content-2'
        $script:logged | Should -Contain '  Win32 upload content attempt: attempt=1/3 reason=renewalRefused contentVersionCleanup=failed'
    }

    It 'Should not start a new attempt after a wait timeout' {
        Initialize-FakeTenant -Outcomes 'requestTimeout', 'ok'

        { Invoke-Publish } | Should -Throw "*Timed out waiting for upload state 'azureStorageUriRequestSuccess'*"
        @($script:graphCalls | Where-Object { $_ -eq "POST $script:VersionsUri" }).Count | Should -Be 1
        @($script:graphCalls | Where-Object { $_ -like 'DELETE *' }).Count | Should -Be 0
    }
}
