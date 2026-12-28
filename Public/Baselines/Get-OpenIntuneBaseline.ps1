function Get-OpenIntuneBaseline {
    <#
    .SYNOPSIS
        Downloads OpenIntuneBaseline repository from GitHub
    .DESCRIPTION
        Downloads and extracts the OpenIntuneBaseline repository containing all baseline policies
    .PARAMETER RepoUrl
        GitHub repository URL (default: https://github.com/jorgeasaurus/OpenIntuneBaseline)
    .PARAMETER Branch
        Branch to download (default: main)
    .PARAMETER DestinationPath
        Path to extract the repository (default: temp directory). If an explicitly supplied path already exists as a file or non-empty directory, -Force is required to overwrite it.
    .PARAMETER Force
        Overwrites an existing file or non-empty DestinationPath without prompting.
    .EXAMPLE
        Get-OpenIntuneBaseline -DestinationPath ./Baselines
    .EXAMPLE
        Get-OpenIntuneBaseline -DestinationPath ./Baselines -Force
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$RepoUrl = "https://github.com/jorgeasaurus/OpenIntuneBaseline",

        [Parameter()]
        [string]$Branch = "main",

        [Parameter()]
        [string]$DestinationPath,

        [Parameter()]
        [switch]$Force
    )

    $stripExtendedPrefix = {
        param([Parameter(Mandatory)][string]$PathValue)
        if ($PathValue -match '^\\\\\?\\UNC\\(.*)$') {
            return '\\' + $Matches[1]
        }
        if ($PathValue -match '^\\\\[\?\.]\\([A-Za-z]:.*)$') {
            return $Matches[1]
        }
        return $PathValue
    }

    $resolveCanonicalPath = {
        param([Parameter(Mandatory)][string]$LiteralPath)

        $full = [System.IO.Path]::GetFullPath((& $stripExtendedPrefix -PathValue $LiteralPath))
        $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        while ($visited.Add($full)) {
            $root = [System.IO.Path]::GetPathRoot($full)
            if ([string]::IsNullOrEmpty($root)) {
                break
            }

            $remainder = $full.Substring($root.Length)
            $segments = @($remainder -split '[\\/]+' | Where-Object { -not [string]::IsNullOrEmpty($_) })
            $current = $root
            $rewritten = $false

            for ($i = 0; $i -lt $segments.Count; $i++) {
                $segment = $segments[$i]
                $candidate = [System.IO.Path]::Combine($current, $segment)

                # Expand Windows 8.3 short segment names when present so aliases match canonical paths
                if ($IsWindows -and $segment -match '~[0-9]' -and $segment -notmatch '[\*\?]' -and [System.IO.Directory]::Exists($current)) {
                    try {
                        $shortNameMatches = @([System.IO.DirectoryInfo]::new($current).GetFileSystemInfos($segment))
                        if ($shortNameMatches.Count -eq 1) {
                            $candidate = $shortNameMatches[0].FullName
                        }
                    } catch {
                        $null = $_
                    }
                }

                $fsi = $null
                if ([System.IO.Directory]::Exists($candidate)) {
                    $fsi = [System.IO.DirectoryInfo]::new($candidate)
                } elseif ([System.IO.File]::Exists($candidate)) {
                    $fsi = [System.IO.FileInfo]::new($candidate)
                } else {
                    $current = $candidate
                    for ($j = $i + 1; $j -lt $segments.Count; $j++) {
                        $current = [System.IO.Path]::Combine($current, $segments[$j])
                    }
                    break
                }

                $targetFull = $null
                if ($fsi.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                    if ($fsi.PSObject.Methods.Name -contains 'ResolveLinkTarget') {
                        try {
                            $resolvedTarget = $fsi.ResolveLinkTarget($true)
                            if ($null -ne $resolvedTarget) {
                                $targetFull = [System.IO.Path]::GetFullPath((& $stripExtendedPrefix -PathValue $resolvedTarget.FullName))
                            }
                        } catch {
                            $targetFull = $null
                        }
                    }

                    if (-not $targetFull) {
                        try {
                            $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
                            $rawTarget = if ($item.Target) { @($item.Target)[0] } else { $null }
                            if ($rawTarget) {
                                $cleanTarget = & $stripExtendedPrefix -PathValue $rawTarget
                                $targetFull = if ([System.IO.Path]::IsPathRooted($cleanTarget)) {
                                    [System.IO.Path]::GetFullPath($cleanTarget)
                                } else {
                                    [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($current, $cleanTarget))
                                }
                            }
                        } catch {
                            $targetFull = $null
                        }
                    }
                }

                if ($targetFull) {
                    for ($j = $i + 1; $j -lt $segments.Count; $j++) {
                        $targetFull = [System.IO.Path]::Combine($targetFull, $segments[$j])
                    }
                    $full = [System.IO.Path]::GetFullPath($targetFull)
                    $rewritten = $true
                    break
                }

                $current = $candidate
            }

            if (-not $rewritten) {
                $full = [System.IO.Path]::GetFullPath($current)
                break
            }
        }

        return $full
    }

    $assertSafeDestinationPath = {
        param(
            [Parameter(Mandatory)][string]$TargetPath,
            [Parameter(Mandatory)][string]$DisplayPath
        )

        $pathComparison = if ($IsWindows -or $IsMacOS) {
            [System.StringComparison]::OrdinalIgnoreCase
        } else {
            [System.StringComparison]::Ordinal
        }
        $dirSeparators = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)

        $rawDestCandidates = @(
            [System.IO.Path]::GetFullPath((& $stripExtendedPrefix -PathValue $TargetPath)),
            (& $resolveCanonicalPath -LiteralPath $TargetPath)
        ) | Select-Object -Unique

        $tempCandidates = @(
            [System.IO.Path]::GetFullPath((& $stripExtendedPrefix -PathValue ([System.IO.Path]::GetTempPath()))).TrimEnd($dirSeparators),
            (& $resolveCanonicalPath -LiteralPath ([System.IO.Path]::GetTempPath())).TrimEnd($dirSeparators)
        ) | Select-Object -Unique

        $isDangerousPath = $false
        foreach ($rawDest in $rawDestCandidates) {
            $candidateRoot = [System.IO.Path]::GetPathRoot($rawDest)
            $normalizedDest = $rawDest.TrimEnd($dirSeparators)
            $normalizedCandidateRoot = if ($candidateRoot) { $candidateRoot.TrimEnd($dirSeparators) } else { '' }
            if ([string]::Equals($normalizedDest, $normalizedCandidateRoot, $pathComparison)) {
                $isDangerousPath = $true
                break
            }

            foreach ($candidateTemp in $tempCandidates) {
                if ([string]::Equals($normalizedDest, $candidateTemp, $pathComparison) -or
                    $candidateTemp.StartsWith("$normalizedDest$([System.IO.Path]::DirectorySeparatorChar)", $pathComparison)) {
                    $isDangerousPath = $true
                    break
                }
            }
            if ($isDangerousPath) {
                break
            }
        }

        if ($isDangerousPath) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.ArgumentException]::new("Refusing to use '$DisplayPath' as DestinationPath because it is a filesystem root or contains the system temporary directory.", 'DestinationPath'),
                'InvalidDestinationPath',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $DisplayPath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
    }

    $getDestinationState = {
        param([Parameter(Mandatory)][string]$TargetPath)

        $exists = Test-Path -LiteralPath $TargetPath
        $isContainer = $false
        $hasContent = $false

        if ($exists) {
            $isContainer = Test-Path -LiteralPath $TargetPath -PathType Container
            if ($isContainer) {
                try {
                    $existingChild = Get-ChildItem -LiteralPath $TargetPath -Force -ErrorAction Stop | Select-Object -First 1
                    $hasContent = ($null -ne $existingChild)
                } catch {
                    $hasContent = $true
                }
            } else {
                $hasContent = $true
            }
        }

        return @{
            Exists             = $exists
            IsContainer        = $isContainer
            HasExistingContent = $hasContent
        }
    }

    $isExplicitDestination = $PSBoundParameters.ContainsKey('DestinationPath')
    if ($isExplicitDestination) {
        if ([string]::IsNullOrWhiteSpace($DestinationPath)) {
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.ArgumentException]::new('DestinationPath cannot be empty or whitespace.', 'DestinationPath'),
                'InvalidDestinationPath',
                [System.Management.Automation.ErrorCategory]::InvalidArgument,
                $DestinationPath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
    } else {
        $DestinationPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("OpenIntuneBaseline-" + [guid]::NewGuid().ToString('N'))
    }

    $provider = $null
    $drive = $null
    $resolvedDestinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DestinationPath, [ref]$provider, [ref]$drive)
    if ($provider -and $provider.Name -ne 'FileSystem') {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.ArgumentException]::new("DestinationPath '$DestinationPath' must resolve to a FileSystem path.", 'DestinationPath'),
            'InvalidDestinationPath',
            [System.Management.Automation.ErrorCategory]::InvalidArgument,
            $DestinationPath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    & $assertSafeDestinationPath -TargetPath $resolvedDestinationPath -DisplayPath $DestinationPath

    $initialState = & $getDestinationState -TargetPath $resolvedDestinationPath
    if ($initialState.Exists -and $isExplicitDestination -and $initialState.HasExistingContent -and -not $Force) {
        $existingKind = if ($initialState.IsContainer) { 'and is not empty' } else { 'as a file' }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.IO.IOException]::new("Destination path '$DestinationPath' already exists $existingKind. Specify -Force to overwrite it."),
            'DestinationPathAlreadyExists',
            [System.Management.Automation.ErrorCategory]::ResourceExists,
            $DestinationPath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $zipUrl = "$RepoUrl/archive/refs/heads/$Branch.zip"
    $runId = [guid]::NewGuid().ToString('N')
    $safeBranch = $Branch -replace '[^a-zA-Z0-9._-]', '_'
    $zipPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "OpenIntuneBaseline-$safeBranch-$runId.zip"
    $stagingPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "OpenIntuneBaseline-staging-$runId"

    $shouldProcessAction = if ($initialState.Exists -and $initialState.HasExistingContent) {
        "Overwrite existing path and extract OpenIntuneBaseline from '$RepoUrl'"
    } else {
        "Download and extract OpenIntuneBaseline from '$RepoUrl'"
    }

    if (-not $PSCmdlet.ShouldProcess($DestinationPath, $shouldProcessAction)) {
        return $DestinationPath
    }

    try {
        Write-Information (Format-HydrationDisplayMessage -Message "Downloading OpenIntuneBaseline from $zipUrl" -Style 'Info' -Emoji '📥') -InformationAction Continue

        # Download the repository
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing -ErrorAction Stop

        # Stage extraction in temp so a failed download/extract never wipes an existing destination
        Expand-Archive -LiteralPath $zipPath -DestinationPath $stagingPath -Force -ErrorAction Stop

        # GitHub archives extract to a single top-level subfolder; unwrap it when present
        $extractedItems = if ([System.IO.Directory]::Exists($stagingPath)) {
            @(Get-ChildItem -LiteralPath $stagingPath -Force)
        } else {
            @()
        }
        $sourceRoot = if ($extractedItems.Count -eq 1 -and $extractedItems[0].PSIsContainer) {
            $extractedItems[0].FullName
        } else {
            $stagingPath
        }

        # An archive without content must not replace what is there
        if ($initialState.HasExistingContent -and
            (-not [System.IO.Directory]::Exists($sourceRoot) -or [System.Linq.Enumerable]::Count([System.IO.Directory]::EnumerateFiles($sourceRoot, '*', [System.IO.SearchOption]::AllDirectories)) -eq 0)) {
            throw "The archive from $zipUrl contains no files. '$DestinationPath' was not changed."
        }

        # Re-check path safety and destination state right before placement to avoid TOCTOU races during download
        & $assertSafeDestinationPath -TargetPath $resolvedDestinationPath -DisplayPath $DestinationPath

        $liveState = & $getDestinationState -TargetPath $resolvedDestinationPath
        if ($liveState.Exists -and $isExplicitDestination -and $liveState.HasExistingContent -and -not $Force) {
            $existingKind = if ($liveState.IsContainer) { 'and is not empty' } else { 'as a file' }
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.IO.IOException]::new("Destination path '$DestinationPath' already exists $existingKind. Specify -Force to overwrite it."),
                'DestinationPathAlreadyExists',
                [System.Management.Automation.ErrorCategory]::ResourceExists,
                $DestinationPath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }

        if ($liveState.Exists) {
            if ($liveState.IsContainer -and -not $liveState.HasExistingContent) {
                # Keep the existing empty directory in place (preserves ACLs and works even if it is $PWD)
                if ([System.IO.Directory]::Exists($sourceRoot)) {
                    $placedChildren = [System.Collections.Generic.List[string]]::new()
                    try {
                        foreach ($entry in [System.IO.Directory]::EnumerateFileSystemEntries($sourceRoot)) {
                            $targetChildPath = [System.IO.Path]::Combine($resolvedDestinationPath, [System.IO.Path]::GetFileName($entry))
                            $placedChildren.Add($targetChildPath)
                            if ([System.IO.Directory]::Exists($entry)) {
                                Move-HydrationDirectory -SourcePath $entry -DestinationPath $targetChildPath
                            } else {
                                try {
                                    [System.IO.File]::Move($entry, $targetChildPath)
                                } catch [System.IO.IOException] {
                                    [System.IO.File]::Copy($entry, $targetChildPath, $true)
                                }
                            }
                        }
                    } catch {
                        foreach ($placedChild in $placedChildren) {
                            if (Test-Path -LiteralPath $placedChild) {
                                Remove-Item -LiteralPath $placedChild -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
                            }
                        }
                        throw
                    }
                }
            } else {
                # Move existing destination aside on the same volume so a failed placement can roll back
                $parentDir = Split-Path -Path $resolvedDestinationPath -Parent
                $backupPath = [System.IO.Path]::Combine($parentDir, ".oib-backup-$runId")
                $placementStarted = $false
                $placed = $false

                # The finally block also runs on Ctrl+C, so a stopped run puts the previous content back
                try {
                    if ([System.IO.Directory]::Exists($resolvedDestinationPath)) {
                        [System.IO.Directory]::Move($resolvedDestinationPath, $backupPath)
                    } elseif ([System.IO.File]::Exists($resolvedDestinationPath)) {
                        [System.IO.File]::Move($resolvedDestinationPath, $backupPath)
                    } elseif (Test-Path -LiteralPath $resolvedDestinationPath) {
                        Remove-Item -LiteralPath $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                    }

                    $placementStarted = $true
                    Move-HydrationDirectory -SourcePath $sourceRoot -DestinationPath $resolvedDestinationPath
                    $placed = $true
                } finally {
                    $backupExists = Test-Path -LiteralPath $backupPath
                    if (-not $placed) {
                        if (($placementStarted -or $backupExists) -and (Test-Path -LiteralPath $resolvedDestinationPath)) {
                            Remove-Item -LiteralPath $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
                        }
                        if ($backupExists) {
                            try {
                                if ([System.IO.Directory]::Exists($backupPath)) {
                                    [System.IO.Directory]::Move($backupPath, $resolvedDestinationPath)
                                } else {
                                    [System.IO.File]::Move($backupPath, $resolvedDestinationPath)
                                }
                            } catch {
                                Write-Warning "Failed to restore previous destination from '$backupPath': $($_.Exception.Message)"
                            }
                        }
                    } elseif ($backupExists) {
                        try {
                            Remove-Item -LiteralPath $backupPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                        } catch {
                            Write-Warning "Could not remove the backup of the previous destination at '$backupPath': $($_.Exception.Message)"
                        }
                    }
                }
            }
        } else {
            $parentDir = Split-Path -Path $resolvedDestinationPath -Parent
            if ($parentDir -and -not [System.IO.Directory]::Exists($parentDir)) {
                [System.IO.Directory]::CreateDirectory($parentDir) | Out-Null
            }
            if ([System.IO.Directory]::Exists($sourceRoot)) {
                try {
                    Move-HydrationDirectory -SourcePath $sourceRoot -DestinationPath $resolvedDestinationPath
                } catch {
                    if (Test-Path -LiteralPath $resolvedDestinationPath) {
                        Remove-Item -LiteralPath $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
                    }
                    throw
                }
            }
        }

        Write-Information (Format-HydrationDisplayMessage -Message "OpenIntuneBaseline downloaded to: $DestinationPath" -Style 'Success' -Emoji '✅') -InformationAction Continue

        return $DestinationPath
    } catch {
        if ($_.FullyQualifiedErrorId -like 'DestinationPathAlreadyExists*' -or $_.FullyQualifiedErrorId -like 'InvalidDestinationPath*') {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Failed to download OpenIntuneBaseline: $($_.Exception.Message)", $_.Exception),
            'BaselineDownloadFailed',
            [System.Management.Automation.ErrorCategory]::ConnectionError,
            $null
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    } finally {
        if (Test-Path -LiteralPath $zipPath) {
            Remove-Item -LiteralPath $zipPath -Force -Confirm:$false -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stagingPath) {
            Remove-Item -LiteralPath $stagingPath -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
        }
    }
}
