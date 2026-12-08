function Get-IntuneWin32UploadPolicy {
    <#
    .SYNOPSIS
        Returns the retry policy for Win32 content uploads to Azure Storage.
    .DESCRIPTION
        The module and the web app share this policy. scripts/Update-TemplateCatalogManifest.ps1
        publishes it as win32Upload in Templates/catalog.manifest.json.
    .OUTPUTS
        System.Collections.Specialized.OrderedDictionary
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    return [ordered]@{
        terminalStateSuffixes      = @('Failed', 'TimedOut')
        sameUrlAuthRetries         = 1
        sameUrlAuthRetryDelayMs    = 2000
        appAttempts                = 3
        appRemovalWaitDelaysMs     = @(2000, 4000, 8000, 16000, 30000)
        renewalRefusedMessage      = 'SAS renewal can not be started'
        contentNotCommittedMessage = 'cannot be updated before the first content version is committed'
    }
}
