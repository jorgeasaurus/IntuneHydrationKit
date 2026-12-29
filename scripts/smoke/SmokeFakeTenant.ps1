# In-process fake Microsoft Graph tenant for the hostile-tenant tests and the offline smoke run.
# Dot-source it, then route Invoke-MgGraphRequest (or Invoke-RestMethod) to Invoke-HostileTenantRequest. Every
# request is recorded, the sub-requests of a $batch one by one. A request the fake does not know is recorded in
# Unhandled and throws, so a caller that swallows the throw still sees it. It also serves the Win32 content
# upload of a mobile app and, like Intune, refuses to delete a compliance script a policy still uses.
# Optional per tenant: Rules (script blocks that may answer a request first) and PageSize (lists come back in
# pages with an @odata.nextLink).

function New-HostileTenant {
    param([string[]]$Collection)

    $tenant = @{
        Collections = @{}
        Requests    = [System.Collections.Generic.List[hashtable]]::new()
        Unhandled   = [System.Collections.Generic.List[string]]::new()
        SeededIds   = [System.Collections.Generic.List[string]]::new()
        NextId      = 0
        # Win32 content of mobile apps: '<app id>/<content version id>' -> files by id
        Content     = @{}
        # Script blocks param($Tenant, $Method, $Path, $Body) that return a response (@{ Status; Body }) or $null.
        Rules       = [System.Collections.Generic.List[scriptblock]]::new()
        PageSize    = 0
    }
    foreach ($path in $Collection) {
        $tenant.Collections[$path] = [System.Collections.Generic.List[hashtable]]::new()
    }
    return $tenant
}

function Add-HostileTenantObject {
    # Adds an object that exists before the run. -Seeded marks it as pre-existing: no write may target it.
    param(
        [hashtable]$Tenant,
        [string]$Collection,
        [hashtable]$Object,
        [switch]$Seeded
    )

    if (-not $Tenant.Collections.ContainsKey($Collection)) {
        $Tenant.Collections[$Collection] = [System.Collections.Generic.List[hashtable]]::new()
    }
    $stored = Copy-HostileTenantValue -Value $Object
    if (-not $stored.ContainsKey('id')) {
        $stored['id'] = "seed-$([guid]::NewGuid().ToString('N'))"
    }
    $Tenant.Collections[$Collection].Add($stored)
    if ($Seeded) {
        $Tenant.SeededIds.Add($stored['id'])
    }
    return $stored['id']
}

function Get-HostileTenantWrite {
    # The recorded writes (every method but GET) whose path or body names one of -Id. A settings catalog body
    # nests deeper than 20 levels, and ConvertTo-Json writes a type name below its depth, so use its maximum.
    param([hashtable]$Tenant, [string[]]$Id)

    return @($Tenant.Requests | Where-Object { $_.Method -ne 'GET' } | Where-Object {
            $reference = "$($_.Path) $($_.Body | ConvertTo-Json -Depth 100 -Compress)"
            @($Id | Where-Object { $reference.Contains($_) }).Count -gt 0
        })
}

function Get-HostileTenantObject {
    param([hashtable]$Tenant, [string]$Id)

    foreach ($collection in $Tenant.Collections.Values) {
        foreach ($item in $collection) {
            if ($item['id'] -eq $Id) {
                return $item
            }
        }
    }
    return $null
}

function Copy-HostileTenantValue {
    param($Value)

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [string]) {
        return $Value | ConvertFrom-Json -AsHashtable
    }
    return $Value | ConvertTo-Json -Depth 50 | ConvertFrom-Json -AsHashtable
}

function New-HostileTenantError {
    param([int]$Status, [string]$Code, [string]$Message = $Code)

    $exception = [System.Exception]::new("Response status code does not indicate success: $Code ($Status).")
    $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]$Status }) -Force
    $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, $Code, 'NotSpecified', $null)
    $errorRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new((@{ error = @{ code = $Code; message = $Message } } | ConvertTo-Json -Compress))
    return $errorRecord
}

