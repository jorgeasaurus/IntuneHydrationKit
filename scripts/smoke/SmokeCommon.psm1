<#
.SYNOPSIS
    Pure helpers for the smoke test scripts. No Graph and no tenant access.
.DESCRIPTION
    The naming rule, the join key, the Graph sub code parser and JSON read and write are the
    contract for every smoke script. Read-SmokeResult, Test-SmokeSuccessOutcome, Find-SmokeEntry
    and Test-SmokeExpectation are shared by Get-SmokeClassification.ps1 and Compare-SmokeResult.ps1.
    smoke/README.md describes the contract.
#>

Set-StrictMode -Version Latest

# Outcome vocabulary of smoke-results.v1 and whether each outcome is a success.
$script:SmokeOutcomes = [ordered]@{
    'created'        = $true
    'updated'        = $true
    'skipped-exists' = $false
    'skipped-gated'  = $false
    'skipped-inuse'  = $false
    'skipped-other'  = $false
    'failed'         = $false
    'deleted'        = $true
    'would-create'   = $true
    'would-delete'   = $true
}

function Get-SmokeTag {
    <#
    .SYNOPSIS
        Returns the smoke tag of a prefix: '[smokeps] ' gives '[smokeps]'.
    .DESCRIPTION
        Throws unless the trimmed prefix has the form '[smoke<name>]', for example '[smokeps]', so
        that no smoke script can run with the production tag '[IHD]' or an empty tag. The older
        '[smoke-<name>]' form is still accepted, so leftovers of earlier runs can be swept.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Prefix
    )

    $tag = $Prefix.Trim()
    if ($tag -notmatch '^\[smoke-?[a-z0-9]+(-[a-z0-9]+)*\]$') {
        throw "'$Prefix' is not a smoke prefix. A smoke prefix is '[smoke<name>] ', for example '[smokeps] '."
    }

    return $tag
}

function Test-SmokeName {
    <#
    .SYNOPSIS
        Tests whether a name is smoke-named: it starts with '<tag> ' or ends with ' - <tag>', ignoring case.
    .PARAMETER Tag
        The smoke tag or the prefix it comes from.
    .PARAMETER CaseSensitive
        Compare the tag with its case. The sweeper, the inventory compare and the delete plan check use it,
        so '[SMOKEPS] X' is never treated as the run's own object.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Tag,

        [Parameter()]
        [switch]$CaseSensitive
    )

    $smokeTag = Get-SmokeTag -Prefix $Tag
    $comparison = if ($CaseSensitive) { [System.StringComparison]::Ordinal } else { [System.StringComparison]::OrdinalIgnoreCase }
    return $Name.StartsWith("$smokeTag ", $comparison) -or $Name.EndsWith(" - $smokeTag", $comparison)
}

function Remove-SmokeTag {
    <#
    .SYNOPSIS
        Removes the smoke tag from a name: '<tag> X' and 'X - <tag>' give 'X'. Other names come back unchanged.
    .PARAMETER Tag
        The smoke tag or the prefix it comes from.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Tag
    )

    $smokeTag = Get-SmokeTag -Prefix $Tag
    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    if ($Name.StartsWith("$smokeTag ", $ignoreCase)) {
        return $Name.Substring($smokeTag.Length + 1).Trim()
    }
    if ($Name.EndsWith(" - $smokeTag", $ignoreCase)) {
        return $Name.Substring(0, $Name.Length - $smokeTag.Length - 3).Trim()
    }

    return $Name
}

