function Get-WinGetRemediationDefinition {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('system', 'user')]
        [string]$Scope,

        [Parameter(Mandatory)]
        [psobject[]]$TemplateSet
    )

    $packageScope = if ($Scope -eq 'system') { 'machine' } else { 'user' }
    $packageIdentifiers = @(
        $TemplateSet |
            Where-Object { [string]$_.package.match.scope -eq $packageScope } |
            ForEach-Object { [string]$_.packageIdentifier } |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Sort-Object -Unique
    )

    # Only a custom import prefix (strict mode) names the remediations: the default keeps the unprefixed
    # names that existing tenants already hold.
    $namePrefix = if ($script:StrictImportPrefix -eq $true) { $script:ImportPrefix } else { '' }

    return [PSCustomObject]@{
        Scope              = $Scope
        DisplayName        = "${namePrefix}WinGet App Updates ($([cultureinfo]::InvariantCulture.TextInfo.ToTitleCase($Scope)))"
        RunAsAccount       = if ($Scope -eq 'system') { 'system' } else { 'user' }
        PackageIdentifiers = $packageIdentifiers
        Description        = if ($packageIdentifiers.Count -gt 0) { New-WinGetRemediationDescription -Scope $Scope -PackageIdentifiers $packageIdentifiers } else { $null }
    }
}
