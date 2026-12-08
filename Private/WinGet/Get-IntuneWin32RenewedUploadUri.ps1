function Get-IntuneWin32RenewedUploadUri {
    <#
    .SYNOPSIS
        Renews the Azure Storage upload URI for a Win32 content file.
    .DESCRIPTION
        Posts renewUpload and waits for azureStorageUriRenewalSuccess. When Intune reports
        azureStorageUriRenewalFailed, or returns the rejected URI again, the renewal is tried again
        with the backoff from Get-IntuneWin32UploadPolicy.
    .PARAMETER AppId
        Target Intune app identifier.
    .PARAMETER ContentVersionId
        Content version identifier.
    .PARAMETER ContentFileId
        Content file identifier.
    .PARAMETER ContentFileUri
        Base Graph URI for content files under the content version.
    .PARAMETER RejectedUploadUri
        Upload URI that Azure Storage refused.
    .PARAMETER TimeoutSeconds
        Timeout used when waiting for renewal success state.
    .OUTPUTS
        System.String
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$AppId,

        [Parameter(Mandatory)]
        [string]$ContentVersionId,

        [Parameter(Mandatory)]
        [string]$ContentFileId,

        [Parameter(Mandatory)]
        [string]$ContentFileUri,

        [Parameter(Mandatory)]
        [string]$RejectedUploadUri,

        [Parameter(Mandatory)]
        [int]$TimeoutSeconds
    )

    $policy = Get-IntuneWin32UploadPolicy
    $fileUri = "$ContentFileUri/$ContentFileId"
    $settlePollMs = 2000
    $lastState = ''

    for ($attempt = 1; $attempt -le $policy.renewalAttempts; $attempt++) {
        if ($attempt -gt 1) {
            Start-Sleep -Milliseconds $policy.renewalBackoffMs[$attempt - 2]
        }

        $snapshot = Invoke-HydrationGraphRequest -Method GET -Uri $fileUri
        Write-Debug "Renewing Azure Storage upload URI for content file '$ContentFileId' (attempt $attempt of $($policy.renewalAttempts))."
        Invoke-HydrationGraphRequest -Method POST -Uri "$fileUri/renewUpload" -Body @{} | Out-Null

        # A file read right after renewUpload can still show the previous attempt's failure.
        $stateChanged = $false
        for ($settledMs = 0; $settledMs -lt $policy.renewalSettleMs; $settledMs += $settlePollMs) {
            $current = Invoke-HydrationGraphRequest -Method GET -Uri $fileUri
            if ($current.uploadState -cne $snapshot.uploadState -or $current.azureStorageUri -cne $snapshot.azureStorageUri) {
                $stateChanged = $true
                break
            }
            Start-Sleep -Milliseconds $settlePollMs
        }

        try {
            $renewedFileInfo = Wait-IntuneWin32ContentState -AppId $AppId -ContentVersionId $ContentVersionId -FileId $ContentFileId -DesiredState 'azureStorageUriRenewalSuccess' -PollIntervalSeconds 2 -TimeoutSeconds $TimeoutSeconds
        } catch {
            if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32ContentTerminalState*' -or $_.TargetObject -cne $policy.retryableRenewalState) {
                throw
            }

            $lastState = $_.TargetObject
            Write-HydrationLog -Message "  Win32 upload renewal: attempt=$attempt/$($policy.renewalAttempts) state=$lastState stateChanged=$stateChanged" -Level Warning
            continue
        }

        if ($renewedFileInfo.azureStorageUri -ceq $RejectedUploadUri) {
            $lastState = $renewedFileInfo.uploadState
            Write-HydrationLog -Message "  Win32 upload renewal: attempt=$attempt/$($policy.renewalAttempts) state=$lastState stateChanged=$stateChanged reason=unchangedUri" -Level Warning
            continue
        }

        return $renewedFileInfo.azureStorageUri
    }

    $message = "Last upload state '$lastState' after $($policy.renewalAttempts) of $($policy.renewalAttempts) renewal attempts"
    $errorRecord = [System.Management.Automation.ErrorRecord]::new(
        [System.InvalidOperationException]::new($message),
        'IntuneWin32UploadRenewalExhausted',
        [System.Management.Automation.ErrorCategory]::InvalidResult,
        $lastState
    )
    $PSCmdlet.ThrowTerminatingError($errorRecord)
}
