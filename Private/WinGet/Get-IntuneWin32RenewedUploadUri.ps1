function Get-IntuneWin32RenewedUploadUri {
    <#
    .SYNOPSIS
        Renews the Azure Storage upload URI for a Win32 content file.
    .DESCRIPTION
        Posts renewUpload once and waits for azureStorageUriRenewalSuccess. When Intune refuses the
        renewal (HTTP 400 with the policy's renewalRefusedMessage), reports a terminal state, or
        returns the rejected URI again, it throws IntuneWin32UploadRenewalFailed with the reason in
        TargetObject, so the import can delete the app and create a new one.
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
    $newRenewalFailed = {
        param([string]$Reason, [string]$Message)
        [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new($Message),
            'IntuneWin32UploadRenewalFailed',
            [System.Management.Automation.ErrorCategory]::InvalidResult,
            $Reason
        )
    }

    Write-Debug "Renewing Azure Storage upload URI for content file '$ContentFileId'."
    $invokeRenewPost = {
        try {
            Invoke-HydrationGraphRequest -Method POST -Uri "$fileUri/renewUpload" -Body @{} | Out-Null
        } catch {
            $detail = Get-GraphErrorDetail -ErrorRecord $_
            if ($detail.HttpStatus -eq 400 -and "$($_.ErrorDetails.Message) $($_.Exception.Message) $($detail.Message)" -like "*$($policy.renewalRefusedMessage)*") {
                $PSCmdlet.ThrowTerminatingError((& $newRenewalFailed 'renewalRefused' "Intune refused renewUpload for content file '$ContentFileId': $($detail.Message)"))
            }
            throw
        }
    }

    $maxRenewPostAttempts = 2
    for ($postAttempt = 0; $postAttempt -lt $maxRenewPostAttempts; $postAttempt++) {
        try {
            & $invokeRenewPost
            break
        } catch {
            $originalError = $_
            $detail = Get-GraphErrorDetail -ErrorRecord $originalError
            if ($null -eq $detail.HttpStatus -or $detail.HttpStatus -lt 500 -or $detail.HttpStatus -ge 600) {
                throw
            }

            # Check server-side uploadState after an indeterminate 5xx: if the renewal already
            # started or finished, wait for it instead of posting again and triggering renewalRefused.
            $currentFile = $null
            try {
                $currentFile = Invoke-HydrationGraphRequest -Method GET -Uri $fileUri
            } catch {
                Write-Debug "Could not inspect content file '$ContentFileId' after renewUpload HTTP $($detail.HttpStatus): $($_.Exception.Message)"
            }

            $currentState = if ($currentFile) { [string]$currentFile.uploadState } else { '' }
            $currentUri = if ($currentFile) { [string]$currentFile.azureStorageUri } else { '' }

            if ($currentState -eq 'azureStorageUriRenewalPending' -or
                ($currentState -eq 'azureStorageUriRenewalSuccess' -and -not [string]::IsNullOrWhiteSpace($currentUri) -and $currentUri -cne $RejectedUploadUri)) {
                Write-Verbose "renewUpload returned HTTP $($detail.HttpStatus) for '$ContentFileId', but uploadState is already '$currentState'; waiting for completion."
                break
            }

            if (@($policy.terminalStateSuffixes | Where-Object { $currentState -like "*$_" }).Count -gt 0) {
                $PSCmdlet.ThrowTerminatingError((& $newRenewalFailed $currentState "Intune content file '$ContentFileId' entered terminal state '$currentState' after renewUpload HTTP $($detail.HttpStatus)."))
            }

            $canRetry = $postAttempt -eq 0 -and (
                $currentState -eq 'azureStorageUriRequestSuccess' -or
                ($currentState -eq 'azureStorageUriRenewalSuccess' -and $currentUri -ceq $RejectedUploadUri)
            )
            if ($canRetry) {
                Write-Verbose "renewUpload returned HTTP $($detail.HttpStatus) for '$ContentFileId' and uploadState is still '$currentState'; retrying renewUpload once."
                continue
            }

            throw $originalError
        }
    }

    try {
        $renewedFileInfo = Wait-IntuneWin32ContentState -AppId $AppId -ContentVersionId $ContentVersionId -FileId $ContentFileId -DesiredState 'azureStorageUriRenewalSuccess' -PollIntervalSeconds 2 -TimeoutSeconds $TimeoutSeconds
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'IntuneWin32ContentTerminalState*') {
            throw
        }
        $PSCmdlet.ThrowTerminatingError((& $newRenewalFailed $_.TargetObject $_.Exception.Message))
    }

    if ($renewedFileInfo.azureStorageUri -ceq $RejectedUploadUri) {
        $PSCmdlet.ThrowTerminatingError((& $newRenewalFailed 'unchangedUri' "Intune renewed content file '$ContentFileId' with the rejected upload URI."))
    }

    return $renewedFileInfo.azureStorageUri
}
