function Get-IntuneWinUploadUriDiagnostic {
    <#
    .SYNOPSIS
        Returns the fields of an Azure Storage upload URL that are safe to log.
    .DESCRIPTION
        Builds the result from an allowlist: the host and the SAS values sv, st, se and sp. The
        signature, the path and the raw query string are never returned.
    .PARAMETER Uri
        Azure Storage upload URL with a SAS query string.
    .PARAMETER Now
        Time used for sasExpiresInSeconds.
    .OUTPUTS
        System.Collections.Specialized.OrderedDictionary
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Uri,

        [Parameter()]
        [datetimeoffset]$Now = [datetimeoffset]::UtcNow
    )

    $diagnostic = [ordered]@{ host = ''; sv = ''; st = ''; se = ''; sp = ''; sasExpiresInSeconds = '' }
    $parsedUri = $null
    if (-not [System.Uri]::TryCreate($Uri, [System.UriKind]::Absolute, [ref]$parsedUri)) {
        return $diagnostic
    }

    $diagnostic.host = $parsedUri.Host
    $query = [System.Web.HttpUtility]::ParseQueryString($parsedUri.Query)
    foreach ($name in 'sv', 'st', 'se', 'sp') {
        $diagnostic[$name] = [string]$query[$name]
    }

    $expiry = [datetimeoffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal
    if ([datetimeoffset]::TryParse($diagnostic.se, [cultureinfo]::InvariantCulture, $styles, [ref]$expiry)) {
        $diagnostic.sasExpiresInSeconds = [int64][Math]::Floor(($expiry - $Now).TotalSeconds)
    }

    return $diagnostic
}
