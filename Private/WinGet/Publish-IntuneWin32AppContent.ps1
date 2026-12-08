function Publish-IntuneWin32AppContent {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$AppId,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$IntuneWinPath,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorkingDirectory,

        [Parameter()]
        [psobject]$Metadata,

        [Parameter()]
        [int]$TimeoutSeconds = 180
    )

    if (-not $Metadata) {
        $Metadata = Get-IntuneWinPackageMetadata -IntuneWinPath $IntuneWinPath
    }

    if (-not (Test-Path -Path $WorkingDirectory)) {
        $null = New-Item -Path $WorkingDirectory -ItemType Directory -Force -ErrorAction Stop
    }

    $encryptedContentPath = Join-Path -Path $WorkingDirectory -ChildPath $Metadata.FileName
    $contentVersionUri = "beta/deviceAppManagement/mobileApps/$AppId/microsoft.graph.win32LobApp/contentVersions"
    $appUri = "beta/deviceAppManagement/mobileApps/$AppId"
    Write-Debug "Publishing Win32 app content for AppId='$AppId'. IntuneWinPath='$IntuneWinPath', WorkingDirectory='$WorkingDirectory', PackageFileName='$($Metadata.FileName)'."

    $null = Expand-IntuneWinPackageEncryptedContent -IntuneWinPath $IntuneWinPath -FileName $Metadata.FileName -DestinationPath $encryptedContentPath
    try {
        Write-Debug "Expanded encrypted Win32 content to '$encryptedContentPath'."
        $policy = Get-IntuneWin32UploadPolicy
        $encryptedSize = (Get-Item -Path $encryptedContentPath).Length
        $attemptReasons = [System.Collections.Generic.List[string]]::new()
        $renewUploadAction = ${function:Get-IntuneWin32RenewedUploadUri}
        $renewUploadUri = {
            param($rejectedUploadUri)
            $renewedUploadUri = & $renewUploadAction -AppId $AppId -ContentVersionId $contentVersionId -ContentFileId $contentFileId -ContentFileUri $contentFileUri -RejectedUploadUri $rejectedUploadUri -TimeoutSeconds $TimeoutSeconds
            Write-Debug "Received renewed Azure Storage upload target for content file '$contentFileId': '$(Get-UploadUriForLogging -Uri $renewedUploadUri)'."
            return $renewedUploadUri
        }
        # Each content attempt uploads to a new content version on the same app. Only a failed or
        # refused SAS renewal starts the next attempt; every other error ends the upload.
        for ($attempt = 1; ; $attempt++) {
            try {
                $contentVersionId = (Invoke-HydrationGraphRequest -Method POST -Uri $contentVersionUri -Body @{}).id
                Write-Debug "Created Win32 content version '$contentVersionId' for app '$AppId'."
                $contentFileUri = "$contentVersionUri/$contentVersionId/files"
                $contentFile = Invoke-HydrationGraphRequest -Method POST -Uri $contentFileUri -Body @{
                    '@odata.type' = '#microsoft.graph.mobileAppContentFile'
                    name          = $Metadata.FileName
                    size          = [int64]$Metadata.UnencryptedSize
                    sizeEncrypted = [int64]$encryptedSize
                    manifest      = $null
                    isDependency  = $false
                }

                $contentFileId = $contentFile.id
                Write-Debug "Created Win32 content file '$contentFileId' for app '$AppId' (UnencryptedSize=$([int64]$Metadata.UnencryptedSize), EncryptedSize=$encryptedSize)."
                $fileInfo = Wait-IntuneWin32ContentState -AppId $AppId -ContentVersionId $contentVersionId -FileId $contentFileId -DesiredState 'azureStorageUriRequestSuccess' -TimeoutSeconds $TimeoutSeconds
                Write-Debug "Received Azure Storage upload target for content file '$contentFileId': '$(Get-UploadUriForLogging -Uri $fileInfo.azureStorageUri)'."

                $uploadResult = Send-IntuneWinAzureStorageChunkedUpload -FilePath $encryptedContentPath -UploadUri $fileInfo.azureStorageUri -RenewUploadUri $renewUploadUri
                Write-Debug "Uploaded encrypted content for app '$AppId' using $($uploadResult.ChunkCount) chunk(s)."
                break
            } catch {
                if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32ContentAttemptFailed*') {
                    throw
                }

                $reason = [string]$_.TargetObject
                $attemptReasons.Add("$attempt=$reason")
                $lastFailure = $_
                $cleanup = 'skipped'
                if ($attempt -lt $policy.contentAttempts) {
                    try {
                        Invoke-HydrationGraphRequest -Method DELETE -Uri "$contentVersionUri/$contentVersionId" | Out-Null
                        $cleanup = 'deleted'
                    } catch {
                        $cleanup = 'failed'
                        Write-Debug "Failed to delete abandoned Win32 content version '$contentVersionId'. Error='$($_.Exception.Message)'."
                    }
                }
                Write-HydrationLog -Message "  Win32 upload content attempt: attempt=$attempt/$($policy.contentAttempts) reason=$reason contentVersionCleanup=$cleanup" -Level Warning

                if ($attempt -ge $policy.contentAttempts) {
                    $message = "Win32 content upload failed: Azure Storage rejected the upload URL ($($lastFailure.Exception.Data['Rejection'])) in $attempt of $($policy.contentAttempts) content attempts. Attempts: $($attemptReasons -join ', ') (same-URL retries $($policy.sameUrlAuthRetries) of $($policy.sameUrlAuthRetries), one renewUpload per attempt)."
                    $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new($message, [System.Net.Http.HttpResponseMessage]::new($lastFailure.Exception.Response.StatusCode))
                    throw [System.Management.Automation.ErrorRecord]::new($exception, 'IntuneWin32ContentAttemptsExhausted', [System.Management.Automation.ErrorCategory]::InvalidResult, $null)
                }
            }
        }

        Invoke-HydrationGraphRequest -Method POST -Uri "$contentFileUri/$contentFileId/commit" -Body @{
            fileEncryptionInfo = @{
                encryptionKey        = $Metadata.EncryptionKey
                macKey               = $Metadata.MacKey
                initializationVector = $Metadata.InitializationVector
                mac                  = $Metadata.Mac
                profileIdentifier    = $Metadata.ProfileIdentifier
                fileDigest           = $Metadata.FileDigest
                fileDigestAlgorithm  = $Metadata.FileDigestAlgorithm
            }
        } | Out-Null
        Write-Debug "Submitted commit for content file '$contentFileId' in content version '$contentVersionId'."

        Wait-IntuneWin32ContentState -AppId $AppId -ContentVersionId $contentVersionId -FileId $contentFileId -DesiredState 'commitFileSuccess' -TimeoutSeconds $TimeoutSeconds | Out-Null
        Write-Debug "Win32 content file '$contentFileId' committed successfully."
        Invoke-HydrationGraphRequest -Method PATCH -Uri $appUri -Body @{
            '@odata.type'           = '#microsoft.graph.win32LobApp'
            committedContentVersion = $contentVersionId
        } | Out-Null
        Write-Debug "Marked app '$AppId' committedContentVersion as '$contentVersionId'."

        return [PSCustomObject]@{
            AppId              = $AppId
            ContentVersionId   = $contentVersionId
            ContentFileId      = $contentFileId
            PackagePath        = $encryptedContentPath
            EncryptedSize      = $encryptedSize
            UnencryptedSize    = [int64]$Metadata.UnencryptedSize
            UploadedChunkCount = $uploadResult.ChunkCount
        }
    } finally {
        if (Test-Path -Path $encryptedContentPath) {
            Write-Debug "Removing temporary encrypted content file '$encryptedContentPath'."
            try {
                Remove-Item -Path $encryptedContentPath -Force -ErrorAction Stop
            } catch {
                Write-Debug "Failed to remove temporary encrypted content file '$encryptedContentPath'. Error='$($_.Exception.Message)'."
            }
        }
    }
}