function Split-HostileTenantFilter {
    # Splits an OData filter on a keyword (' or ', ' and ') outside quoted strings.
    param([string]$Filter, [string]$Keyword)

    $parts = [System.Collections.Generic.List[string]]::new()
    $inQuote = $false
    $start = 0
    for ($i = 0; $i -lt $Filter.Length; $i++) {
        if ($Filter[$i] -eq "'") {
            $inQuote = -not $inQuote
            continue
        }
        if (-not $inQuote -and $Filter.Length - $i -ge $Keyword.Length -and
            [string]::Compare($Filter.Substring($i, $Keyword.Length), $Keyword, $true) -eq 0) {
            $parts.Add($Filter.Substring($start, $i - $start))
            $start = $i + $Keyword.Length
            $i = $start - 1
        }
    }
    $parts.Add($Filter.Substring($start))
    return $parts.ToArray()
}

function Test-HostileTenantFilterAtom {
    param([hashtable]$Object, [string]$Atom)

    $atom = $Atom.Trim()
    if ($atom -match '^(?i)NOT\s+(.+)$') {
        return -not (Test-HostileTenantFilterAtom -Object $Object -Atom $Matches[1])
    }
    if ($atom -match "^(\w+)/any\(c:c eq '([^']*)'\)$") {
        return @($Object[$Matches[1]]) -contains $Matches[2]
    }
    if ($atom -match "^(\w+) eq '(.*)'$") {
        $expected = $Matches[2] -replace "''", "'"
        return [string]::Equals([string]$Object[$Matches[1]], $expected, [System.StringComparison]::OrdinalIgnoreCase)
    }
    if ($atom -match '^(\w+) eq (true|false)$') {
        return [bool]$Object[$Matches[1]] -eq ($Matches[2] -eq 'true')
    }
    throw "The hostile tenant cannot evaluate the filter '$Atom'."
}

function Test-HostileTenantFilter {
    param([hashtable]$Object, [string]$Filter)

    foreach ($orTerm in (Split-HostileTenantFilter -Filter $Filter -Keyword ' or ')) {
        $allTrue = $true
        foreach ($atom in (Split-HostileTenantFilter -Filter $orTerm -Keyword ' and ')) {
            if (-not (Test-HostileTenantFilterAtom -Object $Object -Atom $atom)) {
                $allTrue = $false
                break
            }
        }
        if ($allTrue) {
            return $true
        }
    }
    return $false
}

function Resolve-HostileTenantTarget {
    # Returns the collection, item or child action a path addresses, or $null when the fake does not know it.
    param([hashtable]$Tenant, [string]$Path)

    if ($Tenant.Collections.ContainsKey($Path)) {
        return @{ Kind = 'Collection'; Collection = $Path }
    }

    $segments = $Path -split '/'
    for ($split = $segments.Count - 1; $split -ge 1; $split--) {
        $collection = $segments[0..($split - 1)] -join '/'
        if (-not $Tenant.Collections.ContainsKey($collection)) {
            continue
        }
        $id = $segments[$split]
        $rest = if ($split + 1 -lt $segments.Count) { $segments[($split + 1)..($segments.Count - 1)] -join '/' } else { '' }
        $kind = if ($rest) { 'Action' } else { 'Item' }
        return @{ Kind = $kind; Collection = $collection; Id = $id; Action = $rest }
    }
    return $null
}

