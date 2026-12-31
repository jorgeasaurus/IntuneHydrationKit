#Requires -Version 7.0

<#
.SYNOPSIS
    Generates Templates/catalog.manifest.json, the machine-readable inventory of the bundled templates.

.DESCRIPTION
    Records the module version, the import keys, the Graph scopes, the Win32 upload policy, and one content hash per file
    under Templates/. Consumers that vendor these templates (the IntuneHydrationKit web app)
    compare their copy against this manifest.

    The hash is the SHA-256 of the file text as UTF-8 without BOM and with LF line endings, so it
    does not depend on the file encoding (UTF-8, UTF-8 BOM, UTF-16 LE) or on Git line-ending
    conversion. Files that are not text (.png) are hashed as raw bytes.

.PARAMETER CheckOnly
    Reports whether the manifest is stale and exits with code 1 if it is, without writing.

.EXAMPLE
    ./scripts/Update-TemplateCatalogManifest.ps1

.EXAMPLE
    ./scripts/Update-TemplateCatalogManifest.ps1 -CheckOnly
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [switch]$CheckOnly,

    [Parameter()]
    [string]$RepoRoot = (Split-Path -Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'

$manifestFileName = 'catalog.manifest.json'
$templatesPath = Join-Path -Path $RepoRoot -ChildPath 'Templates'
$manifestPath = Join-Path -Path $templatesPath -ChildPath $manifestFileName
$textExtensions = @('.json', '.xml', '.txt', '.admx', '.adml', '.ps1')

function Get-NormalizedFileHash {
    param(
        [Parameter(Mandatory)]
        [System.IO.FileInfo]$File
    )

    $bytes = [System.IO.File]::ReadAllBytes($File.FullName)

    if ($File.Extension.ToLowerInvariant() -in $textExtensions) {
        if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
            $text = [System.Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
        } elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
        } else {
            $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        }

        $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($text.Replace("`r`n", "`n"))
    }

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        return [System.BitConverter]::ToString($sha256.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha256.Dispose()
    }
}

function ConvertTo-JsonString {
    param(
        [Parameter(Mandatory)]
        [string]$Value
    )

    $encoder = [System.Text.Encodings.Web.JavaScriptEncoder]::UnsafeRelaxedJsonEscaping
    return '"' + [System.Text.Json.JsonEncodedText]::Encode($Value, $encoder).ToString() + '"'
}

function Join-JsonStringArray {
    param(
        [Parameter(Mandatory)]
        [string[]]$Value
    )

    return ($Value | ForEach-Object { ConvertTo-JsonString -Value $_ }) -join ', '
}

if (-not (Test-Path -Path $templatesPath -PathType Container)) {
    throw "Templates directory not found: $templatesPath"
}

. (Join-Path -Path $RepoRoot -ChildPath 'Private/Configuration/Get-HydrationWorkloadCatalog.ps1')
. (Join-Path -Path $RepoRoot -ChildPath 'Private/Auth/Get-HydrationGraphScopes.ps1')
. (Join-Path -Path $RepoRoot -ChildPath 'Private/WinGet/Get-IntuneWin32UploadPolicy.ps1')

$moduleVersion = (Import-PowerShellDataFile -Path (Join-Path -Path $RepoRoot -ChildPath 'IntuneHydrationKit.psd1')).ModuleVersion
$importKeys = [string[]]@(Get-HydrationWorkloadCatalog | ForEach-Object { $_.ImportKey })
$graphScopes = [string[]]@(Get-HydrationGraphScopes)
[System.Array]::Sort($importKeys, [System.StringComparer]::Ordinal)
[System.Array]::Sort($graphScopes, [System.StringComparer]::Ordinal)

$categoryNames = [string[]]@(Get-ChildItem -Path $templatesPath -Directory | ForEach-Object { $_.Name })
[System.Array]::Sort($categoryNames, [System.StringComparer]::Ordinal)

$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add('{')
$lines.Add('  "schemaVersion": 1,')
$lines.Add("  `"moduleVersion`": $(ConvertTo-JsonString -Value $moduleVersion),")
$lines.Add('  "hashAlgorithm": "sha256 of the text as UTF-8 without BOM and with LF line endings; .png files as raw bytes",')
$lines.Add("  `"importKeys`": [$(Join-JsonStringArray -Value $importKeys)],")
$lines.Add("  `"graphScopes`": [$(Join-JsonStringArray -Value $graphScopes)],")
$lines.Add("  `"win32Upload`": $(Get-IntuneWin32UploadPolicy | ConvertTo-Json -Compress),")
$lines.Add('  "categories": {')

$totalFiles = 0
for ($categoryIndex = 0; $categoryIndex -lt $categoryNames.Count; $categoryIndex++) {
    $categoryName = $categoryNames[$categoryIndex]
    $categoryPath = Join-Path -Path $templatesPath -ChildPath $categoryName
    $hashByPath = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::Ordinal)

    foreach ($file in Get-ChildItem -Path $categoryPath -File -Recurse) {
        $relativePath = [System.IO.Path]::GetRelativePath($categoryPath, $file.FullName).Replace('\', '/')
        $hashByPath[$relativePath] = Get-NormalizedFileHash -File $file
    }

    $relativePaths = [string[]]@($hashByPath.Keys)
    [System.Array]::Sort($relativePaths, [System.StringComparer]::Ordinal)
    $totalFiles += $relativePaths.Count

    $lines.Add("    $(ConvertTo-JsonString -Value $categoryName): {")
    $lines.Add("      `"count`": $($relativePaths.Count),")
    $lines.Add('      "files": {')
    for ($fileIndex = 0; $fileIndex -lt $relativePaths.Count; $fileIndex++) {
        $relativePath = $relativePaths[$fileIndex]
        $separator = if ($fileIndex -lt $relativePaths.Count - 1) { ',' } else { '' }
        $lines.Add("        $(ConvertTo-JsonString -Value $relativePath): `"$($hashByPath[$relativePath])`"$separator")
    }
    $lines.Add('      }')
    $lines.Add($(if ($categoryIndex -lt $categoryNames.Count - 1) { '    },' } else { '    }' }))
}

$lines.Add('  }')
$lines.Add('}')

$newContent = ($lines -join "`n") + "`n"
$currentContent = if (Test-Path -Path $manifestPath -PathType Leaf) {
    (Get-Content -Path $manifestPath -Raw -Encoding utf8).Replace("`r`n", "`n")
} else {
    ''
}

if ($newContent -ceq $currentContent) {
    Write-Information "Template catalog manifest is already in sync ($totalFiles files, module $moduleVersion)." -InformationAction Continue
    return
}

if ($CheckOnly) {
    Write-Information "Templates/$manifestFileName is out of sync with Templates/ or the module version. Run scripts/Update-TemplateCatalogManifest.ps1 and commit the result." -InformationAction Continue
    exit 1
}

if ($PSCmdlet.ShouldProcess($manifestPath, 'Write template catalog manifest')) {
    [System.IO.File]::WriteAllText($manifestPath, $newContent, [System.Text.UTF8Encoding]::new($false))
    Write-Information "Updated Templates/$manifestFileName ($totalFiles files, module $moduleVersion)." -InformationAction Continue
}
