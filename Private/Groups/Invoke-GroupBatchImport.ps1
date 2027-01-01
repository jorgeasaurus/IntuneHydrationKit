function Invoke-GroupBatchImport {
    <#
    .SYNOPSIS
        Batch imports or deletes groups using Graph API batch requests for improved performance
    .DESCRIPTION
        Creates or deletes dynamic or static groups using batched Graph API requests to reduce API calls.
        For creation: Batches existence checks (up to MaxBatchSize per batch) and delegates regular group
        creation to Invoke-GraphBatchOperation. Groups requiring a service principal owner are created
        sequentially via New-HydrationServicePrincipalOwnerGroup.
        For deletion: Lists groups with hydration kit marker and batches DELETE requests via
        Invoke-GraphBatchOperation.
        Returns results in standardized New-HydrationResult format.
    .PARAMETER GroupDefinitions
        Array of group definition objects from templates. Each must have displayName and description.
        Dynamic groups require membershipRule. Static groups may have requiresServicePrincipalOwner.
        Not required when using -Delete switch.
    .PARAMETER GroupType
        Type of groups to process: 'Dynamic' or 'Static'
    .PARAMETER Delete
        Switch to delete existing groups created by the hydration kit instead of creating new ones.
        Only groups with "Imported by Intune Hydration Kit" in their description will be deleted.
    .PARAMETER KnownNames
        Optional HashSet of known template display names (unprefixed). When provided during delete,
        only groups whose unprefixed name is in this set will be deleted (template-scoped delete).
    .EXAMPLE
        Invoke-GroupBatchImport -GroupDefinitions $dynamicGroups -GroupType 'Dynamic'
    .EXAMPLE
        Invoke-GroupBatchImport -GroupDefinitions $staticGroups -GroupType 'Static' -WhatIf
    .EXAMPLE
        Invoke-GroupBatchImport -GroupType 'Dynamic' -Delete
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [array]$GroupDefinitions = @(),

        [ValidateSet('Dynamic', 'Static')]
        [string]$GroupType,

        [Parameter()]
        [switch]$Delete,

        [Parameter()]
        [System.Collections.Generic.HashSet[string]]$KnownNames
    )

    function Invoke-GroupDeleteMode {
        param(
            [Parameter(Mandatory)][string]$ResultTypeName,
            [Parameter()][AllowEmptyCollection()][AllowNull()][System.Collections.Generic.HashSet[string]]$TemplateNames
        )

        Write-Verbose "Delete mode: Finding $GroupType groups to delete..."
        $typeFilter = if ($GroupType -eq 'Dynamic') {
            "groupTypes/any(c:c eq 'DynamicMembership')"
        } else {
            "securityEnabled eq true and NOT groupTypes/any(c:c eq 'DynamicMembership')"
        }

        try {
            $allGroups = Get-GraphPagedResults -Uri "beta/groups?`$filter=$typeFilter&`$select=id,displayName,description&`$count=true" -Headers @{ 'ConsistencyLevel' = 'eventual' }
        } catch {
            Write-Warning "Failed to list $GroupType groups: $_"
            return @(New-HydrationResult -Type $ResultTypeName -Name 'List operation' -Action 'Failed' -Status "Failed to list groups: $_")
        }

        $groupRecords = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($group in $allGroups) {
            if ($null -eq $group -or [string]::IsNullOrWhiteSpace([string]$group.displayName)) { continue }
            $groupRecords.Add(@{ Name = $group.displayName; Id = $group.id; Description = $group.description; Endpoint = 'beta/groups' })
        }
        $deletePlan = Resolve-HydrationDeleteList -Items $groupRecords.ToArray() -KnownTemplateNames $TemplateNames -ResultType $ResultTypeName -DefaultEndpoint 'beta/groups'
        $deleteResults = @($deletePlan.FailedResults)
        $groupsToDelete = $deletePlan.Candidates

        if ($groupsToDelete.Count -eq 0) {
            Write-Verbose "No $GroupType groups found to delete"
            return $deleteResults
        }

        Write-Verbose "Found $($groupsToDelete.Count) $GroupType groups to delete"
        if ($WhatIfPreference) {
            foreach ($group in $groupsToDelete) {
                $deleteResults += New-HydrationResult -Type $ResultTypeName -Name $group.Name -Id $group.Id -Action 'WouldDelete' -Status 'DryRun'
                Write-Verbose "  WouldDelete: $($group.Name)"
            }
            return $deleteResults
        }

        if (-not $PSCmdlet.ShouldProcess("$($groupsToDelete.Count) $GroupType groups", 'Delete')) { return $deleteResults }

        $deleteItems = @($groupsToDelete | ForEach-Object { @{ Name = $_.Name; Id = $_.Id } })
        $deleteResults += Invoke-GraphBatchOperation -Items $deleteItems -Operation 'DELETE' -BaseUrl '/groups' -ResultType $ResultTypeName
        return $deleteResults
    }

    function ConvertTo-PrefixedGroupDefinition {
        param([Parameter(Mandatory)][array]$Definitions)

        $importPrefix = if ([string]::IsNullOrEmpty($script:ImportPrefix)) { '[IHD] ' } else { $script:ImportPrefix }
        $prefixed = @()
        foreach ($gd in $Definitions) {
            $copy = ConvertTo-HydrationOrderedHashtable -InputObject $gd
            $originalName = [string](Get-HydrationPropertyValue -InputObject $gd -PropertyName 'displayName' -DefaultValue '')
            if ($originalName -and -not [string]::IsNullOrEmpty($importPrefix) -and -not $originalName.StartsWith($importPrefix)) {
                $copy['displayName'] = "$importPrefix$originalName"
            }
            $copy['_OriginalDisplayName'] = $originalName
            $prefixed += $copy
        }
        return $prefixed
    }

    function Add-ExistenceBatchResponse {
        param(
            [Parameter(Mandatory)][object]$ResponseState,
            [Parameter(Mandatory)][string]$ResultTypeName,
            [Parameter(Mandatory)][hashtable]$ExistingGroups,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$GroupsToCreate,
            [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$CheckResults
        )

        foreach ($corrFailure in @(New-HydrationBatchCorrelationFailure -ResponseState $ResponseState -ResultTypeName $ResultTypeName -StatusPrefix 'Existence check')) {
            $CheckResults.Add($corrFailure)
        }

        foreach ($resolved in $ResponseState.Matched) {
            $resp = $resolved.Response
            $groupDef = $resolved.Item
            if ($resp.status -eq 200 -and $resp.body.value.Count -gt 0) {
                $ExistingGroups[$groupDef.displayName] = Select-HydrationGroupLookupMatch -LookupResult $resp.body -GroupDefinition $groupDef
            } elseif ($resp.status -eq 200) {
                $GroupsToCreate.Add($groupDef)
            } else {
                Write-Warning "Failed to check existence of '$($groupDef.displayName)': HTTP $($resp.status)"
                $CheckResults.Add((New-HydrationResult -Type $ResultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -HttpStatus $resp.status -ErrorCode $resp.body.error.code -Action 'Failed' -Status "Existence check failed: HTTP $($resp.status)"))
            }
        }

        foreach ($missing in $ResponseState.Missing) {
            $res = Resolve-HydrationMissingGroupExistence -MissingRequest $missing -ResultTypeName $ResultTypeName
            if ($res.ExistingGroup) { $ExistingGroups[$missing.Item.displayName] = $res.ExistingGroup }
            elseif ($res.GroupToCreate) { $GroupsToCreate.Add($res.GroupToCreate) }
            if ($res.Result) { $CheckResults.Add($res.Result) }
        }
    }

    function Invoke-GroupExistenceBatchCheck {
        param(
            [Parameter(Mandatory)][array]$PrefixedDefinitions,
            [Parameter(Mandatory)][int]$MaxBatchSize,
            [Parameter(Mandatory)][string]$ResultTypeName
        )

        Write-Verbose "Checking existence of $($PrefixedDefinitions.Count) groups in batches..."
        $existingGroups = New-HydrationNameTable
        $groupsToCreate = [System.Collections.Generic.List[object]]::new()
        $checkResults = [System.Collections.Generic.List[object]]::new()

        for ($batchStart = 0; $batchStart -lt $PrefixedDefinitions.Count; $batchStart += $MaxBatchSize) {
            $batchEnd = [Math]::Min($batchStart + $MaxBatchSize, $PrefixedDefinitions.Count) - 1
            $currentBatch = @($PrefixedDefinitions[$batchStart..$batchEnd])
            $batchEntries = @(for ($i = 0; $i -lt $currentBatch.Count; $i++) {
                    $request = @{ id = ($i + 1).ToString(); method = 'GET'; url = Get-HydrationGroupLookupUri -GroupDefinition $currentBatch[$i] }
                    [pscustomobject]@{ Id = [string]$request.id; Request = $request; Item = $currentBatch[$i]; Index = $i }
                })

            try {
                $batchResponse = Invoke-HydrationGraphPost -Uri "beta/`$batch" -Body @{ requests = @($batchEntries | ForEach-Object { $_.Request }) } -AllowResend -MaxThrottleRetries 0 -ErrorAction Stop
                $responseState = Resolve-HydrationBatchResponse -BatchEntries $batchEntries -Responses @(Get-HydrationGroupBatchResponses -BatchResponse $batchResponse)
                Add-ExistenceBatchResponse -ResponseState $responseState -ResultTypeName $ResultTypeName -ExistingGroups $existingGroups -GroupsToCreate $groupsToCreate -CheckResults $checkResults
            } catch {
                Write-Warning "Batch existence check failed: $_"
                foreach ($groupDef in $currentBatch) {
                    $checkResults.Add((New-HydrationResult -Type $ResultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Action 'Failed' -Status "Batch check failed: $_"))
                }
            }
        }

        foreach ($displayName in $existingGroups.Keys) {
            $templatePath = ($PrefixedDefinitions | Where-Object { $_.displayName -eq $displayName } | Select-Object -First 1).TemplatePath
            $checkResults.Add((New-HydrationResult -Type $ResultTypeName -Name $displayName -TemplatePath $templatePath -Id $existingGroups[$displayName].id -Action 'Skipped' -Status 'Group already exists'))
            Write-Verbose "  Skipped: $displayName (already exists)"
        }

        return [pscustomobject]@{ Results = @($checkResults); GroupsToCreate = @($groupsToCreate) }
    }

    function Format-GroupBatchCreateResult {
        param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$BatchResults)

        foreach ($entry in $BatchResults) {
            if ($entry.Action -eq 'Created' -and $entry.Status -eq 'Success') { $entry.Status = 'New group created'; continue }
            if ($entry.Action -eq 'Skipped' -and $entry.Status -eq 'Already exists (race condition)') { $entry.Status = 'Group already exists (race condition)'; continue }
            if ($entry.Action -ne 'Failed') { continue }
            if ($entry.Status -like 'Create indeterminate:*') { $entry.Status = $entry.Status -replace '^Create indeterminate:', 'Creation indeterminate:' }
            elseif ($entry.Status -like 'Create failed:*') { $entry.Status = $entry.Status -replace '^Create failed:', 'Creation failed:' }
            elseif ($entry.Status -notlike 'Creation *') { $entry.Status = "Creation failed: $($entry.Status)" }
        }
        return $BatchResults
    }

    $maxBatchSize = if ($script:MaxBatchSize) { $script:MaxBatchSize } else { 10 }
    if (-not $Delete -and $GroupDefinitions.Count -eq 0) { return @() }

    $mgContext = Get-MgContext
    if (-not $mgContext) {
        Write-Error 'No Microsoft Graph connection found. Please connect using Connect-MgGraph.'
        return @()
    }

    $resultTypeName = "${GroupType}Group"
    if ($Delete) { return Invoke-GroupDeleteMode -ResultTypeName $resultTypeName -TemplateNames $KnownNames }

    $prefixedDefinitions = ConvertTo-PrefixedGroupDefinition -Definitions $GroupDefinitions
    $existenceState = Invoke-GroupExistenceBatchCheck -PrefixedDefinitions $prefixedDefinitions -MaxBatchSize $maxBatchSize -ResultTypeName $resultTypeName
    $results = @($existenceState.Results)
    $groupsToCreate = $existenceState.GroupsToCreate

    if ($groupsToCreate.Count -eq 0) {
        Write-Verbose 'No groups to create - all exist'
        return $results
    }

    Write-Verbose "Creating $($groupsToCreate.Count) groups in batches..."
    if ($WhatIfPreference) {
        foreach ($groupDef in $groupsToCreate) {
            $results += New-HydrationResult -Type $resultTypeName -Name $groupDef.displayName -TemplatePath $groupDef.TemplatePath -Action 'WouldCreate' -Status 'DryRun'
            Write-Verbose "  WouldCreate: $($groupDef.displayName)"
        }
        return $results
    }

    if (-not $PSCmdlet.ShouldProcess("$($groupsToCreate.Count) $GroupType groups", 'Create')) { return $results }

    $spOwnerGroups = @($groupsToCreate | Where-Object { $GroupType -eq 'Static' -and $_.requiresServicePrincipalOwner })
    $regularGroups = @($groupsToCreate | Where-Object { -not ($GroupType -eq 'Static' -and $_.requiresServicePrincipalOwner) })

    if ($regularGroups.Count -gt 0) {
        $postItems = @(foreach ($groupDef in $regularGroups) {
                $groupBody = ConvertTo-HydrationGroupBody -GroupDefinition $groupDef -GroupType $GroupType
                @{ Name = $groupDef.displayName; TemplatePath = $groupDef.TemplatePath; BodyJson = ($groupBody | ConvertTo-Json -Depth 10 -Compress) }
            })
        $batchResults = @(Invoke-GraphBatchOperation -Items $postItems -Operation 'POST' -BaseUrl '/groups' -ResultType $resultTypeName -MaxBatchSize $maxBatchSize)
        $results += Format-GroupBatchCreateResult -BatchResults $batchResults
    }

    if ($spOwnerGroups.Count -gt 0) {
        $callerCmdlet = $PSCmdlet
        $confirmSpCreate = { $callerCmdlet.ShouldProcess('Intune Provisioning Client service principal', 'Create') }.GetNewClosure()
        $results += New-HydrationServicePrincipalOwnerGroup -GroupDefinitions $spOwnerGroups -Environment $mgContext.Environment -ResultTypeName $resultTypeName -ConfirmCreateServicePrincipal $confirmSpCreate
    }

    return $results
}