function Invoke-HostileTenantContentCall {
    # The Win32 content upload of a mobile app: content versions, their files, a file's upload state and the commit.
    param([hashtable]$Tenant, [string]$Method, [string]$Uri, [hashtable]$Target)

    $route = $null
    if ($Target.Action -match '^microsoft\.graph\.win32LobApp/contentVersions(?:/(?<version>[^/]+)/files(?:/(?<file>[^/]+)(?<commit>/commit)?)?)?$') {
        $route = $Matches
    }
    $operation = if (-not $route) {
        $null
    } elseif (-not $route['version']) {
        if ($Method -eq 'POST') { 'NewVersion' }
    } elseif (-not $route['file']) {
        if ($Method -eq 'POST') { 'NewFile' }
    } elseif ($route['commit']) {
        if ($Method -eq 'POST') { 'Commit' }
    } elseif ($Method -eq 'GET') {
        'GetFile'
    }
    if (-not $operation) {
        $Tenant.Unhandled.Add("$Method $Uri")
        throw "The hostile tenant does not handle $Method $Uri."
    }

    $notFound = @{ Status = 404; Body = @{ error = @{ code = 'NotFound'; message = "Content of '$($Target.Id)' does not exist." } } }
    if (-not @($Tenant.Collections[$Target.Collection] | Where-Object { $_['id'] -eq $Target.Id })) {
        return $notFound
    }
    $versionKey = "$($Target.Id)/$($route['version'])"
    if ($operation -eq 'NewVersion') {
        # Like Intune, a second content version waits until the app has a committed one.
        $app = @($Tenant.Collections[$Target.Collection] | Where-Object { $_['id'] -eq $Target.Id })[0]
        $hasVersion = @($Tenant.Content.Keys | Where-Object { $_ -like "$($Target.Id)/*" }).Count -gt 0
        if ($hasVersion -and -not $app['committedContentVersion']) {
            return @{ Status = 400; Body = @{ error = @{ code = 'BadRequest'; message = 'The mobile app content cannot be updated before the first content version is committed.' } } }
        }
        $Tenant.NextId++
        $versionId = 'version-{0:d4}' -f $Tenant.NextId
        $Tenant.Content["$($Target.Id)/$versionId"] = @{}
        return @{ Status = 201; Body = @{ id = $versionId } }
    }
    if (-not $Tenant.Content.ContainsKey($versionKey)) {
        return $notFound
    }
    $files = $Tenant.Content[$versionKey]
    if ($operation -eq 'NewFile') {
        $Tenant.NextId++
        $fileId = 'file-{0:d4}' -f $Tenant.NextId
        $files[$fileId] = @{ id = $fileId; uploadState = 'azureStorageUriRequestSuccess'; azureStorageUri = 'https://hostile.blob.core.windows.net/content?sig=hostile' }
        return @{ Status = 201; Body = (Copy-HostileTenantValue -Value $files[$fileId]) }
    }
    if (-not $files.ContainsKey($route['file'])) {
        return $notFound
    }
    if ($operation -eq 'Commit') {
        $files[$route['file']]['uploadState'] = 'commitFileSuccess'
        return @{ Status = 204; Body = $null }
    }
    return @{ Status = 200; Body = (Copy-HostileTenantValue -Value $files[$route['file']]) }
}

function Test-HostileTenantInUse {
    # Intune refuses to delete a compliance script that a compliance policy still uses.
    param([hashtable]$Tenant, [string]$Collection, [string]$Id)

    if ($Collection -ne 'deviceManagement/deviceComplianceScripts') {
        return $false
    }
    foreach ($policy in @($Tenant.Collections['deviceManagement/deviceCompliancePolicies'])) {
        if ($policy -and $policy['deviceCompliancePolicyScript'] -and $policy['deviceCompliancePolicyScript']['deviceComplianceScriptId'] -eq $Id) {
            return $true
        }
    }
    return $false
}

