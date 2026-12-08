function Send-IntuneWinAzureStorageChunkedUpload {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'MaxRetries, RenewUploadUri and the timeouts are read inside the per-PUT script blocks.')]
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$UploadUri,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$ChunkSizeBytes = 6MB,

        [Parameter()]
        [scriptblock]$RenewUploadUri,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$MaxRetries = 3,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$ChunkUploadTimeoutSec = 300,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int]$CommitTimeoutSec = 120
    )

    $policy = Get-IntuneWin32UploadPolicy
    $fileSize = [int64](Get-Item -Path $FilePath).Length
    $chunkSize = [int64]$ChunkSizeBytes
    $chunkCount = [int][Math]::Ceiling($fileSize / $chunkSize)
    $chunkIds = [string[]]@(for ($i = 0; $i -lt $chunkCount; $i++) {
            [Convert]::ToBase64String([System.Text.Encoding]::ASCII.GetBytes($i.ToString('0000')))
        })
    $state = @{ UploadUri = $UploadUri; RenewalCyclesUsed = 0 }
    Write-Debug "Starting Azure Storage chunked upload for '$FilePath' ($fileSize bytes) to '$(Get-UploadUriForLogging -Uri $UploadUri)' using ChunkSizeBytes=$ChunkSizeBytes across $chunkCount chunk(s)."

    # The web cmdlet error holds the signed URL in TargetObject, so failures are rethrown without it.
    $newUploadError = {
        param([string]$Message, $StatusCode, [string]$ErrorId = 'IntuneWin32ContentUploadFailed', [string]$UploadState)

        $exception = if ($StatusCode) {
            [Microsoft.PowerShell.Commands.HttpResponseException]::new($Message, [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$StatusCode))
        } else {
            [System.InvalidOperationException]::new($Message)
        }
        return [System.Management.Automation.ErrorRecord]::new($exception, $ErrorId, [System.Management.Automation.ErrorCategory]::InvalidResult, $UploadState)
    }

    # Runs one PUT with the upload policy. Returns 'Restart' when the renewed URL is another blob.
    $invokeAzurePut = {
        param([string]$Operation, [scriptblock]$Put)

        $sameUrlRetriesUsed = 0
        $attempt = 1
        while ($true) {
            try {
                & $Put $state.UploadUri | Out-Null
                return 'Done'
            } catch {
                $failure = Get-IntuneWinAzureStorageFailure -ErrorRecord $_
                $safeMessage = $_.Exception.Message -replace '(https?://[^\s?''"]+)\?[^\s''"]*', '$1'

                if ($failure.IsAuthorizationFailure) {
                    $diagnostic = [ordered]@{
                        operation       = $Operation
                        status          = $failure.StatusCode
                        azureErrorCode  = $failure.AzureErrorCode
                        azureAuthDetail = $failure.AzureAuthDetail
                        phase           = if ($sameUrlRetriesUsed -gt 0) { 'sameUrlRetry' } else { 'initial' }
                    }
                    $uriDiagnostic = Get-IntuneWinUploadUriDiagnostic -Uri $state.UploadUri
                    foreach ($key in $uriDiagnostic.Keys) { $diagnostic[$key] = $uriDiagnostic[$key] }
                    $fields = ($diagnostic.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' '
                    Write-HydrationLog -Message "  Win32 upload diagnostics: $fields" -Level Warning

                    if ($failure.IsAuthenticationFailed -and $sameUrlRetriesUsed -lt $policy.sameUrlAuthRetries) {
                        $sameUrlRetriesUsed++
                        Start-Sleep -Milliseconds $policy.sameUrlAuthRetryDelayMs
                        continue
                    }

                    $rejection = "Azure Storage rejected the upload URL ($("$($failure.StatusCode) $($failure.AzureErrorCode)".Trim()))"
                    $retryCounts = "same-URL retries $sameUrlRetriesUsed of $($policy.sameUrlAuthRetries)"
                    if (-not $RenewUploadUri -or $state.RenewalCyclesUsed -ge $policy.renewalCyclesPerFile) {
                        throw (& $newUploadError "Win32 content upload failed: $rejection during $Operation after $($state.RenewalCyclesUsed) of $($policy.renewalCyclesPerFile) renewal cycles ($retryCounts)." $failure.StatusCode)
                    }

                    $state.RenewalCyclesUsed++
                    $rejectedUploadUri = $state.UploadUri
                    try {
                        $state.UploadUri = & $RenewUploadUri $rejectedUploadUri
                    } catch {
                        if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32UploadRenewalExhausted*') {
                            throw
                        }

                        $message = "Win32 content upload failed: $rejection and Intune did not renew it. $($_.Exception.Message) ($retryCounts, renewal cycle $($state.RenewalCyclesUsed) of $($policy.renewalCyclesPerFile))."
                        throw (& $newUploadError $message $failure.StatusCode 'IntuneWin32UploadRenewalExhausted' $_.TargetObject)
                    }

                    $sameUrlRetriesUsed = 0
                    $sameBlob = ([uri]$rejectedUploadUri).GetLeftPart([System.UriPartial]::Path) -ceq ([uri]$state.UploadUri).GetLeftPart([System.UriPartial]::Path)
                    Write-Debug "Renewed Azure Storage upload URI during $Operation (renewal cycle $($state.RenewalCyclesUsed) of $($policy.renewalCyclesPerFile), SameBlob=$sameBlob)."
                    if (-not $sameBlob) {
                        return 'Restart'
                    }
                    continue
                }

                if ($attempt -ge $MaxRetries) {
                    throw (& $newUploadError "Azure Storage $Operation failed after $MaxRetries attempt(s): $safeMessage" $failure.StatusCode)
                }

                Write-Debug "Azure Storage $Operation retry after failure '$safeMessage' (attempt $attempt of $MaxRetries)."
                Start-Sleep -Seconds (5 * $attempt)
                $attempt++
            }
        }
    }

    $blockListBody = '<?xml version="1.0" encoding="utf-8"?><BlockList>' + (($chunkIds | ForEach-Object { "<Latest>$_</Latest>" }) -join '') + '</BlockList>'

    $reader = [System.IO.BinaryReader]::new([System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read))
    try {
        $index = 0
        while ($true) {
            while ($index -lt $chunkCount) {
                $chunkId = $chunkIds[$index]
                $chunkLength = Get-IntuneWinUploadChunkLength -FileSize $fileSize -ChunkIndex $index -ChunkSizeBytes $ChunkSizeBytes
                $reader.BaseStream.Position = $index * $chunkSize
                $chunkBytes = $reader.ReadBytes($chunkLength)
                Write-Debug "Uploading Azure Storage chunk $($index + 1)/$chunkCount for '$FilePath' (ChunkId='$chunkId', Bytes=$chunkLength)."

                $outcome = & $invokeAzurePut 'block upload' {
                    param($baseUri)
                    Invoke-IntuneWinAzureStorageBlockUpload -Uri "$baseUri&comp=block&blockid=$chunkId" -Body $chunkBytes -TimeoutSec $ChunkUploadTimeoutSec
                }
                $index = if ($outcome -eq 'Restart') { 0 } else { $index + 1 }
            }

            Write-Debug "Committing Azure Storage block list for '$FilePath' with $($chunkIds.Count) chunk(s)."
            $outcome = & $invokeAzurePut 'block-list commit' {
                param($baseUri)
                Invoke-RestMethod -Method PUT -Uri "$baseUri&comp=blocklist" -Body $blockListBody -Headers @{
                    'Content-Type' = 'text/plain; charset=UTF-8'
                } -TimeoutSec $CommitTimeoutSec -ErrorAction Stop | Out-Null
            }
            if ($outcome -ne 'Restart') {
                break
            }
            $index = 0
        }
    } finally {
        $reader.Close()
        $reader.Dispose()
    }

    Write-Debug "Completed Azure Storage chunked upload for '$FilePath'. FinalUploadUri='$(Get-UploadUriForLogging -Uri $state.UploadUri)', ChunkCount=$chunkCount, FileSize=$fileSize."

    return [PSCustomObject]@{
        ChunkCount = $chunkCount
        FileSize   = $fileSize
        UploadUri  = $state.UploadUri
    }
}
