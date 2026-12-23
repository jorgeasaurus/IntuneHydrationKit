function New-HydrationLookupFailedResult {
    <#
    .SYNOPSIS
        Returns the Failed result for an item or endpoint whose existing objects could not be read.
    .DESCRIPTION
        In create mode, a failed list or lookup says nothing about whether the object exists; creating
        it anyway would duplicate everything a previous run imported, so the item fails and a rerun picks it up.
        In delete mode (-Delete), a failed list means matching objects could not be enumerated or deleted,
        so the endpoint fails instead of reporting a clean zero-failure run.
    .PARAMETER Name
        Display name of the item or endpoint that could not be checked.
    .PARAMETER Path
        Full path of the template file.
    .PARAMETER Type
        Result type of the importer.
    .PARAMETER Delete
        Emit a delete-mode list-failure result instead of a create-mode duplicate-avoidance result.
    .PARAMETER ErrorRecord
        Optional Graph error record to extract message, HTTP status, and error code from in delete mode.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Type,

        [Parameter()]
        [switch]$Delete,

        [Parameter()]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $resultParams = @{
        Name   = $Name
        Type   = $Type
        Action = 'Failed'
    }
    if ($Path) {
        $resultParams['Path'] = $Path
    }

    if ($Delete) {
        $status = 'Existing objects could not be read; delete incomplete'
        if ($ErrorRecord) {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $ErrorRecord
            if ($errorDetail.Message) {
                $status = "Existing objects could not be read; delete incomplete ($($errorDetail.Message))"
            }
            if ($errorDetail.HttpStatus) {
                $resultParams['HttpStatus'] = $errorDetail.HttpStatus
            }
            if ($errorDetail.ErrorCode) {
                $resultParams['ErrorCode'] = $errorDetail.ErrorCode
            }
        }
    } else {
        $status = 'Existing objects could not be read; not created to avoid a duplicate'
    }

    $resultParams['Status'] = $status
    Write-HydrationLog -Message "  Failed: $Name - $status" -Level Warning
    return New-HydrationResult @resultParams
}
