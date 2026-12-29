function Test-HydrationCreateResendable {
    <#
    .SYNOPSIS
        Tests whether a create with an unknown outcome may be sent again once the tenant shows the object is absent.
    .DESCRIPTION
        Only HTTP 503, with retries left and a name in the body to look for. The same rule as the web app
        (canResendCreateIfAbsent in lib/graph/client.ts).
    .PARAMETER StatusCode
        HTTP status of the failed create, or $null when Graph gave no response.
    .PARAMETER Body
        Body of the create.
    .PARAMETER RetriesUsed
        Number of retries before this error.
    .PARAMETER MaxRetries
        Retries allowed after the first attempt.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [Nullable[int]]$StatusCode,

        [Parameter()]
        [AllowNull()]
        [object]$Body,

        [Parameter(Mandatory)]
        [int]$RetriesUsed,

        [Parameter(Mandatory)]
        [int]$MaxRetries
    )

    return $StatusCode -eq 503 -and $RetriesUsed -lt $MaxRetries -and $null -ne (Get-HydrationCreateName -Body $Body)
}
