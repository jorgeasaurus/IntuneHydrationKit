function Test-IntunePrerequisites {
    <#
    .SYNOPSIS
        Validates Intune tenant prerequisites
    .DESCRIPTION
        Checks for Intune license availability, Azure AD Premium P2 license (for risk-based
        Conditional Access), and required Microsoft Graph permission scopes.

        Non-blocking notes are emitted when Premium P2 is not found, as certain Conditional
        Access policies that use sign-in risk or user risk conditions require this license level.
        When Conditional Access is selected, a note also lists the templates that target agents,
        which Graph creates only on tenants with a Microsoft Agent 365 or Microsoft 365 E7 license.
    .PARAMETER RequiredScopes
        Delegated Graph scopes requested during interactive authentication. When omitted,
        scopes are resolved from the selected imports for direct prerequisite checks.
    .EXAMPLE
        Test-IntunePrerequisites
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable]$Imports = @{},

        [Parameter()]
        [hashtable]$MobileAppConfiguration = @{},

        [Parameter()]
        [string[]]$MobileAppPlatforms = @('All'),

        [Parameter()]
        [string[]]$AppProtectionPlatforms = @('All'),

        [Parameter()]
        [string[]]$BaselinePlatforms = @('All'),

        [Parameter()]
        [string[]]$RequiredScopes
    )

    Write-Information (Format-HydrationDisplayMessage -Message 'Validating Intune prerequisites...' -Style 'Section' -Emoji '🔎') -InformationAction Continue

    $issues = @()
    $notes = [System.Collections.Generic.List[object]]::new()
    $riskBasedPolicyNames = @()
    $conditionalAccessSelected = $Imports.Count -eq 0 -or ($Imports.ContainsKey('conditionalAccess') -and $Imports.conditionalAccess)
    $windowsUpdatesSelected = $Imports.ContainsKey('windowsUpdates') -and $Imports.windowsUpdates

    $requiredScopes = if ($RequiredScopes) {
        $RequiredScopes
    } else {
        Get-HydrationGraphScopes `
            -Imports $Imports `
            -MobileAppConfiguration $MobileAppConfiguration `
            -MobileAppPlatforms $MobileAppPlatforms
    }

    try {
        # Check organization info and licenses
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $org = Invoke-MgGraphRequest -Method GET -Uri "beta/organization?`$select=id,displayName" -ErrorAction Stop
        $orgDetails = $org.value[0]

        Write-Information (Format-HydrationDisplayMessage -Message "Connected to: $($orgDetails.displayName)" -Style 'Info' -Emoji '🏢') -InformationAction Continue

        # Check for Intune and Premium P2 service plans
        $enabledPlans = Get-HydrationEnabledServicePlan
        $intuneServicePlans = @(
            'INTUNE_A',           # Intune Plan 1
            'INTUNE_EDU',         # Intune for Education
            'INTUNE_SMBIZ',       # Intune Small Business
            'EMSPREMIUM'          # Enterprise Mobility + Security
        )

        # Premium P2 service plans (required for risk-based Conditional Access)
        $premiumP2ServicePlans = Get-PremiumP2ServicePlans

        $hasIntune = $false
        $hasPremiumP2 = $false

        foreach ($plan in $enabledPlans) {
            if ($plan.ServicePlanName -in $intuneServicePlans) {
                $hasIntune = $true
                Write-Verbose "Found Intune license: $($plan.ServicePlanName)"
            }
            if ($plan.ServicePlanName -in $premiumP2ServicePlans) {
                $hasPremiumP2 = $true
                Write-Verbose "Found Premium P2 compatible license: $($plan.ServicePlanName) in SKU $($plan.SkuPartNumber)"
            }
        }

        if (-not $hasIntune) {
            $issues += "No active Intune license found. Please ensure Intune is licensed for this tenant."
        }

        if ($conditionalAccessSelected -and -not $hasPremiumP2) {
            $riskBasedPolicyNames = @(
                'Require multifactor authentication for risky sign-ins'
                'Require password change for high-risk users'
                'Block high risk agent identities'
                'Block access to Office365 apps for users with insider risk'
            )
            $notes.Add([PSCustomObject]@{
                    Message     = 'Azure AD Premium P2 not detected. Risk-based Conditional Access templates will be skipped:'
                    DetailLines = $riskBasedPolicyNames
                })
        }

        if ($conditionalAccessSelected) {
            $notes.Add([PSCustomObject]@{
                    Message     = 'Some Conditional Access templates use private preview features and will be skipped unless the tenant is explicitly authorized.'
                    DetailLines = @()
                })
            $notes.Add([PSCustomObject]@{
                    Message     = 'Conditional Access templates that target agents will be skipped unless the tenant has a Microsoft Agent 365 or Microsoft 365 E7 license:'
                    DetailLines = @(
                        'Block all agent identities from accessing resources'
                        'Block all agent users from accessing resources'
                        'Block high risk agent identities from accessing resources'
                    )
                })
        }

        if ($windowsUpdatesSelected -and -not (Test-WindowsAutopatchLicense -EnabledPlans $enabledPlans)) {
            $notes.Add([PSCustomObject]@{
                    Message     = 'Windows Autopatch license not detected. Windows feature and quality update templates will be skipped (requires Windows Enterprise E3/E5, Education A3/A5, Microsoft 365 Business Premium, or Microsoft 365 F3).'
                    DetailLines = @()
                })
        }

        # Check for required permission scopes
        $context = Get-MgContext
        if ($null -eq $context) {
            $issues += "Not connected to Microsoft Graph. Please run Connect-IntuneHydration first."
        } else {
            # For a token connection the token's own claims decide; the context heuristics below can misread a delegated token.
            $isAppOnly = if ($script:HydrationState.AccessToken) {
                $script:HydrationState.AccessTokenAppOnly
            } else {
                $context.AuthType -eq 'AppOnly' -or ($context.ClientId -and -not $context.Account)
            }
            if ($isAppOnly) {
                # App-only auth uses app roles, so delegated scope validation does not apply
                $notes.Add([PSCustomObject]@{
                        Message     = 'App-only authentication detected; delegated scope validation was skipped.'
                        DetailLines = @()
                    })
            } else {
                $currentScopes = $context.Scopes
                if (-not $currentScopes) {
                    # Get-MgContext may list no scopes after Connect-MgGraph -AccessToken; fall back to the token's scp claim.
                    $currentScopes = $script:HydrationState.AccessTokenScopes
                }
                $missingScopes = @($requiredScopes | Where-Object { $currentScopes -notcontains $_ })

                if ($missingScopes.Count -gt 0) {
                    $issues += "Missing required permission scopes: $($missingScopes -join ', ')"
                } else {
                    Write-Verbose 'All required permission scopes are present'
                }
            }
        }

        if ($issues.Count -eq 0) {
            $workloadAccessIssues = @(Test-HydrationGraphWorkloadAccess `
                    -Imports $Imports `
                    -MobileAppConfiguration $MobileAppConfiguration `
                    -MobileAppPlatforms $MobileAppPlatforms `
                    -AppProtectionPlatforms $AppProtectionPlatforms `
                    -BaselinePlatforms $BaselinePlatforms)
            if ($workloadAccessIssues.Count -gt 0) {
                $issues += $workloadAccessIssues
            }
        }

        if ($notes.Count -gt 0) {
            Write-Information (Format-HydrationDisplayMessage -Message 'Notes:' -Style 'Section' -Emoji '📝') -InformationAction Continue
            foreach ($note in $notes) {
                Write-Information (Format-HydrationDisplayMessage -Message $note.Message -Style 'Info' -Emoji '•' -Indent 2) -InformationAction Continue

                foreach ($policyName in $note.DetailLines) {
                    Write-Information (Format-HydrationDisplayMessage -Message "'$policyName'" -Style 'Muted' -Emoji '↳' -Indent 4) -InformationAction Continue
                }
            }
        }

        # Report results
        if ($issues.Count -gt 0) {
            foreach ($issue in $issues) {
                Write-Warning $issue
            }

            # Surface specific issues in the exception message so callers/tests can pattern match
            $issueMessage = $issues -join ' | '
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("Prerequisite checks failed: $issueMessage"),
                'PrerequisiteCheckFailed',
                [System.Management.Automation.ErrorCategory]::NotEnabled,
                $null
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        Write-Information (Format-HydrationDisplayMessage -Message 'Pre-flight checks passed' -Style 'Success' -Emoji '✅') -InformationAction Continue
        return $true
    } catch {
        if ($_.Exception.Message -match "Prerequisite checks failed") {
            throw
        }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Failed to validate prerequisites: $($_.Exception.Message)", $_.Exception),
            'PrerequisiteValidationFailed',
            [System.Management.Automation.ErrorCategory]::NotSpecified,
            $null
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }
}
