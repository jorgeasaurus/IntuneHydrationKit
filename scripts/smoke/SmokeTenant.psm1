<#
.SYNOPSIS
    Graph helpers of the smoke harness: the fixed list of collections the tools write to, list and
    single-request calls with an app-only token, and the case-exact smoke-name test.
.DESCRIPTION
    Every call goes through Invoke-SmokeGraphRequest. It sends the token as a SecureString, retries 429
    and 5xx, and refuses every request other than GET while $env:SMOKE_GRAPH_READ_ONLY is 'true' (the
    workflow sets it for the inventory and dry-run modes). Get-SmokeGraphList follows @odata.nextLink only
    on the Graph host it started from.
#>

Set-StrictMode -Version Latest

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'SmokeCommon.psm1')

$script:GraphHelperDir = Join-Path -Path $PSScriptRoot -ChildPath '../../Private/Graph'
foreach ($helperName in @(
        'Get-GraphStatusCode.ps1'
        'Resolve-GraphErrorRecord.ps1'
        'Get-GraphErrorMessage.ps1'
        'Get-GraphErrorDetail.ps1'
        'Test-GraphResourceNotFound.ps1'
    )) {
    . (Join-Path -Path $script:GraphHelperDir -ChildPath $helperName)
}

# Every collection either tool can write to, in the order the sweeper deletes: dependents first, groups last.
# Name is the property that holds the object name; Modified the last-change timestamp, if the type has one.
$script:SmokeCollections = @(
    [ordered]@{ Path = 'deviceManagement/deviceCompliancePolicies'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/compliancePolicies'; Name = 'name'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/deviceComplianceScripts'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/configurationPolicies'; Name = 'name'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/deviceConfigurations'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/groupPolicyConfigurations'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/intents'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/windowsDriverUpdateProfiles'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/windowsFeatureUpdateProfiles'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/windowsQualityUpdatePolicies'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'identity/conditionalAccess/policies'; Name = 'displayName'; Modified = 'modifiedDateTime' }
    [ordered]@{ Path = 'deviceAppManagement/iosManagedAppProtections'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceAppManagement/androidManagedAppProtections'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceAppManagement/mobileApps'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/deviceHealthScripts'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/windowsAutopilotDeploymentProfiles'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/deviceEnrollmentConfigurations'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/notificationMessageTemplates'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'deviceManagement/assignmentFilters'; Name = 'displayName'; Modified = 'lastModifiedDateTime' }
    [ordered]@{ Path = 'groups'; Name = 'displayName'; Modified = $null }
)

# The application permissions the smoke app is consented for (plan section 2). The guard requires all of them.
$script:SmokeRequiredRoles = @(
    'Organization.Read.All'
    'Group.ReadWrite.All'
    'Application.Read.All'
    'Policy.Read.All'
    'Policy.ReadWrite.ConditionalAccess'
    'DeviceManagementConfiguration.ReadWrite.All'
    'DeviceManagementServiceConfig.ReadWrite.All'
    'DeviceManagementScripts.ReadWrite.All'
    'DeviceManagementApps.ReadWrite.All'
)

# Collections a tenant without the licence cannot read: Graph answers 400, 403 or 404. Every other collection must be
# readable, so any failure to list it is an error, never an empty or skipped collection.
$script:SmokeLicensedCollections = @{
    'deviceManagement/deviceHealthScripts'          = 'Windows Enterprise E3 or E5 (proactive remediations)'
    'deviceManagement/windowsDriverUpdateProfiles'  = 'a Windows driver update licence'
    'deviceManagement/windowsFeatureUpdateProfiles' = 'a Windows Autopatch licence'
    'deviceManagement/windowsQualityUpdatePolicies' = 'a Windows Autopatch licence'
}

# Properties the inventory records besides id, name and the timestamp, per collection.
$script:SmokeExtraProperties = @{
    'identity/conditionalAccess/policies' = @('state')
    'deviceAppManagement/mobileApps'      = @('committedContentVersion', 'size')
}

function Get-SmokeCollection {
    <#
    .SYNOPSIS
        Returns the collections the tools can write to, in sweep order. Each has Path, Name, Modified, Extra and
        Licence (the licence the collection needs, or $null).
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    foreach ($collection in $script:SmokeCollections) {
        $copy = [ordered]@{}
        foreach ($key in $collection.Keys) {
            $copy[$key] = $collection[$key]
        }
        $copy['Extra'] = if ($script:SmokeExtraProperties.ContainsKey($collection.Path)) { $script:SmokeExtraProperties[$collection.Path] } else { @() }
        $copy['Licence'] = $script:SmokeLicensedCollections[$collection.Path]
        $copy
    }
}

function Get-SmokeRequiredRole {
    <#
    .SYNOPSIS
        Returns the nine Graph application permissions the smoke app must hold.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    return $script:SmokeRequiredRoles
}

function Test-SmokeOwnedName {
    <#
    .SYNOPSIS
        Tests whether a name is smoke-named for any of the tags, case included: '[SMOKEPS] X' is not.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter(Mandatory)]
        [string[]]$Tag
    )

    foreach ($candidate in $Tag) {
        if (Test-SmokeName -Name $Name -Tag $candidate -CaseSensitive) {
            return $true
        }
    }
    return $false
}

