#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Public/Logging/Write-HydrationLog.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationBatchRetryAfterSeconds.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWin32UploadPolicy.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinAzureStorageFailure.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinUploadUriDiagnostic.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinUploadChunkLength.ps1
    . $PSScriptRoot/../../Private/WinGet/Get-UploadUriForLogging.ps1
    . $PSScriptRoot/../../Private/WinGet/Invoke-IntuneWinAzureStorageBlockUpload.ps1
    . $PSScriptRoot/../../Private/WinGet/Send-IntuneWinAzureStorageChunkedUpload.ps1

    # Loads the web cmdlet assembly that defines HttpResponseException.
    $null = Get-Command -Name Invoke-WebRequest

    $script:OriginalUri = 'https://fakeacct01.blob.core.windows.net/fakecontainer/fake.intunewin.bin?sv=2023-11-03&st=2026-12-08T17:40:00Z&se=2026-12-08T18:40:00Z&sr=b&sp=rw&sig=SECRETSIG'
    $script:SameBlobUri = 'https://fakeacct01.blob.core.windows.net/fakecontainer/fake.intunewin.bin?sv=2023-11-03&se=2026-12-08T19:40:00Z&sr=b&sp=rw&sig=RENEWEDSIG'
    $script:OtherBlobUri = 'https://fakeacct02.blob.core.windows.net/othercontainer/other.intunewin.bin?sv=2023-11-03&se=2026-12-08T19:40:00Z&sr=b&sp=rw&sig=OTHERSIG'

    # ErrorDetails.Message as pwsh 7 gives it for an Azure Storage 403 with a UTF-8 BOM: U+FEFF and the XML text without tags.
    $script:StrippedAuthBody = [char]0xFEFF + "AuthenticationFailedServer failed to authenticate the request. Make sure the value of Authorization header is formed correctly including the signature.`nRequestId:11111111-2222-3333-4444-555555555555`nTime:2026-12-08T22:00:00.0000000ZSAS identifier cannot be found for specified signed identifier"

    function New-AzureStorageError {
        param([int]$Status = 403, [string]$Code = 'AuthenticationFailed', [string]$Body = $script:StrippedAuthBody)

        $response = [System.Net.Http.HttpResponseMessage]::new($Status)
        $response.Headers.Add('x-ms-error-code', $Code)
        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $Status.", $response)
        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body)
        return $record
    }

    function Get-BlockIndex {
        param([string]$Uri)

        $blockId = [uri]::UnescapeDataString(($Uri -split 'blockid=', 2)[1])
        return [int][System.Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($blockId))
    }
}

