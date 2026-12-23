function Resolve-HydrationBaselineContext {
    <#
    .SYNOPSIS
        Resolves tenant ID and baseline template directory for baseline importers.
    .DESCRIPTION
        Validates TenantId (falling back to $script:HydrationState.TenantId) and resolves
        BaselinePath from the explicit argument, $script:TemplatesPath, or Get-HydrationModuleRoot.
        Throws terminating errors via CommandRuntime when required values cannot be resolved.
    .OUTPUTS
        PSCustomObject with TenantId and BaselinePath properties.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter()]
        [string]$TenantId,

        [Parameter()]
        [string]$BaselinePath,

        [Parameter(Mandatory)]
        [string]$TemplateSubfolder,

        [Parameter(Mandatory)]
        [string]$Label,

        [Parameter()]
        [switch]$RemoveExisting,

        [Parameter(Mandatory)]
        [System.Management.Automation.PSCmdlet]$CommandRuntime
    )

    $resolvedTenantId = if ($TenantId) { $TenantId } else { $script:HydrationState.TenantId }
    if (-not $resolvedTenantId) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new('TenantId is required. Either connect using Connect-IntuneHydration or specify -TenantId parameter.'),
            'MissingTenantId',
            [System.Management.Automation.ErrorCategory]::InvalidArgument,
            $null
        )
        $CommandRuntime.ThrowTerminatingError($errorRecord)
    }

    $resolvedBaselinePath = $BaselinePath
    if (-not [string]::IsNullOrEmpty($resolvedBaselinePath)) {
        if ([string]::IsNullOrWhiteSpace($resolvedBaselinePath) -or -not (Test-Path -LiteralPath $resolvedBaselinePath -PathType Container)) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new("Specified $Label path not found or is not a directory: '$resolvedBaselinePath'. Refusing to fall back to bundled templates."),
                'BaselinePathNotFound',
                [System.Management.Automation.ErrorCategory]::ObjectNotFound,
                $resolvedBaselinePath
            )
            $CommandRuntime.ThrowTerminatingError($errorRecord)
        }
    }

    if (-not $resolvedBaselinePath) {
        if ($script:TemplatesPath -and (Test-Path -LiteralPath $script:TemplatesPath)) {
            $resolvedBaselinePath = Join-Path -Path $script:TemplatesPath -ChildPath $TemplateSubfolder
        } else {
            $moduleRoot = Get-HydrationModuleRoot
            if ($moduleRoot) {
                $resolvedBaselinePath = Join-Path -Path (Join-Path -Path $moduleRoot -ChildPath 'Templates') -ChildPath $TemplateSubfolder
            } elseif (-not $RemoveExisting) {
                $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new("Cannot determine $Label path. Please specify -BaselinePath parameter."),
                    'BaselinePathNotFound',
                    [System.Management.Automation.ErrorCategory]::ObjectNotFound,
                    $null
                )
                $CommandRuntime.ThrowTerminatingError($errorRecord)
            }
        }
    }

    if (-not $RemoveExisting -and (-not $resolvedBaselinePath -or -not (Test-Path -LiteralPath $resolvedBaselinePath))) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("$Label templates not found at: $resolvedBaselinePath"),
            'BaselineTemplatesNotFound',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound,
            $resolvedBaselinePath
        )
        $CommandRuntime.ThrowTerminatingError($errorRecord)
    }

    return [PSCustomObject]@{
        TenantId     = $resolvedTenantId
        BaselinePath = $resolvedBaselinePath
    }
}
