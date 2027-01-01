#Requires -Version 7.0
#Requires -Modules InvokeBuild

<#
.SYNOPSIS
    InvokeBuild script for IntuneHydrationKit
.DESCRIPTION
    Defines build tasks for testing, analyzing, building, and publishing the module.
#>

# Build configuration
$ModuleName = 'IntuneHydrationKit'
$SourcePath = $BuildRoot
$BuildPath = Join-Path -Path $BuildRoot -ChildPath 'build'
$ModuleBuildPath = Join-Path -Path $BuildPath -ChildPath $ModuleName
$TestResultsPath = Join-Path -Path $BuildPath -ChildPath 'TestResults'

# Files and folders to include in the build
$ModuleFiles = @(
    'IntuneHydrationKit.psd1'
    'IntuneHydrationKit.psm1'
    'settings.schema.json'
    'media/IHTLogoClearLight.png'
)

$ModuleFolders = @(
    'Public'
    'Private'
    'Templates'
)

# Synopsis: Remove build artifacts
Add-BuildTask Clean {
    if (Test-Path -Path $BuildPath) {
        Write-Build Yellow "Removing build directory: $BuildPath"
        Remove-Item -Path $BuildPath -Recurse -Force
    }
}

# Synopsis: Run PSScriptAnalyzer
Add-BuildTask Analyze {
    Write-Build White "Running PSScriptAnalyzer..."

    $settingsPath = Join-Path -Path $SourcePath -ChildPath 'PSScriptAnalyzerSettings.psd1'
    $analyzerParams = @{
        Settings = $settingsPath
    }

    # Exclude build output and generated directories from analysis
    $excludePaths = @(
        (Join-Path $SourcePath 'build')
        (Join-Path $SourcePath 'TestResults')
        (Join-Path $SourcePath 'TestConfigs')
        (Join-Path $SourcePath 'Logs')
        (Join-Path $SourcePath 'Reports')
    )
    $dirSep = [System.IO.Path]::DirectorySeparatorChar

    $results = Get-ChildItem -Path $SourcePath -Include '*.ps1', '*.psm1', '*.psd1' -Recurse |
        Where-Object {
            $excludePath = $false
            foreach ($ep in $excludePaths) {
                if ($_.FullName.StartsWith("$ep$dirSep", [System.StringComparison]::OrdinalIgnoreCase)) {
                    $excludePath = $true
                    break
                }
            }
            -not $excludePath
        } |
        ForEach-Object { Invoke-ScriptAnalyzer -Path $_.FullName @analyzerParams }

    if ($results) {
        $results | Format-Table -AutoSize
        $errorCount = ($results | Where-Object { $_.Severity -eq 'Error' }).Count
        $warningCount = ($results | Where-Object { $_.Severity -eq 'Warning' }).Count

        Write-Build Yellow "PSScriptAnalyzer found $errorCount errors and $warningCount warnings"

        # Existing function names use plural nouns, including exported Import-HydrationSettings
        # and Test-IntunePrerequisites. Renaming them is a breaking change, so this rule stays
        # allowlisted until those names can change in a dedicated release.
        $allowedWarningRules = @(
            'PSUseSingularNouns'
        )
        $blockingWarnings = @($results | Where-Object { $_.Severity -eq 'Warning' -and $_.RuleName -notin $allowedWarningRules })

        if ($errorCount -gt 0 -or $blockingWarnings.Count -gt 0) {
            throw "PSScriptAnalyzer found $errorCount errors and $($blockingWarnings.Count) blocking warnings. Please fix them before building."
        }
    } else {
        Write-Build Green "PSScriptAnalyzer found no issues"
    }
}

# Synopsis: Run Pester tests
Add-BuildTask Test {
    Write-Build White "Running Pester tests..."

    # Ensure test results directory exists
    if (-not (Test-Path -Path $TestResultsPath)) {
        New-Item -Path $TestResultsPath -ItemType Directory -Force | Out-Null
    }

    $pesterConfig = New-PesterConfiguration
    $pesterConfig.Run.Path = Join-Path -Path $SourcePath -ChildPath 'Tests'
    $pesterConfig.Run.Exit = $false
    $pesterConfig.Run.PassThru = $true
    $pesterConfig.Output.Verbosity = 'Detailed'
    $pesterConfig.TestResult.Enabled = $true
    $pesterConfig.TestResult.OutputPath = Join-Path -Path $TestResultsPath -ChildPath 'TestResults.xml'
    $pesterConfig.TestResult.OutputFormat = 'NUnitXml'

    # Import the module for testing
    $modulePath = Join-Path -Path $SourcePath -ChildPath 'IntuneHydrationKit.psd1'
    if (Test-Path $modulePath) {
        Import-Module $modulePath -Force
    }

    $testResult = Invoke-Pester -Configuration $pesterConfig

    if (($testResult.FailedCount + $testResult.FailedBlocksCount + $testResult.FailedContainersCount) -gt 0) {
        throw "Pester run failed: $($testResult.FailedCount) failed test(s), $($testResult.FailedBlocksCount) failed block(s), $($testResult.FailedContainersCount) failed container(s), of $($testResult.TotalCount) total tests"
    }

    Write-Build Green "All $($testResult.PassedCount) tests passed"
}

