function Resolve-HydrationMissingGroupExistence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$MissingRequest,

        [Parameter(Mandatory)]
        [string]$ResultTypeName
    )

    $groupDef = $MissingRequest.Item
    Write-Warning "Missing batch existence response for '$($groupDef.displayName)' - retrying directly"

    $lookup = $null
    try {
        $lookupResponse = Invoke-HydrationGraphRequest -Method GET -Uri "beta$($MissingRequest.Request.url)" -NoRetry -ErrorAction Stop
        $matchingGroup = Select-HydrationGroupLookupMatch -LookupResult $lookupResponse -GroupDefinition $groupDef
        $lookup = if ($matchingGroup) {
            New-HydrationLookupResult -Kind Found -Item $matchingGroup
        } else {
            New-HydrationLookupResult -Kind NotFound -QueriedName $groupDef.displayName
        }
    } catch {
        $errorMessage = Get-GraphErrorMessage -ErrorRecord $_
        $statusCode = Get-GraphStatusCode -ErrorRecord $_
        Write-Warning "  Failed to check existence of '$($groupDef.displayName)': $errorMessage"
        $lookup = New-HydrationLookupResult -Kind Failed -QueriedName $groupDef.displayName -Message $errorMessage -HttpStatus $statusCode
    }

    # exhaustive: LookupResult
    switch ($lookup.Kind) {
        'Found' {
            return [pscustomobject]@{
                ExistingGroup = $lookup.Item
                GroupToCreate = $null
                Result        = $null
            }
        }
        'NotFound' {
            return [pscustomobject]@{
                ExistingGroup = $null
                GroupToCreate = $groupDef
                Result        = $null
            }
        }
        'Failed' {
            return [pscustomobject]@{
                ExistingGroup = $null
                GroupToCreate = $null
                Result        = New-HydrationResult -Type $ResultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $lookup.HttpStatus -Action 'Failed' -Status "Existence check failed: $($lookup.Message)"
            }
        }
        default {
            throw "Unsupported LookupResult kind: '$($lookup.Kind)'."
        }
    }
}
