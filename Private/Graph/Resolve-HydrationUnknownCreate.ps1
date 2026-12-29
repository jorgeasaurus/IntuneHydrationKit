function Resolve-HydrationUnknownCreate {
    <#
    .SYNOPSIS
        Reads the tenant to decide what to do with creates whose outcome is unknown.
    .DESCRIPTION
        After a 5xx response or a lost response, Graph may have created the object anyway. This function looks for
        each object by the name in its body and returns one decision per create:
        - Recovered: the object exists. Object holds it.
        - Resend: the object is absent and the create may be sent again (see Test-HydrationCreateResendable).
        - Fail: do not send the create again. Note says why.

        A resend is safe only when the caller waited the retry backoff BEFORE this call and sends the create right
        after it. A read before the wait can miss an object that appears during the wait. The function also waits
        before each of its two reads, because a new object can take some seconds to appear in its collection.

        A user's own object can have the same name. An object of another @odata.type, or with a description or notes
        without the hydration marker that the body has, is not the created one. Groups are read with a name filter,
        and only a group with the exact name and the marker matches. Other collections are read in full, because
        Intune does not filter reliably. The same rule as the web app (decideUnknownCreate and findCreatedObjects
        in lib/graph/client.ts).
    .PARAMETER Uri
        Graph URI of the collection that the creates were sent to, for example beta/deviceManagement/configurationPolicies.
    .PARAMETER Creates
        One object per create, with Body and StatusCode ($null when Graph gave no response).
    .PARAMETER RetriesUsed
        Number of retries before these errors.
    .PARAMETER MaxRetries
        Retries allowed after the first attempt.
    .OUTPUTS
        PSCustomObject with Action, Object and Note, in the order of Creates.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [object[]]$Creates,

        [Parameter(Mandatory)]
        [int]$RetriesUsed,

        [Parameter(Mandatory)]
        [int]$MaxRetries
    )

    function Test-CreatedObject {
        param(
            [Parameter(Mandatory)]
            [object]$TenantObject,

            [Parameter(Mandatory)]
            [object]$Lookup
        )

        $tenantName = $TenantObject.($Lookup.Name.Property)
        $isNameMatch = if ($caseSensitive) { $tenantName -ceq $Lookup.Name.Value } else { $tenantName -eq $Lookup.Name.Value }
        if (-not $isNameMatch -or -not $TenantObject.id) { return $false }

        $sentType = $Lookup.Content.'@odata.type'
        $tenantType = $TenantObject.'@odata.type'
        if ($sentType -and $tenantType -and $sentType -ne $tenantType) { return $false }

        if (Test-HydrationKitObject -Description $TenantObject.description -Notes $TenantObject.notes) { return $true }
        if ($isGroupCollection) { return $false }
        # A list can leave the text out. Only a text without the marker proves that the object is another one.
        $isSentTagged = Test-HydrationKitObject -Description $Lookup.Content.description -Notes $Lookup.Content.notes
        return -not ($isSentTagged -and ($TenantObject.description -or $TenantObject.notes))
    }

    $verifyReadDelaysSeconds = @(3, 5)
    $isGroupCollection = $Uri -match '^/?(beta|v1\.0)/groups$'
    $caseSensitive = $isGroupCollection -or $script:StrictImportPrefix -eq $true

    $lookups = @(foreach ($create in $Creates) {
            $name = Get-HydrationCreateName -Body $create.Body
            $content = if ($name -and $create.Body -is [string]) { $create.Body | ConvertFrom-Json } else { $create.Body }
            [pscustomobject]@{ Create = $create; Name = $name; Content = $content; Found = $null }
        })
    $named = @($lookups | Where-Object { $null -ne $_.Name })

    $tenantRead = $false
    if ($named.Count -gt 0) {
        try {
            foreach ($delaySeconds in $verifyReadDelaysSeconds) {
                $missing = @($named | Where-Object { $null -eq $_.Found })
                if ($missing.Count -eq 0) { break }
                Start-Sleep -Seconds $delaySeconds

                $tenantObjects = if ($isGroupCollection) {
                    foreach ($lookup in $missing) {
                        $filter = [System.Uri]::EscapeDataString("displayName eq '$($lookup.Name.Value -replace "'", "''")'")
                        Get-GraphPagedResults -Uri "${Uri}?`$filter=$filter&`$select=id,displayName,description" | ForEach-Object { $_ }
                    }
                } else {
                    Get-GraphPagedResults -Uri $Uri | ForEach-Object { $_ }
                }

                foreach ($lookup in $missing) {
                    foreach ($tenantObject in $tenantObjects) {
                        if (Test-CreatedObject -TenantObject $tenantObject -Lookup $lookup) {
                            $lookup.Found = $tenantObject
                            break
                        }
                    }
                }
            }
            $tenantRead = $true
        } catch {
            Write-Verbose "Could not read '$Uri' to verify creates: $($_.Exception.Message)"
        }
    }

    foreach ($lookup in $lookups) {
        $create = $lookup.Create
        $action = 'Fail'
        $note = $null
        if ($lookup.Found) {
            $action = 'Recovered'
        } elseif ($null -eq $lookup.Name) {
            $note = 'Outcome unknown. The object has no name to look for in the tenant, so the request was not sent again. Check the tenant before you run the hydration again.'
        } elseif (-not $tenantRead) {
            $note = 'Outcome unknown. The tenant could not be read to verify the result, so the request was not sent again. Run the hydration again to verify.'
        } elseif (Test-HydrationCreateResendable -StatusCode $create.StatusCode -Body $create.Body -RetriesUsed $RetriesUsed -MaxRetries $MaxRetries) {
            $action = 'Resend'
        } else {
            $note = 'Outcome unknown. The object was not found in the tenant after the error, so the request was not sent again. Run the hydration again to create it.'
        }
        [pscustomobject]@{ Action = $action; Object = $lookup.Found; Note = $note }
    }
}
