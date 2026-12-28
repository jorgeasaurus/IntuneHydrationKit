function Get-ExistingWinGetApps {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames
    )

    $hasProperty = {
        param(
            [object]$Target,
            [string]$Name
        )

        if ($null -eq $Target) {
            return $false
        }

        if ($Target -is [System.Collections.IDictionary]) {
            return $Target.Contains($Name)
        }

        return $null -ne $Target.PSObject.Properties[$Name]
    }

    $apps = [System.Collections.Generic.List[object]]::new()
    $appLookup = New-HydrationNameTable
    $listUri = "beta/deviceAppManagement/mobileApps?`$select=id,displayName,description,notes,publishingState,createdDateTime,lastModifiedDateTime"
    $visitedUris = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $pageCount = 0
    $maxPages = 1000

    do {
        $pageCount++
        if ($pageCount -gt $maxPages) {
            throw "Graph pagination exceeded the maximum page limit of $maxPages while listing mobile apps."
        }
        if (-not $visitedUris.Add($listUri)) {
            throw 'Graph pagination returned a repeated nextLink while listing mobile apps.'
        }

        $response = Invoke-HydrationGraphRequest -Method GET -Uri $listUri
        foreach ($existingApp in @($response.value)) {
            $appToEvaluate = $existingApp
            $appName = [string]$existingApp.displayName
            $isPotentialMatch = Test-HydrationMobileAppNameInSet -DisplayName $appName -NameSet $KnownTemplateNames
            $fetchedFullDetails = $false
            $fullLookupFailed = $false

            if ($isPotentialMatch -and [string]::IsNullOrWhiteSpace($existingApp.description) -and [string]::IsNullOrWhiteSpace($existingApp.notes)) {
                try {
                    $fullApp = Invoke-HydrationGraphRequest -Method GET -Uri "beta/deviceAppManagement/mobileApps/$($existingApp.id)"
                    if ($fullApp -and $fullApp.id) {
                        $appToEvaluate = $fullApp
                        $fetchedFullDetails = $true
                    }
                } catch {
                    if (Test-GraphResourceNotFound -ErrorRecord $_) {
                        Write-Verbose "Skipping stale mobile app list entry '$appName' ($($existingApp.id)) that returned not found."
                        continue
                    }
                    $fullLookupFailed = $true
                    Write-Verbose "Could not retrieve full details for app '$appName': $($_.Exception.Message)"
                }
            }

            $isOwned = Test-IntuneWinGetAppOwnership -Description $appToEvaluate.description -Notes $appToEvaluate.notes -ObjectName $appName

            # Confirm committedContentVersion when Graph reports notPublished so a lagging publishingState
            # never triggers replacement of an already-committed app.
            if ($isPotentialMatch -and $isOwned -and -not $fetchedFullDetails -and
                [string]$appToEvaluate.publishingState -eq 'notPublished' -and
                -not (& $hasProperty $appToEvaluate 'committedContentVersion')) {
                try {
                    $fullApp = Invoke-HydrationGraphRequest -Method GET -Uri "beta/deviceAppManagement/mobileApps/$($existingApp.id)"
                    if ($fullApp -and $fullApp.id) {
                        $appToEvaluate = $fullApp
                        $fetchedFullDetails = $true
                    }
                } catch {
                    if (Test-GraphResourceNotFound -ErrorRecord $_) {
                        Write-Verbose "Skipping stale mobile app list entry '$appName' ($($existingApp.id)) that returned not found."
                        continue
                    }
                    $fullLookupFailed = $true
                    Write-Verbose "Could not verify committedContentVersion for '$appName' ($($existingApp.id)): $($_.Exception.Message)"
                }
            }

            $publishingState = [string]$appToEvaluate.publishingState
            $hasCommittedVersionProperty = & $hasProperty $appToEvaluate 'committedContentVersion'
            $committedContentVersion = if ($hasCommittedVersionProperty) { [string]$appToEvaluate.committedContentVersion } else { '' }
            $odataType = [string]$appToEvaluate.'@odata.type'

            $isIncomplete = $false
            if (-not $fullLookupFailed -and [string]::IsNullOrWhiteSpace($committedContentVersion)) {
                if ($publishingState -eq 'notPublished') {
                    $isIncomplete = $true
                } elseif ($hasCommittedVersionProperty -and $publishingState -notin @('published', 'processing')) {
                    $isIncomplete = $true
                } elseif ($odataType -eq '#microsoft.graph.win32LobApp' -and [string]::IsNullOrWhiteSpace($publishingState)) {
                    $isIncomplete = $true
                }
            }

            $lastModifiedUtc = $null
            foreach ($timestampCandidate in @($appToEvaluate.lastModifiedDateTime, $appToEvaluate.createdDateTime, $existingApp.lastModifiedDateTime, $existingApp.createdDateTime)) {
                if ($null -eq $timestampCandidate) {
                    continue
                }
                if ($timestampCandidate -is [System.DateTimeOffset]) {
                    $lastModifiedUtc = $timestampCandidate.ToUniversalTime()
                    break
                }
                if ($timestampCandidate -is [System.DateTime]) {
                    $utcDateTime = if ($timestampCandidate.Kind -eq [System.DateTimeKind]::Unspecified) {
                        [System.DateTime]::SpecifyKind($timestampCandidate, [System.DateTimeKind]::Utc)
                    } else {
                        $timestampCandidate.ToUniversalTime()
                    }
                    $lastModifiedUtc = [System.DateTimeOffset]::new($utcDateTime)
                    break
                }
                $parsedTimestamp = [System.DateTimeOffset]::MinValue
                if ([System.DateTimeOffset]::TryParse(
                        [string]$timestampCandidate,
                        [System.Globalization.CultureInfo]::InvariantCulture,
                        ([System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal),
                        [ref]$parsedTimestamp
                    )) {
                    $lastModifiedUtc = $parsedTimestamp
                    break
                }
            }

            $appRecord = [PSCustomObject]@{
                Id                   = $appToEvaluate.id
                DisplayName          = $appName
                Description          = [string]$appToEvaluate.description
                Notes                = [string]$appToEvaluate.notes
                IsOwned              = $isOwned
                IsIncomplete         = $isIncomplete
                VerificationFailed   = $fullLookupFailed
                LastModifiedDateTime = $lastModifiedUtc
            }

            $apps.Add($appRecord)

            if (-not [string]::IsNullOrWhiteSpace($appRecord.DisplayName)) {
                if (-not $appLookup.ContainsKey($appRecord.DisplayName)) {
                    $appLookup[$appRecord.DisplayName] = $appRecord
                } elseif ($appRecord.IsOwned -and -not $appLookup[$appRecord.DisplayName].IsOwned) {
                    $appLookup[$appRecord.DisplayName] = $appRecord
                } elseif ($appRecord.IsOwned -and $appLookup[$appRecord.DisplayName].IsOwned -and $appLookup[$appRecord.DisplayName].IsIncomplete -and -not $appRecord.IsIncomplete) {
                    $appLookup[$appRecord.DisplayName] = $appRecord
                }
            }
        }

        $listUri = $response.'@odata.nextLink'
    } while ($listUri)

    return [PSCustomObject]@{
        Items  = @($apps)
        Lookup = $appLookup
    }
}
