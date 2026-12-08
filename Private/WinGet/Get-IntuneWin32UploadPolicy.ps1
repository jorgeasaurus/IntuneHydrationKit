function Get-IntuneWin32UploadPolicy {
    <#
    .SYNOPSIS
        Returns the retry and renewal policy for Win32 content uploads to Azure Storage.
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
        terminalStateSuffixes   = @('Failed', 'TimedOut')
        retryableRenewalState   = 'azureStorageUriRenewalFailed'
        sameUrlAuthRetries      = 1
        sameUrlAuthRetryDelayMs = 2000
        renewalAttempts         = 3
        renewalBackoffMs        = @(2000, 4000)
        renewalSettleMs         = 10000
        renewalCyclesPerFile    = 2
    }
}
