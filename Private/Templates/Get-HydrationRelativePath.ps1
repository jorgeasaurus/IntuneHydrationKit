function Get-HydrationRelativePath {
    <#
    .SYNOPSIS
        Computes a normalized forward-slash path relative to a base directory without leaking parent folders.
    .DESCRIPTION
        Returns the relative path of TargetPath under BasePath using '/' separators, an empty string when
        TargetPath equals BasePath, or $null when TargetPath is not located under BasePath.
    .PARAMETER BasePath
        The root directory path to strip from TargetPath.
    .PARAMETER TargetPath
        The target file or directory path under BasePath.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$BasePath,

        [Parameter(Mandatory)]
        [string]$TargetPath
    )

    $normalizeComparablePath = {
        param([string]$Value)

        if ([string]::IsNullOrWhiteSpace($Value)) {
            return ''
        }

        $cleaned = $Value
        if ($cleaned -match '^\\\\\?\\UNC\\(.*)$') {
            $cleaned = '\\' + $Matches[1]
        } elseif ($cleaned -match '^\\\\[\?\.]\\([A-Za-z]:.*)$') {
            $cleaned = $Matches[1]
        }

        $p = $cleaned -replace '\\', '/'
        $prefix = ''
        if ($p -match '^(//[^/]+/[^/]+)(/.*)?$') {
            $prefix = $Matches[1]
            $rest = if ($Matches[2]) { $Matches[2] } else { '' }
        } elseif ($p -match '^([A-Za-z]:)(/.*)?$') {
            $prefix = $Matches[1] + '/'
            $rest = if ($Matches[2]) { $Matches[2] } else { '' }
        } elseif ($p.StartsWith('/')) {
            $prefix = '/'
            $rest = $p.Substring(1)
        } else {
            $rest = $p
        }

        $stack = [System.Collections.Generic.List[string]]::new()
        foreach ($segment in ($rest -split '/')) {
            if ([string]::IsNullOrEmpty($segment) -or $segment -eq '.') {
                continue
            }
            if ($segment -eq '..') {
                if ($stack.Count -gt 0 -and $stack[$stack.Count - 1] -ne '..') {
                    $stack.RemoveAt($stack.Count - 1)
                } elseif ([string]::IsNullOrEmpty($prefix)) {
                    $stack.Add('..')
                }
                continue
            }
            $stack.Add($segment)
        }

        $joined = $stack -join '/'
        if ([string]::IsNullOrEmpty($prefix)) {
            return $joined
        }
        if ([string]::IsNullOrEmpty($joined)) {
            return $prefix
        }
        if ($prefix.EndsWith('/')) {
            return "$prefix$joined"
        }
        return "$prefix/$joined"
    }

    $isRootedPath = {
        param([string]$Value)
        return ($Value -match '^[A-Za-z]:[\\/]' -or $Value -match '^[/\\]')
    }

    $baseCandidates = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $BasePath) {
        try {
            $resolvedBase = (Resolve-Path -LiteralPath $BasePath -ErrorAction Stop).ProviderPath
            $normResolvedBase = & $normalizeComparablePath $resolvedBase
            if (-not [string]::IsNullOrEmpty($normResolvedBase)) {
                $baseCandidates.Add($normResolvedBase)
            }
        } catch {
            $null = $_
        }
    } elseif (-not (& $isRootedPath $BasePath)) {
        try {
            $unresolvedBase = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BasePath)
            $normUnresolvedBase = & $normalizeComparablePath $unresolvedBase
            if (-not [string]::IsNullOrEmpty($normUnresolvedBase)) {
                $baseCandidates.Add($normUnresolvedBase)
            }
        } catch {
            $null = $_
        }
    }

    $normInputBase = & $normalizeComparablePath $BasePath
    if (-not [string]::IsNullOrEmpty($normInputBase) -and -not $baseCandidates.Contains($normInputBase)) {
        $baseCandidates.Add($normInputBase)
    }

    $targetCandidates = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $TargetPath) {
        try {
            $resolvedTarget = (Resolve-Path -LiteralPath $TargetPath -ErrorAction Stop).ProviderPath
            $normResolvedTarget = & $normalizeComparablePath $resolvedTarget
            if (-not [string]::IsNullOrEmpty($normResolvedTarget)) {
                $targetCandidates.Add($normResolvedTarget)
            }
        } catch {
            $null = $_
        }
    }

    $normInputTarget = & $normalizeComparablePath $TargetPath
    if (-not [string]::IsNullOrEmpty($normInputTarget) -and -not $targetCandidates.Contains($normInputTarget)) {
        $targetCandidates.Add($normInputTarget)
    }

    foreach ($base in $baseCandidates) {
        $comparison = if ($IsWindows -or $IsMacOS -or $base -match '^[A-Za-z]:/' -or $base.StartsWith('//')) {
            [System.StringComparison]::OrdinalIgnoreCase
        } else {
            [System.StringComparison]::Ordinal
        }

        $prefixWithSep = if ($base.EndsWith('/')) { $base } else { "$base/" }

        foreach ($target in $targetCandidates) {
            if ([string]::Equals($target, $base, $comparison)) {
                return ''
            }
            if ($target.StartsWith($prefixWithSep, $comparison)) {
                return $target.Substring($prefixWithSep.Length)
            }
        }
    }

    return $null
}