function Get-SmokeJoinKey {
    <#
    .SYNOPSIS
        Returns the join key of an item: 'category|templatePath|name', or 'category||name' without a template path.
    .DESCRIPTION
        Each part is lower-cased and trimmed, with runs of whitespace collapsed to one space.
        Backslashes in the template path become forward slashes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Category,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$TemplatePath,

        [Parameter(Mandatory)]
        [string]$Name
    )

    $parts = foreach ($part in @($Category, "$TemplatePath".Replace('\', '/'), $Name)) {
        ($part -replace '\s+', ' ').Trim().ToLowerInvariant()
    }

    return $parts -join '|'
}

# Skip reasons that replace the Graph message, with the Graph code behind each (the web app's knownSubCode).
$script:SmokeKnownSubCodes = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)
$script:SmokeKnownSubCodes['Requires a Microsoft Agent 365 or Microsoft 365 E7 license'] = '1267'
$script:SmokeKnownSubCodes["Microsoft Graph no longer accepts the 'AllAgentIdUsers' users condition that this template uses, so the policy cannot be created until the template is updated"] = '1342'
# The private preview reason ends with the feature name, so it is matched by its start (the web app's startsWith).
$script:SmokePrivatePreviewReasonStart = 'Requires tenant authorization for Microsoft Graph private preview feature: '

function Get-SmokeSubCode {
    <#
    .SYNOPSIS
        Returns the leading numeric code of a Graph message ('1267: Cannot create...' gives '1267'),
        the code of a known skip reason, or $null.
    .DESCRIPTION
        Only the prefixes that Get-GraphErrorMessage writes may come before the code: an optional
        'HTTP <status> - ', then an optional label and ' - ' ('Invalid request', a Graph error code
        such as 'invalidRequest', or nothing). So 'HTTP 400 - Invalid request - 1267: Cannot...' gives
        '1267'. The code is read for any status, as the web app does: subCode only describes the
        failure, and graphStatus holds the status.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message
    )

    $knownCode = $null
    if ($Message -and $script:SmokeKnownSubCodes.TryGetValue($Message, [ref]$knownCode)) {
        return $knownCode
    }
    if ($Message -and $Message.StartsWith($script:SmokePrivatePreviewReasonStart, [System.StringComparison]::Ordinal)) {
        return '1101'
    }
    if ($Message -cmatch '^\s*(?:HTTP \d{3} - )?(?:(?:Invalid request|[A-Za-z][A-Za-z0-9_.]*)? - )?(\d{3,5})\s*:') {
        return $Matches[1]
    }

    return $null
}

function Read-SmokeJson {
    <#
    .SYNOPSIS
        Reads a JSON file into ordered hashtables. Throws when the file is missing or is not JSON.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    try {
        return Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch {
        throw "Cannot read JSON from '$Path'. $($_.Exception.Message)"
    }
}

function Write-SmokeJson {
    <#
    .SYNOPSIS
        Writes an object as JSON: UTF-8 without BOM, LF line endings, one final newline. Creates the folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowNull()]
        [object]$InputObject,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $folder = Split-Path -Path $Path -Parent
    if ($folder -and -not (Test-Path -LiteralPath $folder)) {
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
    }

    $json = (ConvertTo-Json -InputObject $InputObject -Depth 20) -replace "`r`n", "`n"
    Set-Content -LiteralPath $Path -Value "$json`n" -Encoding utf8NoBOM -NoNewline
}

function Read-SmokeResult {
    <#
    .SYNOPSIS
        Reads a smoke-results.v1 file and throws unless the fields the smoke scripts rely on are valid.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $results = Read-SmokeJson -Path $Path
    $allowed = [ordered]@{
        schema = @('smoke-results.v1')
        tool   = @('module', 'webapp')
        slice  = @('core', 'apps', 'cis')
        phase  = @('create', 'delete-plan', 'delete')
        mode   = @('offline', 'dry-run', 'live')
    }
    foreach ($field in $allowed.Keys) {
        if ($results[$field] -cnotin $allowed[$field]) {
            throw "'$Path' is not a valid smoke-results.v1 file: $field is '$($results[$field])', expected one of $($allowed[$field] -join ', ')."
        }
    }
    if ($results['aborted'] -isnot [bool] -or $results['items'] -isnot [array]) {
        throw "'$Path' is not a valid smoke-results.v1 file: it needs a boolean 'aborted' and an 'items' array."
    }
    foreach ($item in $results['items']) {
        if (-not $item['category'] -or -not $item['name'] -or -not $script:SmokeOutcomes.Contains("$($item['outcome'])")) {
            throw "'$Path' has an item without a category or name, or with an unknown outcome: '$($item['category'])' '$($item['name'])' '$($item['outcome'])'."
        }
    }

    return $results
}

