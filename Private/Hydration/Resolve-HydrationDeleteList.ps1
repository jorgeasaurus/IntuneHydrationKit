function Resolve-HydrationDeleteList {
    <#
    .SYNOPSIS
        Evaluates prefetched resources against template-scoped delete safety rules.
    .DESCRIPTION
        Applies delete eligibility checks for descriptionMarker, notesMarker, or
        namePrefixAndTemplate (+ optional required state) strategies using
        Resolve-HydrationMarkedDeleteCandidate and Resolve-HydrationDeleteDecision.
    .PARAMETER Items
        Prefetched resource records containing Name, Id, Endpoint, Description, Notes, and optional State.
    .PARAMETER KnownTemplateNames
        Case-insensitive HashSet of known template names in scope.
    .PARAMETER ResultType
        Result type label used in New-HydrationResult entries.
    .PARAMETER Strategy
        Ownership strategy: descriptionMarker, notesMarker, or namePrefixAndTemplate.
    .PARAMETER DefaultEndpoint
        Default Graph endpoint when an item record does not carry Endpoint.
    .PARAMETER NamePrefix
        Required import prefix when Strategy is namePrefixAndTemplate.
    .PARAMETER RequiredState
        Optional required state (for example, 'disabled') before deletion is allowed.
    .PARAMETER MobileAppName
        When set, evaluates template name matching using mobile-app suffix conventions.
    .PARAMETER LoggedSkipKeys
        Optional HashSet tracking already-logged skip keys across multi-pass deletes.
    .PARAMETER CompletedDeleteKeys
        Optional HashSet tracking already-deleted item keys across multi-pass deletes.
    .OUTPUTS
        PSCustomObject with Candidates, SkipResults, and FailedResults arrays.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Items,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames,

        [Parameter(Mandatory)]
        [string]$ResultType,

        [Parameter()]
        [ValidateSet('descriptionMarker', 'notesMarker', 'namePrefixAndTemplate')]
        [string]$Strategy = 'descriptionMarker',

        [Parameter()]
        [string]$DefaultEndpoint,

        [Parameter()]
        [AllowEmptyString()]
        [string]$NamePrefix,

        [Parameter()]
        [string]$RequiredState,

        [Parameter()]
        [switch]$MobileAppName,

        [Parameter()]
        [AllowNull()]
        [System.Collections.Generic.HashSet[string]]$LoggedSkipKeys = $null,

        [Parameter()]
        [AllowNull()]
        [System.Collections.Generic.HashSet[string]]$CompletedDeleteKeys = $null
    )

    function Resolve-ItemDecision {
        param(
            [Parameter(Mandatory)][object]$Item,
            [Parameter(Mandatory)][string]$Name,
            [Parameter()][string]$Id,
            [Parameter()][string]$Endpoint,
            [Parameter(Mandatory)][bool]$HasExplicitPrefix
        )

        if ($Strategy -eq 'namePrefixAndTemplate') {
            $params = @{ Name = $Name; KnownTemplateNames = $KnownTemplateNames; NameOnly = $true }
            if ($HasExplicitPrefix) { $params['NamePrefix'] = $NamePrefix }
            return Resolve-HydrationDeleteDecision @params
        }

        $desc = if ($Strategy -eq 'descriptionMarker') { [string](Get-HydrationPropertyValue -InputObject $Item -PropertyName 'Description') } else { $null }
        $notes = if ($Strategy -eq 'notesMarker') { [string](Get-HydrationPropertyValue -InputObject $Item -PropertyName 'Notes') } else { $null }
        $fullUri = if ($Endpoint -and $Id) { "$Endpoint/$Id" } else { $null }
        return Resolve-HydrationMarkedDeleteCandidate -Name $Name -Description $desc -Notes $notes -KnownTemplateNames $KnownTemplateNames -FullObjectUri $fullUri -MobileAppName:$MobileAppName
    }

    function Test-CanRecordSkip {
        param([Parameter(Mandatory)][string]$Key)
        if ($null -eq $LoggedSkipKeys) { return $true }
        return $LoggedSkipKeys.Add($Key)
    }

    function Test-StateAllowsDelete {
        param(
            [Parameter(Mandatory)][object]$Item,
            [Parameter(Mandatory)][string]$Name,
            [Parameter()][string]$Id,
            [Parameter(Mandatory)][string]$Key,
            [Parameter(Mandatory)]
            [AllowEmptyCollection()]
            [System.Collections.Generic.List[object]]$SkipList
        )

        if ([string]::IsNullOrWhiteSpace($RequiredState)) { return $true }
        $currentState = [string](Get-HydrationPropertyValue -InputObject $Item -PropertyName 'State' -DefaultValue '')
        if ($currentState -eq $RequiredState) { return $true }

        if (Test-CanRecordSkip -Key $Key) {
            Write-HydrationLog -Message "  Skipped: $Name - policy is not $RequiredState (state: $currentState)" -Level Warning
            $SkipList.Add((New-HydrationResult -Name $Name -Id $Id -Type $ResultType -Action 'Skipped' -Status "Not deleted: policy is $currentState (must be $RequiredState)"))
        }
        return $false
    }

    function Add-PrefixMissingSkipIfNeeded {
        param(
            [Parameter(Mandatory)][object]$Decision,
            [Parameter(Mandatory)][string]$Name,
            [Parameter()][string]$Id,
            [Parameter(Mandatory)][string]$Key,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$SkipList
        )

        if ($Strategy -eq 'namePrefixAndTemplate' -and $Decision.Reason -eq 'ImportPrefixMissing' -and (Test-CanRecordSkip -Key $Key)) {
            Write-HydrationLog -Message "  Skipped: $Name - not deleted because the $($Decision.Message)" -Level Warning
            $SkipList.Add((New-HydrationResult -Name $Name -Id $Id -Type $ResultType -Action 'Skipped' -Status "Not deleted: $($Decision.Message). Delete it by hand if the kit created it"))
        }
    }

    $candidates = [System.Collections.Generic.List[hashtable]]::new()
    $skipResults = [System.Collections.Generic.List[object]]::new()
    $failedResults = [System.Collections.Generic.List[object]]::new()
    $hasExplicitPrefix = $PSBoundParameters.ContainsKey('NamePrefix')

    foreach ($item in $Items) {
        $itemName = [string](Get-HydrationPropertyValue -InputObject $item -PropertyName 'Name' -DefaultValue '')
        $itemId = [string](Get-HydrationPropertyValue -InputObject $item -PropertyName 'Id' -DefaultValue '')
        $itemKey = if (-not [string]::IsNullOrWhiteSpace($itemId)) { $itemId } else { $itemName }
        $endpoint = [string](Get-HydrationPropertyValue -InputObject $item -PropertyName 'Endpoint' -DefaultValue $DefaultEndpoint)
        $decision = Resolve-ItemDecision -Item $item -Name $itemName -Id $itemId -Endpoint $endpoint -HasExplicitPrefix $hasExplicitPrefix

        # exhaustive: DeleteDecision
        switch ($decision.Kind) {
            'Delete' { }
            'VerificationFailed' {
                Write-HydrationLog -Message "  Failed: $itemName - $($decision.Message)" -Level Warning
                $err = Get-GraphErrorDetail -ErrorRecord $decision.ErrorRecord
                $failedResults.Add((New-HydrationResult -Name $itemName -Id $itemId -Type $ResultType -Action 'Failed' -Status $decision.Message -HttpStatus $err.HttpStatus -ErrorCode $err.ErrorCode))
            }
            'NeedsMarkerVerification' { Write-Verbose "Skipping '$itemName' - $($decision.Message)" }
            'Skip' {
                Add-PrefixMissingSkipIfNeeded -Decision $decision -Name $itemName -Id $itemId -Key $itemKey -SkipList $skipResults
                Write-Verbose "Skipping '$itemName' - $($decision.Message)"
            }
            default { throw "Unsupported DeleteDecision kind: '$($decision.Kind)'." }
        }

        if ($decision.Kind -ne 'Delete') { continue }
        if ($null -ne $CompletedDeleteKeys -and $CompletedDeleteKeys.Contains($itemKey)) { continue }
        if (-not (Test-StateAllowsDelete -Item $item -Name $itemName -Id $itemId -Key $itemKey -SkipList $skipResults)) { continue }

        $relativePath = $endpoint -replace '^(beta|v1\.0)/', ''
        $candidates.Add(@{ Name = $itemName; Id = $itemId; Endpoint = $endpoint; Url = "/$relativePath/$itemId" })
    }

    return [pscustomobject]@{ Candidates = @($candidates); SkipResults = @($skipResults); FailedResults = @($failedResults) }
}
