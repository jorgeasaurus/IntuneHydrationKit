function Resolve-HydrationMarkedDeleteCandidate {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [string]$Description,

        [Parameter()]
        [string]$Notes,

        [Parameter()]
        [AllowEmptyCollection()]
        [AllowNull()]
        [System.Collections.Generic.HashSet[string]]$KnownTemplateNames,

        [Parameter()]
        [string]$FullObjectUri,

        [Parameter()]
        [switch]$MobileAppName
    )

    $deleteDecision = Resolve-HydrationDeleteDecision `
        -Name $Name `
        -Description $Description `
        -Notes $Notes `
        -KnownTemplateNames $KnownTemplateNames `
        -MobileAppName:$MobileAppName

    if (-not $deleteDecision.NeedsFullObject -or [string]::IsNullOrWhiteSpace($FullObjectUri)) {
        return $deleteDecision
    }

    try {
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $fullObject = Invoke-MgGraphRequest -Method GET -Uri $FullObjectUri -ErrorAction Stop
        return Resolve-HydrationDeleteDecision `
            -Name $Name `
            -Description $fullObject.description `
            -Notes $fullObject.notes `
            -KnownTemplateNames $KnownTemplateNames `
            -MobileAppName:$MobileAppName
    } catch {
        $isNotFound = (Get-Command -Name 'Test-GraphResourceNotFound' -ErrorAction SilentlyContinue) -and (Test-GraphResourceNotFound -ErrorRecord $_)
        if ($isNotFound) {
            Write-Verbose "Object '$Name' ($FullObjectUri) was not found while verifying hydration marker; skipping."
            return $deleteDecision
        }

        $errorMessage = if (Get-Command -Name 'Get-GraphErrorMessage' -ErrorAction SilentlyContinue) {
            Get-GraphErrorMessage -ErrorRecord $_
        } else {
            $_.Exception.Message
        }
        Write-Warning "Could not verify hydration marker for '$Name' from $FullObjectUri`: $errorMessage"
        return [pscustomobject]@{
            IsMatch             = $false
            NeedsFullObject     = $true
            Reason              = 'MarkerVerificationFailed'
            Message             = "Could not verify ownership; not deleted: $errorMessage"
            MatchesTemplateName = $deleteDecision.MatchesTemplateName
            VerificationFailed  = $true
            ErrorRecord         = $_
        }
    }
}