function Invoke-HostileTenantCall {
    param([hashtable]$Tenant, [string]$Method, [string]$Uri, $Body, [bool]$InBatch)

    $relative = $Uri -replace '^https://graph\.microsoft\.com/', '' -replace '^/', '' -replace '^(beta|v1\.0)/', '' -replace '^/', ''
    $relative = $relative -replace "\('([^']+)'\)", '/$1'
    $path, $query = $relative -split '\?', 2
    $filter = if ($query -match '(?:^|&)\$filter=(.*?)(?=&\$|$)') { [uri]::UnescapeDataString($Matches[1]) } else { $null }
    $requestBody = Copy-HostileTenantValue -Value $Body

    $Tenant.Requests.Add(@{ Method = $Method.ToUpperInvariant(); Uri = $Uri; Path = $path; Filter = $filter; Body = $requestBody; InBatch = $InBatch })

    foreach ($rule in $Tenant.Rules) {
        $answer = & $rule $Tenant $Method.ToUpperInvariant() $path $requestBody
        if ($answer) {
            return $answer
        }
    }

    $target = Resolve-HostileTenantTarget -Tenant $Tenant -Path $path
    if ($target -and $target.Kind -eq 'Action' -and $target.Action -like 'microsoft.graph.win32LobApp/*') {
        return Invoke-HostileTenantContentCall -Tenant $Tenant -Method $Method -Uri $Uri -Target $target
    }
    $allowedActions = @('owners/$ref', 'localizedNotificationMessages', 'setEnrollmentTimeDeviceMembershipTarget')
    $handled = $target -and (
        ($target.Kind -eq 'Collection' -and $Method -in @('GET', 'POST')) -or
        ($target.Kind -eq 'Item' -and $Method -in @('GET', 'DELETE', 'PATCH')) -or
        ($target.Kind -eq 'Action' -and $Method -eq 'POST' -and $target.Action -in $allowedActions) -or
        ($target.Kind -eq 'Action' -and $Method -eq 'GET' -and $target.Action -in @('owners', 'retrieveEnrollmentTimeDeviceMembershipTarget'))
    )
    if (-not $handled) {
        $Tenant.Unhandled.Add("$Method $Uri")
        throw "The hostile tenant does not handle $Method $Uri."
    }

    $items = $Tenant.Collections[$target.Collection]
    switch ($target.Kind) {
        'Collection' {
            if ($Method -eq 'GET') {
                $value = @(foreach ($item in $items) {
                        $matched = $true
                        if ($filter) {
                            try {
                                $matched = Test-HostileTenantFilter -Object $item -Filter $filter
                            } catch {
                                $Tenant.Unhandled.Add("$Method $Uri")
                                throw
                            }
                        }
                        if ($matched) { Copy-HostileTenantValue -Value $item }
                    })
                $skip = if ($query -match '(?:^|&)\$skip=(\d+)') { [int]$Matches[1] } else { 0 }
                if ($Tenant.PageSize -gt 0 -and $value.Count -gt $skip + $Tenant.PageSize) {
                    $nextQuery = (@($query -split '&' | Where-Object { $_ -and $_ -notlike '$skip=*' }) + "`$skip=$($skip + $Tenant.PageSize)") -join '&'
                    return @{ Status = 200; Body = @{ value = @($value[$skip..($skip + $Tenant.PageSize - 1)]); '@odata.nextLink' = "https://graph.microsoft.com/beta/$($path)?$nextQuery" } }
                }
                if ($skip -gt 0) {
                    $value = @($value | Select-Object -Skip $skip)
                }
                return @{ Status = 200; Body = @{ value = $value } }
            }

            $Tenant.NextId++
            $created = if ($requestBody) { $requestBody } else { @{} }
            $created['id'] = 'new-{0:d4}' -f $Tenant.NextId
            $items.Add($created)
            return @{ Status = 201; Body = (Copy-HostileTenantValue -Value $created) }
        }
        'Item' {
            $item = $null
            foreach ($candidate in $items) {
                if ($candidate['id'] -eq $target.Id) { $item = $candidate }
            }
            if (-not $item) {
                return @{ Status = 404; Body = @{ error = @{ code = 'NotFound'; message = "Resource '$($target.Id)' does not exist." } } }
            }
            if ($Method -eq 'DELETE') {
                if (Test-HostileTenantInUse -Tenant $Tenant -Collection $target.Collection -Id $target.Id) {
                    return @{ Status = 400; Body = @{ error = @{ code = 'BadRequest'; message = 'The compliance script is in use by a compliance policy.' } } }
                }
                $null = $items.Remove($item)
                return @{ Status = 204; Body = $null }
            }
            if ($Method -eq 'PATCH') {
                foreach ($key in @($requestBody.Keys)) { $item[$key] = $requestBody[$key] }
                return @{ Status = 204; Body = $null }
            }
            return @{ Status = 200; Body = (Copy-HostileTenantValue -Value $item) }
        }
        'Action' {
            if ($target.Action -in @('owners', 'owners/$ref')) {
                $group = @($items | Where-Object { $_['id'] -eq $target.Id })[0]
                if ($Method -eq 'POST') {
                    if ($group) { $group['testOwnerIds'] = @($group['testOwnerIds']) + @("$($requestBody['@odata.id'])" -split '/')[-1] }
                    return @{ Status = 204; Body = $null }
                }
                # The kit adds only service principals as owners, and Graph lists those on beta only.
                $ownerIds = if ($group -and $Uri -match '(^|/)beta/') { @($group['testOwnerIds'] | Where-Object { $_ }) } else { @() }
                return @{ Status = 200; Body = @{ value = @($ownerIds | ForEach-Object { @{ id = $_ } }) } }
            }
            if ($target.Action -eq 'localizedNotificationMessages') {
                return @{ Status = 201; Body = @{ id = "loc-$($target.Id)" } }
            }
            if ($target.Action -eq 'setEnrollmentTimeDeviceMembershipTarget') {
                $policyItem = @($items | Where-Object { $_['id'] -eq $target.Id })[0]
                if ($policyItem -and $requestBody) {
                    $policyItem['enrollmentTimeDeviceMembershipTargets'] = $requestBody['enrollmentTimeDeviceMembershipTargets']
                }
                $statuses = @(foreach ($t in @($requestBody['enrollmentTimeDeviceMembershipTargets'])) {
                        @{ targetId = $t['targetId']; validationSucceeded = $true; targetValidationErrorCode = 'none' }
                    })
                return @{ Status = 200; Body = @{ value = @{ validationSucceeded = $true; enrollmentTimeDeviceMembershipTargetValidationStatuses = $statuses } } }
            }
            if ($target.Action -eq 'retrieveEnrollmentTimeDeviceMembershipTarget') {
                $policyItem = @($items | Where-Object { $_['id'] -eq $target.Id })[0]
                $targets = if ($policyItem) { @($policyItem['enrollmentTimeDeviceMembershipTargets']) } else { @() }
                $statuses = @(foreach ($t in $targets) {
                        @{ targetId = $t['targetId']; validationSucceeded = $true; targetValidationErrorCode = 'none' }
                    })
                return @{ Status = 200; Body = @{ value = @{ validationSucceeded = $true; enrollmentTimeDeviceMembershipTargetValidationStatuses = $statuses } } }
            }
            return @{ Status = 204; Body = $null }
        }
    }
}

