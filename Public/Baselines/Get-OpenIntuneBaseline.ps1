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
        $DestinationPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "OpenIntuneBaseline"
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

    $pathComparison = if ($IsWindows -or $IsMacOS) {
        [System.StringComparison]::OrdinalIgnoreCase
    } else {
        [System.StringComparison]::Ordinal
    }
    $dirSeparators = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $normalizedDestination = [System.IO.Path]::GetFullPath($resolvedDestinationPath).TrimEnd($dirSeparators)
    $destinationRoot = [System.IO.Path]::GetPathRoot($resolvedDestinationPath)
    $normalizedRoot = if ($destinationRoot) { $destinationRoot.TrimEnd($dirSeparators) } else { '' }
    $normalizedTempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath()).TrimEnd($dirSeparators)

    $isFilesystemRoot = [string]::Equals($normalizedDestination, $normalizedRoot, $pathComparison)
    $isTempOrAncestor = [string]::Equals($normalizedDestination, $normalizedTempRoot, $pathComparison) -or
        $normalizedTempRoot.StartsWith("$normalizedDestination$([System.IO.Path]::DirectorySeparatorChar)", $pathComparison)

    if ($isFilesystemRoot -or $isTempOrAncestor) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.ArgumentException]::new("Refusing to use '$DestinationPath' as DestinationPath because it is a filesystem root or contains the system temporary directory.", 'DestinationPath'),
            'InvalidDestinationPath',
            [System.Management.Automation.ErrorCategory]::InvalidArgument,
            $DestinationPath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $destinationExists = Test-Path -LiteralPath $resolvedDestinationPath
    $isContainer = $false
    $hasExistingContent = $false
    if ($destinationExists) {
        $isContainer = Test-Path -LiteralPath $resolvedDestinationPath -PathType Container
        if ($isContainer) {
            try {
                $existingChild = Get-ChildItem -LiteralPath $resolvedDestinationPath -Force -ErrorAction Stop | Select-Object -First 1
                $hasExistingContent = ($null -ne $existingChild)
            } catch {
                $hasExistingContent = $true
            }
        } else {
            $hasExistingContent = $true
        }

        if ($isExplicitDestination -and $hasExistingContent -and -not $Force) {
            $existingKind = if ($isContainer) { 'and is not empty' } else { 'as a file' }
            $errorRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.IO.IOException]::new("Destination path '$DestinationPath' already exists $existingKind. Specify -Force to overwrite it."),
                'DestinationPathAlreadyExists',
                [System.Management.Automation.ErrorCategory]::ResourceExists,
                $DestinationPath
            )
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
    }

    $zipUrl = "$RepoUrl/archive/refs/heads/$Branch.zip"
    $runId = [guid]::NewGuid().ToString('N')
    $safeBranch = $Branch -replace '[^a-zA-Z0-9._-]', '_'
    $zipPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "OpenIntuneBaseline-$safeBranch-$runId.zip"
    $stagingPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "OpenIntuneBaseline-staging-$runId"

    $shouldProcessAction = if ($destinationExists -and $hasExistingContent) {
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
        $extractedItems = if (Test-Path -LiteralPath $stagingPath -PathType Container) {
            @(Get-ChildItem -LiteralPath $stagingPath -Force)
        } else {
            @()
        }
        $sourceRoot = if ($extractedItems.Count -eq 1 -and $extractedItems[0].PSIsContainer) {
            $extractedItems[0].FullName
        } else {
            $stagingPath
        }

        if (Test-Path -LiteralPath $resolvedDestinationPath) {
            if ($isContainer -and -not $hasExistingContent) {
                # Keep the existing empty directory in place (preserves ACLs and works even if it is $PWD)
                if (Test-Path -LiteralPath $sourceRoot -PathType Container) {
                    foreach ($child in @(Get-ChildItem -LiteralPath $sourceRoot -Force)) {
                        $targetChildPath = Join-Path -Path $resolvedDestinationPath -ChildPath $child.Name
                        try {
                            Move-Item -LiteralPath $child.FullName -Destination $targetChildPath -Confirm:$false -ErrorAction Stop
                        } catch [System.IO.IOException] {
                            Copy-Item -LiteralPath $child.FullName -Destination $targetChildPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                        }
                    }
                }
            } else {
                Remove-Item -LiteralPath $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                if (Test-Path -LiteralPath $sourceRoot) {
                    try {
                        Move-Item -LiteralPath $sourceRoot -Destination $resolvedDestinationPath -Confirm:$false -ErrorAction Stop
                    } catch [System.IO.IOException] {
                        Copy-Item -LiteralPath $sourceRoot -Destination $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                    }
                }
            }
        } else {
            $parentDir = Split-Path -Path $resolvedDestinationPath -Parent
            if ($parentDir -and -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
                [System.IO.Directory]::CreateDirectory($parentDir) | Out-Null
            }
            if (Test-Path -LiteralPath $sourceRoot) {
                try {
                    Move-Item -LiteralPath $sourceRoot -Destination $resolvedDestinationPath -Confirm:$false -ErrorAction Stop
                } catch [System.IO.IOException] {
                    Copy-Item -LiteralPath $sourceRoot -Destination $resolvedDestinationPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                }
            }
        }

        Write-Information (Format-HydrationDisplayMessage -Message "OpenIntuneBaseline downloaded to: $DestinationPath" -Style 'Success' -Emoji '✅') -InformationAction Continue

        return $DestinationPath
    } catch {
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