function Get-SmokeHttpStatus {
    <#
    .SYNOPSIS
        Returns the HTTP status of a failed request, or 0 when the error has none.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $response = $ErrorRecord.Exception.PSObject.Properties['Response']
    if ($response -and $response.Value -and $response.Value.PSObject.Properties['StatusCode']) {
        return [int]$response.Value.StatusCode
    }
    return 0
}

function Test-SmokeCollectionUnavailable {
    <#
    .SYNOPSIS
        Tests whether a failed listing is a licence gate: a collection that needs a licence answered 400, 403 or 404.
        Any other failure (401, throttling or a server error after the retries, a status on another collection) is not.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Collection,

        [Parameter(Mandatory)]
        [int]$Status
    )

    return [bool]$Collection['Licence'] -and $Status -in 400, 403, 404
}

function Invoke-SmokeGraphRequest {
    <#
    .SYNOPSIS
        Sends one Graph request with the token. Retries 429 and 5xx up to three times, and for GET also a lost or stalled connection.
    .DESCRIPTION
        Refuses any method other than GET while $env:SMOKE_GRAPH_READ_ONLY is 'true'. Errors are thrown
        unchanged; Get-SmokeHttpStatus reads their status.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('GET', 'DELETE')]
        [string]$Method,

        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [securestring]$AccessToken,

        [Parameter()]
        [ValidateRange(0, 10)]
        [int]$MaxRetry = 3
    )

    if ($Method -ne 'GET' -and $env:SMOKE_GRAPH_READ_ONLY -eq 'true') {
        throw "Refused $Method $Uri. SMOKE_GRAPH_READ_ONLY is 'true', so only GET requests are allowed."
    }

    # Without a timeout, one stalled request holds the job until its time limit. From PowerShell 7.4, TimeoutSec
    # covers only the wait for the response headers, and OperationTimeoutSeconds covers a stalled body.
    $timeout = @{ TimeoutSec = 60 }
    if ((Get-Command -Name Microsoft.PowerShell.Utility\Invoke-RestMethod).Parameters.ContainsKey('OperationTimeoutSeconds')) {
        $timeout['OperationTimeoutSeconds'] = 60
    }
    for ($attempt = 0; ; $attempt++) {
        try {
            return Invoke-RestMethod -Method $Method -Uri $Uri -Authentication Bearer -Token $AccessToken @timeout -ErrorAction Stop
        } catch {
            $status = Get-SmokeHttpStatus -ErrorRecord $_
            # A DELETE is not sent again: a not-found answer to the second one would hide that the first one worked.
            $isConnectionFailure = $Method -eq 'GET' -and $status -eq 0 -and (
                $_.Exception -is [System.Net.Http.HttpRequestException] -or
                $_.Exception -is [System.OperationCanceledException] -or
                $_.Exception -is [System.TimeoutException] -or
                $_.Exception -is [System.IO.IOException]
            )
            if ($attempt -ge $MaxRetry -or ($status -ne 429 -and $status -lt 500 -and -not $isConnectionFailure)) {
                throw
            }
            Start-Sleep -Seconds ([math]::Pow(2, $attempt + 1))
        }
    }
}

function Get-SmokeGraphList {
    <#
    .SYNOPSIS
        Returns every object of a Graph collection, following @odata.nextLink on the same Graph host.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [string]$Uri,

        [Parameter(Mandatory)]
        [securestring]$AccessToken
    )

    $origin = ([uri]$Uri).GetLeftPart([System.UriPartial]::Authority)
    $objects = [System.Collections.Generic.List[object]]::new()
    $next = $Uri
    while ($next) {
        if (([uri]$next).GetLeftPart([System.UriPartial]::Authority) -ne $origin) {
            throw "Refused to follow @odata.nextLink to another host: $next"
        }
        $page = Invoke-SmokeGraphRequest -Method GET -Uri $next -AccessToken $AccessToken
        foreach ($object in @(Get-SmokeProperty -InputObject $page -Name 'value')) {
            if ($null -ne $object) {
                $objects.Add($object)
            }
        }
        $next = Get-SmokeProperty -InputObject $page -Name '@odata.nextLink'
    }
    return $objects.ToArray()
}

function Get-SmokeProperty {
    <#
    .SYNOPSIS
        Reads a property of a Graph object, whether it is a hashtable or a PSCustomObject. $null when missing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Name
    )

    if ($null -eq $InputObject) {
        return $null
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        return $InputObject[$Name]
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $null
}

Export-ModuleMember -Function @(
    'Get-SmokeCollection'
    'Get-SmokeRequiredRole'
    'Test-SmokeOwnedName'
    'Get-SmokeHttpStatus'
    'Test-SmokeCollectionUnavailable'
    'Test-GraphResourceNotFound'
    'Invoke-SmokeGraphRequest'
    'Get-SmokeGraphList'
    'Get-SmokeProperty'
)