function Test-SmokeSuccessOutcome {
    <#
    .SYNOPSIS
        Tests whether an outcome is a success: created, updated, deleted, would-create or would-delete.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Outcome
    )

    return $script:SmokeOutcomes[$Outcome] -eq $true
}

function Find-SmokeEntry {
    <#
    .SYNOPSIS
        Returns the first entry that names an item, or $null.
    .DESCRIPTION
        An entry names an item when category and name are equal by the join key rules, and their
        template paths are equal or at least one of them has none. Works for 'entries' and 'onlyIn'.
        The structural test of smoke/expected-outcomes.json keeps entries from overlapping.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Entry,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Item
    )

    $itemKey = Get-SmokeJoinKey -Category $Item['category'] -Name $Item['name']
    $itemPathKey = Get-SmokeJoinKey -Category $Item['category'] -TemplatePath $Item['templatePath'] -Name $Item['name']
    foreach ($candidate in $Entry) {
        if ((Get-SmokeJoinKey -Category $candidate['category'] -Name $candidate['name']) -ne $itemKey) {
            continue
        }
        if (-not $candidate['templatePath'] -or -not $Item['templatePath'] -or
            (Get-SmokeJoinKey -Category $candidate['category'] -TemplatePath $candidate['templatePath'] -Name $candidate['name']) -eq $itemPathKey) {
            return $candidate
        }
    }

    return $null
}

function Test-SmokeExpectation {
    <#
    .SYNOPSIS
        Tests whether an item matches one tool's expectation. Every matcher that is given must match.
    .DESCRIPTION
        outcome         equal to the item's outcome.
        subCode         equal to the item's subCode. When the item has no subCode, '\b<subCode>\b'
                        is tested against the item's message.
        graphCode       equal to the item's graphCode, ignoring case.
        messagePattern  regular expression tested against the item's message, ignoring case.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Expectation,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Item
    )

    $message = "$($Item['message'])"
    $subCode = $Expectation['subCode']
    $graphCode = $Expectation['graphCode']
    $messagePattern = $Expectation['messagePattern']

    if ($Expectation['outcome'] -cne $Item['outcome']) {
        return $false
    }
    if ($subCode) {
        $subCodeMatches = if ($Item['subCode']) { $Item['subCode'] -eq $subCode } else { $message -match "\b$subCode\b" }
        if (-not $subCodeMatches) {
            return $false
        }
    }
    if ($graphCode -and $graphCode -ne $Item['graphCode']) {
        return $false
    }
    if ($messagePattern -and $message -notmatch $messagePattern) {
        return $false
    }

    return $true
}

function Get-SmokeSliceImport {
    <#
    .SYNOPSIS
        Returns the import keys each slice turns on in smoke/settings.<slice>.template.json: slice -> keys.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param()

    $importsBySlice = [ordered]@{}
    foreach ($slice in 'core', 'apps', 'cis') {
        $imports = (Read-SmokeJson -Path (Join-Path -Path $PSScriptRoot -ChildPath "../../smoke/settings.$slice.template.json"))['imports']
        $importsBySlice[$slice] = @($imports.Keys | Where-Object { $imports[$_] -eq $true })
    }
    return $importsBySlice
}

Export-ModuleMember -Function @(
    'Get-SmokeTag'
    'Test-SmokeName'
    'Remove-SmokeTag'
    'Get-SmokeJoinKey'
    'Get-SmokeSubCode'
    'Read-SmokeJson'
    'Write-SmokeJson'
    'Read-SmokeResult'
    'Test-SmokeSuccessOutcome'
    'Find-SmokeEntry'
    'Test-SmokeExpectation'
    'Get-SmokeSliceImport'
)
