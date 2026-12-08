function Wait-IntuneWin32AppRemoval {
    <#
    .SYNOPSIS
        Waits until a deleted Win32 app is gone from Intune.
    .DESCRIPTION
        For each delay in the upload policy's appRemovalWaitDelaysMs: sleeps, then GETs the app. When the GET
        answers not found (404, or 400 ResourceNotFound), reads the app list and returns $true if the id is
        absent. Any other GET error is rethrown. Returns $false after the last delay.
    .PARAMETER AppId
        Id of the deleted app.
    .OUTPUTS
        System.Boolean
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$AppId
    )

    $noNames = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($delayMs in (Get-IntuneWin32UploadPolicy).appRemovalWaitDelaysMs) {
        Start-Sleep -Milliseconds $delayMs
        try {
            $null = Invoke-HydrationGraphRequest -Method GET -Uri "beta/deviceAppManagement/mobileApps/$AppId"
            Write-Debug "Deleted Win32 app '$AppId' is still readable."
            continue
        } catch {
            $detail = Get-GraphErrorDetail -ErrorRecord $_
            $notFound = $detail.HttpStatus -eq 404 -or ($detail.HttpStatus -eq 400 -and "$($detail.ErrorCode) $($_.ErrorDetails.Message)" -like '*ResourceNotFound*')
            if (-not $notFound) {
                throw
            }
        }

        if ((Get-ExistingWinGetApps -KnownTemplateNames $noNames).Items.Id -notcontains $AppId) {
            return $true
        }
        Write-Debug "Deleted Win32 app '$AppId' is still in the app list."
    }
    return $false
}
