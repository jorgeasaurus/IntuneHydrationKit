function Get-HydrationModuleRoot {
    <#
    .SYNOPSIS
        Returns the module root directory containing IntuneHydrationKit.psd1.
    .DESCRIPTION
        Returns $script:ModuleRoot when loaded via IntuneHydrationKit.psm1, or walks
        upward from $PSScriptRoot until IntuneHydrationKit.psd1 is found when files
        are dot-sourced directly in tests.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($script:ModuleRoot -and (Test-Path -Path $script:ModuleRoot)) {
        return $script:ModuleRoot
    }

    $current = $PSScriptRoot
    while (-not [string]::IsNullOrWhiteSpace($current)) {
        if (Test-Path -Path (Join-Path -Path $current -ChildPath 'IntuneHydrationKit.psd1')) {
            return $current
        }

        $parent = Split-Path -Path $current -Parent
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
            break
        }
        $current = $parent
    }

    return (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent)
}
