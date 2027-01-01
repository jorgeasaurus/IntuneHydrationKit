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
        $encryptedSize = (Get-Item -Path $encryptedContentPath).Length
        $renewUploadAction = ${function:Get-IntuneWin32RenewedUploadUri}
        $renewUploadUri = {
            param($rejectedUploadUri)
            $renewedUploadUri = & $renewUploadAction -AppId $AppId -ContentVersionId $contentVersionId -ContentFileId $contentFileId -ContentFileUri $contentFileUri -RejectedUploadUri $rejectedUploadUri -TimeoutSeconds $TimeoutSeconds
            Write-Debug "Received renewed Azure Storage upload target for content file '$contentFileId': '$(Get-UploadUriForLogging -Uri $renewedUploadUri)'."
            return $renewedUploadUri
        }

        # One content version per app. Intune refuses a second one until the first is committed, and the
        # caller answers that, like a failed upload, by creating a new app.
        try {
            $contentVersionId = (Invoke-HydrationGraphRequest -Method POST -Uri $contentVersionUri -Body @{}).id
        } catch {
            $detail = Get-GraphErrorDetail -ErrorRecord $_
            $policy = Get-IntuneWin32UploadPolicy
            if ($detail.HttpStatus -ne 400 -or "$($_.ErrorDetails.Message) $($_.Exception.Message) $($detail.Message)" -notlike "*$($policy.contentNotCommittedMessage)*") {
                throw
            }
            $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new("Intune refused a new content version for app '$AppId': $($detail.Message)", [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::BadRequest))
            throw [System.Management.Automation.ErrorRecord]::new($exception, 'IntuneWin32ContentAttemptFailed', [System.Management.Automation.ErrorCategory]::InvalidResult, 'contentNotCommitted')
        }
        Write-Debug "Created Win32 content version '$contentVersionId' for app '$AppId'."
        $contentFileUri = "$contentVersionUri/$contentVersionId/files"
        $contentFile = Invoke-HydrationGraphRequest -Method POST -Create -Uri $contentFileUri -Body @{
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

        $commitBody = @{
            fileEncryptionInfo = @{
                encryptionKey        = $Metadata.EncryptionKey
                macKey               = $Metadata.MacKey
                initializationVector = $Metadata.InitializationVector
                mac                  = $Metadata.Mac
                profileIdentifier    = $Metadata.ProfileIdentifier
                fileDigest           = $Metadata.FileDigest
                fileDigestAlgorithm  = $Metadata.FileDigestAlgorithm
            }
        }
        $maxCommitAttempts = 2
        for ($commitAttempt = 0; $commitAttempt -lt $maxCommitAttempts; $commitAttempt++) {
            try {
                Invoke-HydrationGraphRequest -Method POST -Uri "$contentFileUri/$contentFileId/commit" -Body $commitBody | Out-Null
                break
            } catch {
                $originalCommitError = $_
                $commitDetail = Get-GraphErrorDetail -ErrorRecord $originalCommitError
                if ($null -eq $commitDetail.HttpStatus -or $commitDetail.HttpStatus -lt 500 -or $commitDetail.HttpStatus -ge 600) {
                    throw
                }

                $currentFile = $null
                try {
                    $currentFile = Invoke-HydrationGraphRequest -Method GET -Uri "$contentFileUri/$contentFileId"
                } catch {
                    Write-Debug "Could not inspect content file '$contentFileId' after commit HTTP $($commitDetail.HttpStatus): $($_.Exception.Message)"
                }

                $currentState = if ($currentFile) { [string]$currentFile.uploadState } else { '' }
                # Any commit state shows that Intune took the commit. The wait below handles the outcome, a rejection included.
                if ($currentState -clike 'commitFile*') {
                    Write-Verbose "commit returned HTTP $($commitDetail.HttpStatus) for '$contentFileId', but uploadState is already '$currentState'; waiting for commit completion."
                    break
                }

                if ($commitAttempt -eq 0 -and $currentState -in @('azureStorageUriRequestSuccess', 'azureStorageUriRenewalSuccess')) {
                    Write-Verbose "commit returned HTTP $($commitDetail.HttpStatus) for '$contentFileId' and uploadState is still '$currentState'; retrying commit once."
                    continue
                }

                throw $originalCommitError
            }
        }
        Write-Debug "Submitted commit for content file '$contentFileId' in content version '$contentVersionId'."

        try {
            Wait-IntuneWin32ContentState -AppId $AppId -ContentVersionId $contentVersionId -FileId $contentFileId -DesiredState 'commitFileSuccess' -TimeoutSeconds $TimeoutSeconds | Out-Null
        } catch {
            if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32ContentTerminalState*') {
                throw
            }
            # Intune can reject a complete upload. The file cannot leave this state, so the caller creates a new app.
            throw [System.Management.Automation.ErrorRecord]::new($_.Exception, 'IntuneWin32ContentAttemptFailed', [System.Management.Automation.ErrorCategory]::InvalidResult, $_.TargetObject)
        }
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
