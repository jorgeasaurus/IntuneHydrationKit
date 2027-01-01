function New-HydrationDeleteDecision {
    <#
    .SYNOPSIS
        Creates a closed discriminated union object representing a hydration delete decision.
    .DESCRIPTION
        Returns a [PSCustomObject] tagged with PSTypeName 'IntuneHydrationKit.DeleteDecision' and
        a variant-specific subtype 'IntuneHydrationKit.DeleteDecision.<Kind>'. Preserves the
        established decision properties (IsMatch, NeedsFullObject, Reason, Message,
        MatchesTemplateName, VerificationFailed, ErrorRecord) alongside the canonical Kind tag so
        callers can dispatch exhaustively via `switch ($decision.Kind)`.
    .PARAMETER Kind
        Closed discriminator: Delete, NeedsMarkerVerification, Skip, or VerificationFailed.
    .PARAMETER Reason
        Skip reason when Kind is Skip: TemplateNameSetMissing, TemplateNameNotInScope,
        ImportPrefixMissing, or NotHydrationKitObject.
    .PARAMETER Message
        Human-readable explanation for the decision.
    .PARAMETER MatchesTemplateName
        Indicates whether the object name matched the current template scope.
    .PARAMETER ErrorRecord
        Graph ErrorRecord captured when marker verification fails.
    .PARAMETER HttpStatus
        Optional HTTP status code from a failed marker verification request.
    .PARAMETER ErrorCode
        Optional Graph error code from a failed marker verification request.
    .OUTPUTS
        [PSCustomObject] tagged with IntuneHydrationKit.DeleteDecision.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Delete', 'NeedsMarkerVerification', 'Skip', 'VerificationFailed')]
        [string]$Kind,

        [Parameter()]
        [ValidateSet('TemplateNameSetMissing', 'TemplateNameNotInScope', 'ImportPrefixMissing', 'NotHydrationKitObject')]
        [string]$Reason,

        [Parameter()]
        [AllowEmptyString()]
        [string]$Message,

        [Parameter()]
        [bool]$MatchesTemplateName = $false,

        [Parameter()]
        [AllowNull()]
        [System.Management.Automation.ErrorRecord]$ErrorRecord = $null,

        [Parameter()]
        [AllowNull()]
        [Nullable[int]]$HttpStatus = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$ErrorCode = $null
    )

    if ($Kind -eq 'Skip' -and [string]::IsNullOrWhiteSpace($Reason)) {
        throw [System.ArgumentException]::new("Reason is required when Kind is 'Skip'.", 'Reason')
    }

    $properties = [ordered]@{
        PSTypeName = 'IntuneHydrationKit.DeleteDecision'
        Kind       = $Kind
    }

    # exhaustive: DeleteDecision
    switch ($Kind) {
        'Delete' {
            $properties['IsMatch'] = $true
            $properties['NeedsFullObject'] = $false
            $properties['Reason'] = 'Delete'
            $properties['Message'] = if ($Message) { $Message } else { 'matched hydration delete scope' }
            $properties['MatchesTemplateName'] = $true
            $properties['VerificationFailed'] = $false
        }
        'NeedsMarkerVerification' {
            $properties['IsMatch'] = $false
            $properties['NeedsFullObject'] = $true
            $properties['Reason'] = 'NeedsMarkerVerification'
            $properties['Message'] = if ($Message) { $Message } else { 'requires full object marker verification' }
            $properties['MatchesTemplateName'] = $true
            $properties['VerificationFailed'] = $false
        }
        'Skip' {
            $properties['IsMatch'] = $false
            $properties['NeedsFullObject'] = $false
            $properties['Reason'] = $Reason
            $properties['Message'] = $Message
            $properties['MatchesTemplateName'] = $MatchesTemplateName
            $properties['VerificationFailed'] = $false
        }
        'VerificationFailed' {
            $properties['IsMatch'] = $false
            $properties['NeedsFullObject'] = $true
            $properties['Reason'] = 'MarkerVerificationFailed'
            $properties['Message'] = $Message
            $properties['MatchesTemplateName'] = $MatchesTemplateName
            $properties['VerificationFailed'] = $true
            $properties['ErrorRecord'] = $ErrorRecord
            if ($null -ne $HttpStatus) { $properties['HttpStatus'] = [int]$HttpStatus }
            if (-not [string]::IsNullOrWhiteSpace($ErrorCode)) { $properties['ErrorCode'] = $ErrorCode }
        }
    }

    $decision = [PSCustomObject]$properties
    $decision.PSObject.TypeNames.Insert(0, "IntuneHydrationKit.DeleteDecision.$Kind")
    return $decision
}
