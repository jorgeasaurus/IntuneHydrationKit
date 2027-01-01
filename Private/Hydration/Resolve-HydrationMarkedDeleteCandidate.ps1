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

    if ($deleteDecision.Kind -ne 'NeedsMarkerVerification' -or [string]::IsNullOrWhiteSpace($FullObjectUri)) {
        return $deleteDecision
    }

    try {
        $fullObject = Invoke-HydrationGraphRequest -Method GET -Uri $FullObjectUri -NoRetry -ErrorAction Stop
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

        $errorDetail = if (Get-Command -Name 'Get-GraphErrorDetail' -ErrorAction SilentlyContinue) {
            Get-GraphErrorDetail -ErrorRecord $_
        } else {
            $fallbackMessage = if (Get-Command -Name 'Get-GraphErrorMessage' -ErrorAction SilentlyContinue) {
                Get-GraphErrorMessage -ErrorRecord $_
            } else {
                $_.Exception.Message
            }
            [pscustomobject]@{ Message = $fallbackMessage; HttpStatus = $null; ErrorCode = $null }
        }
        Write-Warning "Could not verify hydration marker for '$Name' from $FullObjectUri`: $($errorDetail.Message)"
        return New-HydrationDeleteDecision `
            -Kind VerificationFailed `
            -Message "Could not verify ownership; not deleted: $($errorDetail.Message)" `
            -MatchesTemplateName $deleteDecision.MatchesTemplateName `
            -ErrorRecord $_ `
            -HttpStatus $errorDetail.HttpStatus `
            -ErrorCode $errorDetail.ErrorCode
    }
}
