function Get-HydrationTemplatePlaceholder {
    <#
    .SYNOPSIS
        Detects unfilled placeholder values in a baseline policy template's settings.
    .DESCRIPTION
        Walks setting value nodes (Settings Catalog simple/collection string values,
        Group Policy presentation values, and OMA-URI string values) without inspecting
        prose fields such as description, displayName, name, or Graph metadata/URIs.
        Returns the unique placeholder values found in discovery order.
    .PARAMETER PolicyContent
        Parsed baseline policy object (PSCustomObject or hashtable).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$PolicyContent
    )

    $found = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    function Get-NodePropertyValue {
        param(
            [object]$Node,
            [string]$PropertyName
        )

        if ($null -eq $Node) {
            return $null
        }

        if ($Node -is [System.Collections.IDictionary]) {
            if ($Node.Contains($PropertyName)) {
                return $Node[$PropertyName]
            }
            return $null
        }

        if ($Node -is [PSCustomObject]) {
            $prop = $Node.PSObject.Properties[$PropertyName]
            if ($prop) {
                return $prop.Value
            }
        }

        return $null
    }

    function Test-IsUnfilledPlaceholderValue {
        param(
            [string]$Value
        )

        if ([string]::IsNullOrWhiteSpace($Value)) {
            return $false
        }

        # The rules below exclude known real values. A missed placeholder would reach the tenant, which is worse than a needless skip.
        # An XML element such as <YourPhone model="x"/> is not a token.
        if ($Value -match '<YOUR[^<>/=]+>' -and $Value -notmatch '</YOUR') {
            return $true
        }

        if ($Value.IndexOf('%OrganizationId%', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }

        # 'YOURDOMAIN', 'YOUR-DOMAIN', 'YOUR ICCID' and 'YOUR TENANT ID' are tokens. Longer text, such as 'YOUR DEVICE IS MANAGED', is not.
        if ($Value -cmatch '^\s*YOUR(?!(?:S|SELF|-PC)\s*$)[A-Z0-9_-]+\s*$' -or
            $Value -cmatch '^\s*YOUR (?!(?:ORGANI[SZ]ATION|COMPANY|DEVICE|COMPUTER|PHONE|PC)\s*$)[A-Z0-9_-]+\s*$' -or
            $Value -cmatch '^\s*YOUR(?: [A-Z0-9_-]+)+ (?:ID|NAME|DOMAIN|URL|KEY|TOKEN|PASSWORD|SSID)\s*$') {
            return $true
        }

        if ($Value -cmatch '^\s*Your(?!PhoneId\s*$)(?:Own)?[A-Z][A-Za-z0-9]*(?:ID|Id|Domain|Tenant|Realm|Site|Url|URL|Title|Text|Token|Password|Network|Ssid|SSID)\s*$') {
            return $true
        }

        if ($Value -cmatch '\bREPLACE_(?!EXISTING\b)[A-Z0-9_]+\b') {
            return $true
        }

        if ($Value -cmatch '^\s*(FolderName|FolderID)\s*$') {
            return $true
        }

        return $false
    }

    function Add-PlaceholderIfMatched {
        param(
            [object]$Candidate
        )

        if ($Candidate -isnot [string]) {
            return
        }

        if (Test-IsUnfilledPlaceholderValue -Value $Candidate) {
            $trimmed = $Candidate.Trim()
            if ($seen.Add($trimmed)) {
                $found.Add($trimmed)
            }
        }
    }

    function Search-SettingNode {
        param(
            [object]$Node
        )

        if ($null -eq $Node -or $Node -is [string] -or $Node -is [ValueType]) {
            return
        }

        if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [System.Collections.IDictionary]) {
            foreach ($item in $Node) {
                Search-SettingNode -Node $item
            }
            return
        }

        $simpleValue = Get-NodePropertyValue -Node $Node -PropertyName 'simpleSettingValue'
        if ($null -ne $simpleValue) {
            Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $simpleValue -PropertyName 'value')
        }

        $simpleCollection = Get-NodePropertyValue -Node $Node -PropertyName 'simpleSettingCollectionValue'
        if ($null -ne $simpleCollection) {
            foreach ($entry in @($simpleCollection)) {
                Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $entry -PropertyName 'value')
            }
        }

        $settingInstance = Get-NodePropertyValue -Node $Node -PropertyName 'settingInstance'
        if ($null -ne $settingInstance) {
            Search-SettingNode -Node $settingInstance
        }

        $choiceValue = Get-NodePropertyValue -Node $Node -PropertyName 'choiceSettingValue'
        if ($null -ne $choiceValue) {
            $choiceChildren = Get-NodePropertyValue -Node $choiceValue -PropertyName 'children'
            if ($null -ne $choiceChildren) {
                Search-SettingNode -Node $choiceChildren
            }
        }

        $choiceCollection = Get-NodePropertyValue -Node $Node -PropertyName 'choiceSettingCollectionValue'
        if ($null -ne $choiceCollection) {
            foreach ($entry in @($choiceCollection)) {
                $entryChildren = Get-NodePropertyValue -Node $entry -PropertyName 'children'
                if ($null -ne $entryChildren) {
                    Search-SettingNode -Node $entryChildren
                }
            }
        }

        $groupValue = Get-NodePropertyValue -Node $Node -PropertyName 'groupSettingValue'
        if ($null -ne $groupValue) {
            $groupChildren = Get-NodePropertyValue -Node $groupValue -PropertyName 'children'
            if ($null -ne $groupChildren) {
                Search-SettingNode -Node $groupChildren
            }
        }

        $groupCollection = Get-NodePropertyValue -Node $Node -PropertyName 'groupSettingCollectionValue'
        if ($null -ne $groupCollection) {
            foreach ($entry in @($groupCollection)) {
                $entryChildren = Get-NodePropertyValue -Node $entry -PropertyName 'children'
                if ($null -ne $entryChildren) {
                    Search-SettingNode -Node $entryChildren
                }
            }
        }

        $directChildren = Get-NodePropertyValue -Node $Node -PropertyName 'children'
        if ($null -ne $directChildren) {
            Search-SettingNode -Node $directChildren
        }
    }

    $settings = Get-NodePropertyValue -Node $PolicyContent -PropertyName 'settings'
    if ($null -ne $settings) {
        Search-SettingNode -Node $settings
    }

    $definitionValues = Get-NodePropertyValue -Node $PolicyContent -PropertyName 'definitionValues'
    if ($null -ne $definitionValues) {
        foreach ($defVal in @($definitionValues)) {
            $presentationValues = Get-NodePropertyValue -Node $defVal -PropertyName 'presentationValues'
            foreach ($pv in @($presentationValues)) {
                if ($null -eq $pv) {
                    continue
                }

                Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $pv -PropertyName 'value')

                $pvValues = Get-NodePropertyValue -Node $pv -PropertyName 'values'
                if ($null -ne $pvValues) {
                    foreach ($pvItem in @($pvValues)) {
                        if ($pvItem -is [string]) {
                            Add-PlaceholderIfMatched -Candidate $pvItem
                        } else {
                            Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $pvItem -PropertyName 'name')
                            Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $pvItem -PropertyName 'value')
                        }
                    }
                }
            }
        }
    }

    $omaSettings = Get-NodePropertyValue -Node $PolicyContent -PropertyName 'omaSettings'
    if ($null -ne $omaSettings) {
        foreach ($omaSetting in @($omaSettings)) {
            Add-PlaceholderIfMatched -Candidate (Get-NodePropertyValue -Node $omaSetting -PropertyName 'value')
        }
    }

    return @($found)
}