function Invoke-HostileTenantRequest {
    # The Invoke-MgGraphRequest stand-in.
    param([hashtable]$Tenant, [string]$Method, [string]$Uri, $Body)

    $path = ($Uri -replace '^https://graph\.microsoft\.com/', '' -replace '^/', '' -replace '^(beta|v1\.0)/', '' -split '\?', 2)[0]
    if ($path -eq '$batch') {
        $batch = Copy-HostileTenantValue -Value $Body
        $responses = @(foreach ($subRequest in $batch['requests']) {
                $response = Invoke-HostileTenantCall -Tenant $Tenant -Method $subRequest['method'] -Uri $subRequest['url'] -Body $subRequest['body'] -InBatch $true
                @{ id = $subRequest['id']; status = $response.Status; body = $response.Body }
            })
        return @{ responses = $responses }
    }

    $response = Invoke-HostileTenantCall -Tenant $Tenant -Method $Method -Uri $Uri -Body $Body -InBatch $false
    if ($response.Status -ge 400) {
        throw (New-HostileTenantError -Status $response.Status -Code $response.Body.error.code -Message $response.Body.error.message)
    }
    return $response.Body
}

function Get-HostileTenantCreate {
    # Every POST among -Requests that created an object in a collection, with the name it was given.
    param([hashtable]$Tenant, [object[]]$Requests)

    return @($Requests | Where-Object { $_.Method -eq 'POST' -and $Tenant.Collections.ContainsKey($_.Path) } | ForEach-Object {
            $name = if ($_.Body['displayName']) { $_.Body['displayName'] } else { $_.Body['name'] }
            [pscustomobject]@{ Path = $_.Path; Name = $name }
        })
}