Describe 'Send-IntuneWinAzureStorageChunkedUpload' {
    BeforeEach {
        $script:testRoot = Join-Path ([System.IO.Path]::GetTempPath()) "IntuneWinUpload-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -Path $script:testRoot -ItemType Directory -Force
        $script:testFile = Join-Path $script:testRoot 'payload.bin'
        [System.IO.File]::WriteAllBytes($script:testFile, [byte[]](1, 2, 3, 4, 5, 6, 7, 8, 9))

        # Number of 403 responses left per block index, and for the block-list commit.
        $script:blockFailures = @{}
        $script:commitFailures = 0
        $script:failureCode = 'AuthenticationFailed'
        $script:blockCalls = [System.Collections.Generic.List[object]]::new()
        $script:commitCalls = [System.Collections.Generic.List[string]]::new()
        $script:renewCalls = [System.Collections.Generic.List[string]]::new()
        $script:renewedUris = [System.Collections.Generic.Queue[string]]::new()
        $script:renewUploadUri = {
            param($rejectedUploadUri)
            $script:renewCalls.Add($rejectedUploadUri)
            return $script:renewedUris.Dequeue()
        }

        Mock Invoke-IntuneWinAzureStorageBlockUpload {
            param($Uri, [byte[]]$Body)

            $index = Get-BlockIndex -Uri $Uri
            $script:blockCalls.Add([pscustomobject]@{ Uri = $Uri; Index = $index; Body = $Body })
            if ($script:blockFailures[$index] -gt 0) {
                $script:blockFailures[$index]--
                throw (New-AzureStorageError -Code $script:failureCode)
            }
            return @{ StatusCode = 201 }
        }

        Mock Invoke-RestMethod {
            $script:commitCalls.Add($Uri)
            if ($script:commitFailures -gt 0) {
                $script:commitFailures--
                throw (New-AzureStorageError -Code $script:failureCode)
            }
            return @{}
        }

        $script:sleepsMs = [System.Collections.Generic.List[int]]::new()
        Mock Start-Sleep { if ($Milliseconds) { $script:sleepsMs.Add($Milliseconds) } }
        $script:logged = [System.Collections.Generic.List[string]]::new()
        Mock Write-HydrationLog { $script:logged.Add($Message) }
    }

    AfterEach {
        if (Test-Path -Path $script:testRoot) {
            Remove-Item -Path $script:testRoot -Recurse -Force
        }
    }

    It 'Should delegate each chunk to the typed block upload helper' {
        $result = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 5

        $result.ChunkCount | Should -Be 2
        Should -Invoke Invoke-IntuneWinAzureStorageBlockUpload -Exactly 2
        Should -Invoke Invoke-RestMethod -Exactly 1
    }

    It 'Should define the block upload body as raw bytes' {
        (Get-Command Invoke-IntuneWinAzureStorageBlockUpload).Parameters['Body'].ParameterType | Should -Be ([byte[]])
    }

    It 'Should retry the same upload URL after 2 s on a 403 AuthenticationFailed' {
        $script:blockFailures[0] = 1

        $result = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:renewCalls.Count | Should -Be 0
        $script:blockCalls[1].Index | Should -Be 0
        $script:blockCalls[1].Uri | Should -BeExactly $script:blockCalls[0].Uri
        $script:blockCalls.Count | Should -Be 4
        $result.UploadUri | Should -BeExactly $script:OriginalUri
        @($script:sleepsMs) | Should -Be @(2000)
    }

    It 'Should recover on the third same-URL retry after waits of 2, 4 and 8 s' {
        $script:blockFailures[0] = 3

        $result = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:renewCalls.Count | Should -Be 0
        @($script:blockCalls | ForEach-Object Index) | Should -Be @(0, 0, 0, 0, 1, 2)
        @($script:blockCalls | Select-Object -First 4 | ForEach-Object Uri | Select-Object -Unique).Count | Should -Be 1
        @($script:sleepsMs) | Should -Be @(2000, 4000, 8000)
        $result.UploadUri | Should -BeExactly $script:OriginalUri
    }

    It 'Should use all 5 same-URL retries (2, 4, 8, 16, 16 s) and then renew once' {
        $script:blockFailures[0] = 6
        $script:renewedUris.Enqueue($script:SameBlobUri)

        $result = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        @($script:sleepsMs) | Should -Be @(2000, 4000, 8000, 16000, 16000)
        $script:renewCalls | Should -Be @($script:OriginalUri)
        @($script:blockCalls | Select-Object -First 6 | ForEach-Object { $_.Uri -like "$script:OriginalUri&*" }) | Should -Be @($true, $true, $true, $true, $true, $true)
        $script:blockCalls[6].Uri | Should -BeLike "$script:SameBlobUri&comp=block&blockid=*"
        $result.UploadUri | Should -BeExactly $script:SameBlobUri
    }

    It 'Should apply the backoff to the block-list commit' {
        $script:commitFailures = 3

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:commitCalls | Should -Be @(1..4 | ForEach-Object { "$script:OriginalUri&comp=blocklist" })
        $script:renewCalls.Count | Should -Be 0
        @($script:sleepsMs) | Should -Be @(2000, 4000, 8000)
    }

    It 'Should log recovered=true with sameUrlTries and secondsToSuccess after a rescued 403' {
        $script:blockFailures[0] = 3
        Mock Write-Debug { $script:logged.Add($Message) }

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $recovered = @($script:logged | Where-Object { $_ -like '*recovered=true*' })
        $recovered.Count | Should -Be 1
        $recovered[0] | Should -Match '^  Win32 upload diagnostics: operation=block upload recovered=true sameUrlTries=3 secondsToSuccess=\d+\.\d azureAuthDetail=signedIdentifierNotFound host=fakeacct01\.blob\.core\.windows\.net sasParams=se,sig,sp,sr,st,sv$'
        ($script:logged -join "`n") | Should -Not -Match 'SECRETSIG|sig=|\?sv=|fakecontainer/fake\.intunewin\.bin\?'
    }

    It 'Should log sameUrlTries on each 403 diagnostics line' {
        $script:blockFailures[0] = 3

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $failures = @($script:logged | Where-Object { $_ -like '*Win32 upload diagnostics: operation=block upload status=403*' })
        $failures.Count | Should -Be 3
        $failures[0] | Should -Match 'phase=initial sameUrlTries=0 host='
        $failures[1] | Should -Match 'phase=sameUrlRetry sameUrlTries=1 host='
        $failures[2] | Should -Match 'phase=sameUrlRetry sameUrlTries=2 host='
    }

    It 'Should renew and resume at the failed chunk when the renewed URL is the same blob' {
        $script:blockFailures[1] = 6
        $script:renewedUris.Enqueue($script:SameBlobUri)

        $result = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:renewCalls | Should -Be @($script:OriginalUri)
        @($script:blockCalls | ForEach-Object Index) | Should -Be @(0, 1, 1, 1, 1, 1, 1, 1, 2)
        $script:blockCalls[7].Uri | Should -BeLike "$script:SameBlobUri&comp=block&blockid=*"
        @($script:blockCalls[7].Body) | Should -Be @(4, 5, 6)
        $script:commitCalls | Should -Be @("$script:SameBlobUri&comp=blocklist")
        Should -Invoke Invoke-RestMethod -Exactly 1 -ParameterFilter { ([regex]::Matches($Body, '<Latest>')).Count -eq 3 }
        $result.UploadUri | Should -BeExactly $script:SameBlobUri
    }

    It 'Should restart from chunk 0 when the renewed URL is another blob' {
        $script:blockFailures[1] = 6
        $script:renewedUris.Enqueue($script:OtherBlobUri)

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        @($script:blockCalls | ForEach-Object Index) | Should -Be @(0, 1, 1, 1, 1, 1, 1, 0, 1, 2)
        @($script:blockCalls | Select-Object -Last 3 | ForEach-Object { $_.Uri -like "$script:OtherBlobUri&*" }) | Should -Be @($true, $true, $true)
        @($script:blockCalls[7].Body) | Should -Be @(1, 2, 3)
        $script:commitCalls | Should -Be @("$script:OtherBlobUri&comp=blocklist")
    }

    It 'Should renew the block-list commit URL after the same-URL backoff' {
        $script:commitFailures = 6
        $script:renewedUris.Enqueue($script:SameBlobUri)

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:commitCalls | Should -Be @(@(1..6 | ForEach-Object { "$script:OriginalUri&comp=blocklist" }) + "$script:SameBlobUri&comp=blocklist")
        $script:renewCalls | Should -Be @($script:OriginalUri)
        $script:blockCalls.Count | Should -Be 3
        @($script:sleepsMs) | Should -Be @(2000, 4000, 8000, 16000, 16000)
    }

    It 'Should upload every chunk again when a block-list commit renewal returns another blob' {
        $script:commitFailures = 6
        $script:renewedUris.Enqueue($script:OtherBlobUri)

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        @($script:blockCalls | ForEach-Object Index) | Should -Be @(0, 1, 2, 0, 1, 2)
        $script:commitCalls[-1] | Should -BeExactly "$script:OtherBlobUri&comp=blocklist"
    }

    It 'Should renew at once on a 403 that is not AuthenticationFailed' {
        $script:failureCode = 'AuthorizationPermissionMismatch'
        $script:blockFailures[0] = 1
        $script:renewedUris.Enqueue($script:SameBlobUri)

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri

        $script:renewCalls.Count | Should -Be 1
        $script:sleepsMs.Count | Should -Be 0
    }

    It 'Should fail the app attempt after the backoff when the renewal fails' {
        $script:blockFailures[0] = 6
        $script:renewUploadUri = {
            param($rejectedUploadUri)
            $null = $rejectedUploadUri
            throw [System.Management.Automation.ErrorRecord]::new(
                [System.InvalidOperationException]::new('Intune reported the renewal state.'),
                'IntuneWin32UploadRenewalFailed',
                [System.Management.Automation.ErrorCategory]::InvalidResult,
                'azureStorageUriRenewalFailed'
            )
        }

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri
        } catch {
            $thrown = $_
        }

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptFailed*'
        $thrown.TargetObject | Should -BeExactly 'azureStorageUriRenewalFailed'
        [int]$thrown.Exception.Response.StatusCode | Should -Be 403
        $thrown.Exception.Message | Should -BeExactly "Azure Storage rejected the upload URL (403 AuthenticationFailed) during block upload. Renewal outcome 'azureStorageUriRenewalFailed'."
        $script:blockCalls.Count | Should -Be 6
    }

    It 'Should fail the app attempt with renewedUrlRejected and call renewal once' {
        $script:blockFailures[0] = 100
        $script:renewedUris.Enqueue($script:SameBlobUri)

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri
        } catch {
            $thrown = $_
        }

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentAttemptFailed*'
        $thrown.TargetObject | Should -BeExactly 'renewedUrlRejected'
        [int]$thrown.Exception.Response.StatusCode | Should -Be 403
        $script:renewCalls | Should -Be @($script:OriginalUri)
        $script:blockCalls.Count | Should -Be 12
    }

    It 'Should fail without renewal when no renewal callback is given' {
        $script:blockFailures[0] = 100

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3
        } catch {
            $thrown = $_
        }

        $thrown.FullyQualifiedErrorId | Should -BeLike 'IntuneWin32ContentUploadFailed*'
        $thrown.Exception.Message | Should -BeExactly 'Win32 content upload failed: Azure Storage rejected the upload URL (403 AuthenticationFailed) during block upload (same-URL retries 5 of 5).'
    }

    It 'Should log host, se, sasExpiresInSeconds and sasParams and never the signature' {
        $script:blockFailures[0] = 100
        $script:renewedUris.Enqueue($script:SameBlobUri)
        Mock Write-Debug { $script:logged.Add($Message) }

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri
        } catch {
            $thrown = $_
        }

        $thrown | Should -Not -BeNullOrEmpty
        [int]$thrown.Exception.Response.StatusCode | Should -Be 403
        $diagnostics = @($script:logged | Where-Object { $_ -like '*Win32 upload diagnostics:*' })
        $diagnostics.Count | Should -Be 12
        $diagnostics[0] | Should -Match 'operation=block upload status=403 azureErrorCode=AuthenticationFailed azureAuthDetail=signedIdentifierNotFound phase=initial sameUrlTries=0 host=fakeacct01\.blob\.core\.windows\.net sv=2023-11-03 st=2026-12-08T17:40:00Z se=2026-12-08T18:40:00Z sp=rw sasExpiresInSeconds=-?\d+ sasParams=se,sig,sp,sr,st,sv$'
        $diagnostics[1] | Should -Match 'phase=sameUrlRetry sameUrlTries=1 '
        $diagnostics[5] | Should -Match 'phase=sameUrlRetry sameUrlTries=5 '
        $diagnostics[6] | Should -Match 'phase=initial sameUrlTries=0 '

        $allText = ($script:logged -join "`n") + "`n" + ($thrown | Out-String) + "`n" + $thrown.Exception.Message + "`n" + $thrown.TargetObject
        $allText | Should -Not -Match 'SECRETSIG|RENEWEDSIG|sig=|\?sv='
        $allText | Should -Not -Match 'fakecontainer/fake\.intunewin\.bin\?'
    }

    It 'Should not put the upload URL in the error after transient retries run out' {
        Mock Invoke-IntuneWinAzureStorageBlockUpload {
            throw (New-AzureStorageError -Status 500 -Code 'InternalError')
        }

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri
        } catch {
            $thrown = $_
        }

        $thrown.Exception.Message | Should -Match 'block upload failed after 3 attempt'
        [int]$thrown.Exception.Response.StatusCode | Should -Be 500
        $thrown.TargetObject | Should -BeNullOrEmpty
        ($thrown | Out-String) | Should -Not -Match 'SECRETSIG|sig='
        Should -Invoke Start-Sleep -Exactly 2 -ParameterFilter { $Seconds -gt 0 }
    }

    It 'Should not retry permanent 4xx errors other than 403, 408, and 429' {
        Mock Invoke-IntuneWinAzureStorageBlockUpload {
            throw (New-AzureStorageError -Status 400 -Code 'InvalidBlockId')
        }

        $thrown = $null
        try {
            Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 3 -RenewUploadUri $script:renewUploadUri
        } catch {
            $thrown = $_
        }

        $thrown | Should -Not -BeNullOrEmpty
        [int]$thrown.Exception.Response.StatusCode | Should -Be 400
        Should -Invoke Invoke-IntuneWinAzureStorageBlockUpload -Exactly 1
        Should -Invoke Start-Sleep -Exactly 0
    }

    It 'Should honor Retry-After on HTTP 429 responses' {
        $script:throttleAttempts = 0
        Mock Invoke-IntuneWinAzureStorageBlockUpload {
            $script:throttleAttempts++
            if ($script:throttleAttempts -eq 1) {
                $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::TooManyRequests)
                $response.Headers.Add('Retry-After', '12')
                $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new('Too Many Requests', $response)
                throw [System.Management.Automation.ErrorRecord]::new($exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
            }
            return @{ StatusCode = 201 }
        }

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 10

        Should -Invoke Start-Sleep -Exactly 1 -ParameterFilter { $Seconds -eq 12 }
    }

    It 'Should URL-encode Base64 blockid and send application/xml Content-Type on blocklist commit' {
        $script:capturedCommitHeaders = $null
        Mock Invoke-RestMethod {
            param($Uri, $Headers)
            $script:commitCalls.Add($Uri)
            $script:capturedCommitHeaders = $Headers
            return @{}
        }

        $null = Send-IntuneWinAzureStorageChunkedUpload -FilePath $script:testFile -UploadUri $script:OriginalUri -ChunkSizeBytes 10

        $script:blockCalls[0].Uri | Should -Match 'blockid=MDAwMA%3D%3D$'
        $script:capturedCommitHeaders['Content-Type'] | Should -BeExactly 'application/xml; charset=UTF-8'
    }
}
