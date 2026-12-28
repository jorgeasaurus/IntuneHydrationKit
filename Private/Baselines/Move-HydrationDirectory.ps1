function Move-HydrationDirectory {
    <#
    .SYNOPSIS
        Moves a directory to a literal destination path, falling back to a non-nesting recursive copy across volumes.
    .DESCRIPTION
        Uses .NET System.IO APIs exclusively so PowerShell wildcard characters (*, ?, [, ]) in either
        SourcePath or DestinationPath are always treated literally. On cross-volume IOException, cleans up
        any partial destination directory and copies the source contents directly into DestinationPath
        without nesting the source folder name inside it, then removes the source.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$SourcePath,

        [Parameter(Mandatory)]
        [string]$DestinationPath
    )

    $copyDirectoryLiteral = {
        param(
            [Parameter(Mandatory)][string]$SourceDir,
            [Parameter(Mandatory)][string]$TargetDir
        )

        [System.IO.Directory]::CreateDirectory($TargetDir) | Out-Null

        foreach ($file in [System.IO.Directory]::EnumerateFiles($SourceDir)) {
            $destFile = [System.IO.Path]::Combine($TargetDir, [System.IO.Path]::GetFileName($file))
            [System.IO.File]::Copy($file, $destFile, $true)
        }

        foreach ($subDir in [System.IO.Directory]::EnumerateDirectories($SourceDir)) {
            $destSubDir = [System.IO.Path]::Combine($TargetDir, [System.IO.Path]::GetFileName($subDir))
            & $copyDirectoryLiteral -SourceDir $subDir -TargetDir $destSubDir
        }
    }

    try {
        [System.IO.Directory]::Move($SourcePath, $DestinationPath)
        return
    } catch [System.IO.IOException] {
        # Only fall back to recursive copy when the destination does not exist and the source does
        # (for example, a cross-volume move). Do not delete a pre-existing destination directory.
        if (-not [System.IO.Directory]::Exists($SourcePath) -or
            [System.IO.Directory]::Exists($DestinationPath) -or
            [System.IO.File]::Exists($DestinationPath)) {
            throw
        }
        $null = $_
    }

    & $copyDirectoryLiteral -SourceDir $SourcePath -TargetDir $DestinationPath
    try {
        [System.IO.Directory]::Delete($SourcePath, $true)
    } catch {
        Write-Warning "Copied '$SourcePath' to '$DestinationPath', but could not remove the source: $($_.Exception.Message)"
    }
}
