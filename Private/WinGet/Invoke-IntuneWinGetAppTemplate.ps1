function Invoke-IntuneWinGetAppTemplate {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCmdletCorrectly', '', Justification = 'Calls the module-private New-IntuneWinPackage helper rather than any external module cmdlet of the same name.')]
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Template,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$DisplayName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$WorkingDirectory
    )

    if ([string]::IsNullOrWhiteSpace($Template.packageIdentifier)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.ArgumentException]::new("WinGet template '$($Template.templateId)' has a missing or blank packageIdentifier."),
            'WinGetTemplateMissingPackageIdentifier',
            [System.Management.Automation.ErrorCategory]::InvalidArgument,
            $Template
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $stagingRoot = Join-Path -Path $WorkingDirectory -ChildPath ('{0}-{1}' -f $Template.templateId, [guid]::NewGuid().ToString('N'))
    $contentRoot = Join-Path -Path $stagingRoot -ChildPath 'content'
    $uploadRoot = Join-Path -Path $stagingRoot -ChildPath 'upload'
    $createdAppId = $null
    $appsCreated = 0
    $currentStep = 'Resolve package metadata'
    Write-Debug "Processing WinGet template '$($Template.templateId)' for package '$($Template.packageIdentifier)'. TemplatePath='$($Template.TemplatePath)', DisplayName='$DisplayName', StagingRoot='$stagingRoot', ContentRoot='$contentRoot', UploadRoot='$uploadRoot'."

    try {
        $packageMetadata = New-WinGetPackageMetadataFromTemplate -Template $Template
        Write-Debug "Resolved WinGet package metadata for template '$($Template.templateId)': PackageIdentifier='$($packageMetadata.PackageIdentifier)', PackageVersion='$($packageMetadata.PackageVersion)', ManifestPath='$($packageMetadata.ManifestPath)', SelectedInstaller=$(Format-WinGetInstallerSummary -Installer $packageMetadata.SelectedInstaller)."

        $currentStep = 'Create wrapper files'
        $wrapperFiles = New-WinGetWrapperFiles -Path $contentRoot -Template $Template
        Write-Debug "Created WinGet wrapper files for template '$($Template.templateId)': InstallScriptPath='$($wrapperFiles.InstallScriptPath)', UninstallScriptPath='$($wrapperFiles.UninstallScriptPath)'."

        $packagePath = Join-Path -Path $stagingRoot -ChildPath ('{0}.intunewin' -f $Template.templateId)
        $currentStep = 'Create packaging context'
        $installCommandLine = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File .\Install-WinGetPackage.ps1'
        $uninstallCommandLine = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File .\Uninstall-WinGetPackage.ps1'
        $packageContext = New-IntuneWinPackagingContext -PackageMetadata $packageMetadata -SourcePath $contentRoot -SetupFile ([System.IO.Path]::GetFileName($wrapperFiles.InstallScriptPath)) -OutputPath $packagePath -InstallCommandLine $installCommandLine -UninstallCommandLine $uninstallCommandLine
        Write-Debug "Created WinGet packaging context for template '$($Template.templateId)' with OutputPath='$packagePath'."

        $currentStep = 'Create .intunewin package'
        $packagedContent = New-IntuneWinPackage -PackagingContext $packageContext
        Write-Debug "Created .intunewin package for template '$($Template.templateId)' at '$($packagedContent.OutputPath)' (SetupFile='$($packagedContent.SetupFile)', UnencryptedSize=$($packagedContent.UnencryptedSize))."

        $iconAsset = $null
        $currentStep = 'Resolve app icon'
        try {
            $iconAsset = Resolve-WinGetAppIcon -Template $Template
            if ($iconAsset) {
                Write-Debug "Resolved icon for '$DisplayName' from '$($iconAsset.Source)' with MimeType='$($iconAsset.MimeType)'."
            }
        } catch {
            Write-Debug "Icon resolution failed for '$DisplayName'. Proceeding without icon. Error='$($_.Exception.Message)'."
            Write-HydrationLog -Message "  Warning: Icon resolution failed for $DisplayName - $($_.Exception.Message)" -Level Warning
        }

        $configuration = @{
            PackageInformation    = @{
                SetupFile = 'Install-WinGetPackage.ps1'
            }
            Information           = @{
                DisplayName     = $DisplayName
                Description     = New-HydrationDescription -ExistingText ([string]$Template.description)
                Publisher       = if ($packageMetadata.Publisher) { $packageMetadata.Publisher } else { [string]$Template.publisher }
                Developer       = [string]$Template.publisher
                Owner           = [string]$Template.metadata.placeholders.owner
                Notes           = New-WinGetOwnershipNotes -Template $Template -PackageMetadata $packageMetadata
                AppVersion      = [string]$packageMetadata.PackageVersion
                RoleScopeTagIds = @($Template.metadata.placeholders.scopeTagIds)
            }
            Program               = @{
                InstallCommand          = $installCommandLine
                UninstallCommand        = $uninstallCommandLine
                InstallExperience       = [string]$Template.install.experience
                DeviceRestartBehavior   = [string]$Template.install.restartBehavior
                AllowAvailableUninstall = ($Template.uninstall.behavior -eq 'allow')
            }
            RequirementRule       = @{
                MinimumSupportedWindowsRelease = [string]$Template.requirements.minimumSupportedWindowsRelease
                Architecture                   = Get-RequirementArchitecture -Architecture $Template.requirements.architectures
                MinimumFreeDiskSpaceInMB       = $Template.requirements.minimumFreeDiskSpaceInMB
                MinimumMemoryInMB              = $Template.requirements.minimumMemoryInMB
            }
            DetectionRule         = @(Get-WinGetDetectionRules -Template $Template -PackageMetadata $packageMetadata)
            CustomRequirementRule = @()
        }

        $currentStep = 'Create Win32 app payload'
        $payload = New-IntuneWin32AppPayload -Configuration $configuration -PackageFileName ([System.IO.Path]::GetFileName($packagePath)) -SetupFilePath 'Install-WinGetPackage.ps1' -ScriptRootPath $contentRoot -IconBase64 $iconAsset.Base64 -IconMimeType $iconAsset.MimeType
        Write-Debug "Created Win32 app payload for '$DisplayName' with AppVersion='$($payload.appVersion)', Rules=$(@($payload.rules).Count), ScopeTags=$(@($payload.roleScopeTagIds).Count)."

        # A failed or refused SAS renewal, a refused content version, or a rejected commit cannot be retried on the same app.
        # Each app attempt deletes the app, waits until it is gone, and creates a new one from the same payload.
        $policy = Get-IntuneWin32UploadPolicy
        $attemptReasons = [System.Collections.Generic.List[string]]::new()
        for ($attempt = 1; ; $attempt++) {
            $currentStep = 'Create Graph mobile app'
            $createdApp = Invoke-HydrationGraphRequest -Method POST -Create -Uri 'beta/deviceAppManagement/mobileApps' -Body $payload
            $createdAppId = $createdApp.id
            $appsCreated++
            Write-Debug "Created WinGet Win32 app '$DisplayName' in Graph with AppId='$createdAppId' (attempt $attempt of $($policy.appAttempts))."

            $currentStep = 'Publish Win32 app content'
            try {
                $publishResult = Publish-IntuneWin32AppContent -AppId $createdAppId -IntuneWinPath $packagePath -WorkingDirectory $uploadRoot
                break
            } catch {
                if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32ContentAttemptFailed*') {
                    throw
                }
                $attemptFailure = $_
            }

            $reason = [string]$attemptFailure.TargetObject
            $attemptReasons.Add("$attempt=$reason")
            $attemptLine = "  Win32 app attempt: attempt=$attempt/$($policy.appAttempts) reason=$reason appCleanup="
            try {
                Invoke-HydrationGraphRequest -Method DELETE -Uri "beta/deviceAppManagement/mobileApps/$createdAppId" | Out-Null
            } catch {
                Write-Debug "Failed to delete WinGet Win32 app '$DisplayName' with AppId='$createdAppId' after a failed upload. Error='$($_.Exception.Message)'."
                Write-HydrationLog -Message "${attemptLine}failed" -Level Warning
                throw $attemptFailure
            }
            Write-HydrationLog -Message "  CleanupDeleted: $DisplayName" -Level Warning
            Write-HydrationLog -Message "${attemptLine}deleted" -Level Warning
            $deletedAppId = $createdAppId
            $createdAppId = $null

            $attemptList = "Attempts: $($attemptReasons -join ', ')"
            $newAttemptError = {
                param([string]$Message, [string]$ErrorId)
                # A rejected commit is a content state, not an HTTP error, so it has no status to pass on.
                $exception = if ($attemptFailure.Exception -is [Microsoft.PowerShell.Commands.HttpResponseException]) {
                    [Microsoft.PowerShell.Commands.HttpResponseException]::new($Message, [System.Net.Http.HttpResponseMessage]::new($attemptFailure.Exception.Response.StatusCode))
                } else {
                    [System.InvalidOperationException]::new($Message)
                }
                [System.Management.Automation.ErrorRecord]::new($exception, $ErrorId, [System.Management.Automation.ErrorCategory]::InvalidResult, $null)
            }
            if ($attempt -ge $policy.appAttempts) {
                throw (& $newAttemptError "Win32 content upload failed in $attempt of $($policy.appAttempts) app attempts. $attemptList (same-URL retries $(@($policy.sameUrlAuthRetryDelaysMs).Count) per request, one renewUpload per attempt)." 'IntuneWin32AppAttemptsExhausted')
            }

            $currentStep = 'Wait for app removal'
            if (-not (Wait-IntuneWin32AppRemoval -AppId $deletedAppId)) {
                $waitSeconds = ($policy.appRemovalWaitDelaysMs | Measure-Object -Sum).Sum / 1000
                throw (& $newAttemptError "Win32 content upload failed in app attempt $attempt of $($policy.appAttempts) ($reason). The deleted app $deletedAppId was still in the tenant after $waitSeconds s, so no new app was created. $attemptList." 'IntuneWin32AppRemovalTimeout')
            }
        }
        Write-Debug "Published Win32 app content for '$DisplayName'. ContentVersionId='$($publishResult.ContentVersionId)', ContentFileId='$($publishResult.ContentFileId)', UploadedChunkCount=$($publishResult.UploadedChunkCount), PackagePath='$($publishResult.PackagePath)'."
        Write-HydrationLog -Message "  Created: $DisplayName" -Level Info
        return New-HydrationResult -Name $DisplayName -Id $createdAppId -Path $Template.TemplatePath -Type 'WinGetWin32App' -Action 'Created' -Status ([string]$packageMetadata.PackageVersion) -Attempts $appsCreated
    } catch {
        Write-Debug "WinGet import failed for '$DisplayName' during step '$currentStep'. Error='$($_.Exception.Message)'."
        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
        $errorMessage = $errorDetail.Message
        if ($_.FullyQualifiedErrorId -match '^IntuneWin32(AppAttemptsExhausted|AppRemovalTimeout|ContentAttemptFailed)\b') {
            # Get-GraphErrorDetail cuts a message without a Graph body to 100 characters, which drops the attempt list or reason.
            $errorMessage = $_.Exception.Message
        }
        if ($createdAppId) {
            try {
                Invoke-HydrationGraphRequest -Method DELETE -Uri "beta/deviceAppManagement/mobileApps/$createdAppId" | Out-Null
                Write-Debug "Deleted partially created WinGet Win32 app '$DisplayName' with AppId='$createdAppId' during cleanup."
                Write-HydrationLog -Message "  CleanupDeleted: $DisplayName" -Level Warning
            } catch {
                Write-Debug "Failed to delete partially created WinGet Win32 app '$DisplayName' with AppId='$createdAppId' during cleanup. Error='$($_.Exception.Message)'."
                Write-HydrationLog -Message "  CleanupFailed: $DisplayName - $($_.Exception.Message)" -Level Warning
            }
        }

        Write-HydrationLog -Message "  Failed: $DisplayName - $errorMessage" -Level Warning
        return New-HydrationResult -Name $DisplayName -Path $Template.TemplatePath -Type 'WinGetWin32App' -Action 'Failed' -Status $errorMessage -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode -Attempts $appsCreated
    } finally {
        if (Test-Path -Path $stagingRoot) {
            Write-Debug "Removing WinGet staging directory '$stagingRoot' for template '$($Template.templateId)'."
            try {
                Remove-Item -Path $stagingRoot -Recurse -Force -ErrorAction Stop
            } catch {
                Write-Debug "Failed to remove WinGet staging directory '$stagingRoot'. Error='$($_.Exception.Message)'."
            }
        }
    }
}