# Synopsis: Fail when Public/ exports are out of sync with IntuneHydrationKit.psd1 and .psm1
Add-BuildTask ExportSync {
    & pwsh -NoLogo -NoProfile -File (Join-Path -Path $SourcePath -ChildPath 'scripts/Sync-PublicFunctionExports.ps1') -CheckOnly
    if ($LASTEXITCODE -ne 0) {
        throw 'Public function exports are out of sync. Run scripts/Sync-PublicFunctionExports.ps1 and commit the result.'
    }
}

# Synopsis: Fail when Templates/catalog.manifest.json does not match Templates/
Add-BuildTask CatalogManifest {
    & pwsh -NoLogo -NoProfile -File (Join-Path -Path $SourcePath -ChildPath 'scripts/Update-TemplateCatalogManifest.ps1') -CheckOnly
    if ($LASTEXITCODE -ne 0) {
        throw 'Templates/catalog.manifest.json is stale. Run scripts/Update-TemplateCatalogManifest.ps1 and commit the result.'
    }
}

# Synopsis: Build the module for distribution
Add-BuildTask Build Clean, CatalogManifest, {
    Write-Build White "Building module to: $ModuleBuildPath"

    # Create build directory
    New-Item -Path $ModuleBuildPath -ItemType Directory -Force | Out-Null

    # Copy module files
    foreach ($file in $ModuleFiles) {
        $sourceFilePath = Join-Path -Path $SourcePath -ChildPath $file
        if (Test-Path $sourceFilePath) {
            $destFilePath = Join-Path -Path $ModuleBuildPath -ChildPath $file
            $destDirectory = Split-Path -Path $destFilePath -Parent
            if (-not (Test-Path -Path $destDirectory)) {
                New-Item -Path $destDirectory -ItemType Directory -Force | Out-Null
            }
            Copy-Item -Path $sourceFilePath -Destination $destFilePath -Force
            Write-Build Gray "  Copied: $file"
        } else {
            Write-Build Yellow "  Warning: $file not found"
        }
    }

    # Copy module folders
    foreach ($folder in $ModuleFolders) {
        $sourceFolderPath = Join-Path -Path $SourcePath -ChildPath $folder
        if (Test-Path $sourceFolderPath) {
            $destFolderPath = Join-Path -Path $ModuleBuildPath -ChildPath $folder
            Copy-Item -Path $sourceFolderPath -Destination $destFolderPath -Recurse -Force
            Write-Build Gray "  Copied: $folder/"
        } else {
            Write-Build Yellow "  Warning: $folder/ not found"
        }
    }

    # Validate the built module
    Write-Build White "Validating built module..."
    $builtManifest = Join-Path -Path $ModuleBuildPath -ChildPath 'IntuneHydrationKit.psd1'
    $manifestData = Test-ModuleManifest -Path $builtManifest -ErrorAction Stop
    Write-Build Green "Module validated: $($manifestData.Name) v$($manifestData.Version)"
}

# Synopsis: Publish module to PSGallery
Add-BuildTask Publish Build, {
    Write-Build White "Publishing to PSGallery..."

    $apiKey = $env:PSGALLERY_API_KEY
    if (-not $apiKey) {
        throw "PSGALLERY_API_KEY environment variable not set"
    }

    $publishParams = @{
        Path        = $ModuleBuildPath
        NuGetApiKey = $apiKey
        ErrorAction = 'Stop'
    }

    Publish-Module @publishParams
    Write-Build Green "Module published to PSGallery"
}

# Synopsis: Get module version from manifest
Add-BuildTask GetVersion {
    $manifestPath = Join-Path -Path $SourcePath -ChildPath 'IntuneHydrationKit.psd1'
    $manifestData = Import-PowerShellDataFile -Path $manifestPath
    $version = $manifestData.ModuleVersion

    Write-Build Green "Module version: $version"

    # Output for GitHub Actions
    if ($env:GITHUB_OUTPUT) {
        "version=$version" | Out-File -FilePath $env:GITHUB_OUTPUT -Append
    }

    return $version
}

# Synopsis: Get release notes from manifest
Add-BuildTask GetReleaseNotes {
    $manifestPath = Join-Path -Path $SourcePath -ChildPath 'IntuneHydrationKit.psd1'
    $manifestData = Import-PowerShellDataFile -Path $manifestPath
    $releaseNotes = $manifestData.PrivateData.PSData.ReleaseNotes

    Write-Build White "Release Notes:"
    Write-Build Gray $releaseNotes

    # Output for GitHub Actions using a unique heredoc delimiter so multiline notes stay intact
    if ($env:GITHUB_OUTPUT) {
        $delimiter = 'EOF_{0}' -f [guid]::NewGuid().ToString('N')
        while ($releaseNotes -and $releaseNotes.Contains($delimiter)) {
            $delimiter = 'EOF_{0}' -f [guid]::NewGuid().ToString('N')
        }
        @(
            "release_notes<<$delimiter"
            $releaseNotes
            $delimiter
        ) | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8NoBOM
    }

    return $releaseNotes
}

# Synopsis: Default task - run tests and build
Add-BuildTask . Analyze, ExportSync, Test, Build

# Synopsis: CI task - full validation without publishing
Add-BuildTask CI Analyze, ExportSync, Test, Build

# Synopsis: Release task - build and publish
Add-BuildTask Release Analyze, ExportSync, Test, Publish
