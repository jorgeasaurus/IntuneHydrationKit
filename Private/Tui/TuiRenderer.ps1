function Test-HydrationTuiHost {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not [Environment]::UserInteractive) {
        return $false
    }

    try {
        return -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
    } catch {
        return $false
    }
}

function Test-HydrationTuiArrowKeySupport {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-HydrationTuiHost)) {
        return $false
    }

    if ($PSVersionTable.PSVersion.Major -lt 7) {
        return $false
    }

    if ($Host.Name -eq 'Windows PowerShell ISE Host') {
        return $false
    }

    try {
        $null = [Console]::KeyAvailable
        return $true
    } catch {
        return $false
    }
}

function Clear-HydrationTuiScreen {
    [CmdletBinding()]
    param()

    try {
        [Console]::Clear()
    } catch {
        $null = $_
    }
}

function Get-HydrationTuiConsoleInnerWidth {
    [CmdletBinding()]
    [OutputType([int])]
    param()

    try {
        return [Math]::Max(48, [Console]::WindowWidth - 4)
    } catch {
        return 80
    }
}

function Get-HydrationTuiPalette {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $empty = @{
        Reset     = ''
        Bold      = ''
        Dim       = ''
        Text      = ''
        Muted     = ''
        Accent    = ''
        Highlight = ''
        Border    = ''
        Surface   = ''
        Success   = ''
        Warning   = ''
    }

    if (-not (Test-HydrationTuiArrowKeySupport)) {
        return $empty
    }

    $escape = [char]0x1B
    $infoBlue = "$($PSStyle.Foreground.BrightCyan)"
    return @{
        Reset     = "$escape[0m"
        Bold      = "$escape[1m"
        Dim       = "$escape[2m"
        Text      = $infoBlue
        Muted     = "$escape[38;2;127;132;156m"
        Accent    = $infoBlue
        Highlight = "$escape[48;2;69;71;90m$infoBlue"
        Border    = "$escape[38;2;69;71;90m"
        Surface   = "$escape[38;2;180;190;254m"
        Success   = "$escape[38;2;166;227;161m"
        Warning   = "$escape[38;2;249;226;175m"
    }
}

function Get-HydrationTuiAsciiArt {
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $bannerLines = @(
        '██╗██╗  ██╗██████╗ '
        '██║██║  ██║██╔══██╗'
        '██║███████║██║  ██║'
        '██║██╔══██║██║  ██║'
        '██║██║  ██║██████╔╝'
        '╚═╝╚═╝  ╚═╝╚═════╝ '
    )

    return $bannerLines
}

function Get-HydrationTuiGradientString {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter()]
        [int[]]$StartRGB = @(30, 64, 175),

        [Parameter()]
        [int[]]$EndRGB = @(56, 189, 248)
    )

    $palette = Get-HydrationTuiPalette
    if (-not $palette.Reset -or [string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $escape = [char]0x1B
    if ($Text.Length -le 1) {
        return "$escape[38;2;$($StartRGB[0]);$($StartRGB[1]);$($StartRGB[2])m$Text$($palette.Reset)"
    }

    $buffer = [System.Text.StringBuilder]::new($Text.Length * 20)
    for ($index = 0; $index -lt $Text.Length; $index++) {
        $distance = $index / ($Text.Length - 1)
        $red = [int]($StartRGB[0] + (($EndRGB[0] - $StartRGB[0]) * $distance))
        $green = [int]($StartRGB[1] + (($EndRGB[1] - $StartRGB[1]) * $distance))
        $blue = [int]($StartRGB[2] + (($EndRGB[2] - $StartRGB[2]) * $distance))
        $null = $buffer.Append("$escape[38;2;${red};${green};${blue}m$($Text[$index])")
    }

    $null = $buffer.Append($palette.Reset)
    return $buffer.ToString()
}

function Get-HydrationTuiGradientLine {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [char]$Character = ([char]0x2500),

        [Parameter()]
        [int]$Width = 1,

        [Parameter()]
        [int[]]$StartRGB = @(30, 64, 175),

        [Parameter()]
        [int[]]$EndRGB = @(56, 189, 248)
    )

    if ($Width -le 0) {
        return ''
    }

    return Get-HydrationTuiGradientString -Text ([string]::new($Character, $Width)) -StartRGB $StartRGB -EndRGB $EndRGB
}

function Show-HydrationTuiHeader {
    [CmdletBinding()]
    param(
        [Parameter()]
        [string[]]$Lines = @()
    )

    $palette = Get-HydrationTuiPalette
    $consoleWidth = try { [Math]::Max(40, [Console]::WindowWidth) } catch { 80 }
    $centerPad = {
        param([int]$TextWidth)
        [Math]::Max(0, [int](($consoleWidth - $TextWidth) / 2))
    }

    $borderWidth = [Math]::Max(1, [Math]::Min(60, $consoleWidth - 4))
    $gradientTop = Get-HydrationTuiGradientLine -Character ([char]0x2500) -Width $borderWidth
    [Console]::WriteLine('')
    [Console]::WriteLine("$(' ' * (& $centerPad $borderWidth))$gradientTop")

    $bannerLines = Get-HydrationTuiAsciiArt
    $bannerWidth = $bannerLines[0].Length
    $bannerPad = & $centerPad $bannerWidth
    foreach ($line in $bannerLines) {
        [Console]::WriteLine("$(' ' * $bannerPad)$(Get-HydrationTuiGradientString -Text $line)")
    }

    $tagline = 'Intune Hydration Kit'
    [Console]::WriteLine("$(' ' * (& $centerPad $tagline.Length))$($palette.Muted)$tagline$($palette.Reset)")

    $websiteLabel = 'IntuneHydrationKit.com'
    $websiteUrl = 'https://IntuneHydrationKit.com'
    $websiteText = $websiteLabel
    if ($palette.Reset) {
        $escape = [char]0x1B
        $bell = [char]0x07
        $websiteText = "$escape]8;;$websiteUrl$bell$websiteLabel$escape]8;;$bell"
    }
    [Console]::WriteLine("$(' ' * (& $centerPad $websiteLabel.Length))$($palette.Text)$websiteText$($palette.Reset)")

    $credit = 'Made By Jorgeasaurus'
    [Console]::WriteLine("$(' ' * (& $centerPad $credit.Length))$($palette.Muted)$credit$($palette.Reset)")

    foreach ($line in $Lines) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $linePad = & $centerPad $line.Length
        [Console]::WriteLine("$(' ' * $linePad)$($palette.Muted)$line$($palette.Reset)")
    }

    $gradientBottom = Get-HydrationTuiGradientLine -Character ([char]0x2500) -Width $borderWidth
    [Console]::WriteLine("$(' ' * (& $centerPad $borderWidth))$gradientBottom")
    [Console]::WriteLine('')
}

function Show-HydrationTuiPanel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter()]
        [string[]]$Lines = @()
    )

    $palette = Get-HydrationTuiPalette
    $width = Get-HydrationTuiConsoleInnerWidth
    $contentWidth = $width - 4
    $topLeft = [char]0x256D
    $topRight = [char]0x256E
    $bottomLeft = [char]0x2570
    $bottomRight = [char]0x256F
    $horizontal = [char]0x2500
    $vertical = [char]0x2502
    $titleText = " $Title "
    $titleWidth = [Math]::Min($titleText.Length, $contentWidth)
    $leftLine = [Math]::Max(1, [Math]::Floor(($width - 2 - $titleWidth) / 2))
    $rightLine = [Math]::Max(1, $width - 2 - $titleWidth - $leftLine)

    $leftGradient = Get-HydrationTuiGradientLine -Character $horizontal -Width $leftLine
    $rightGradient = Get-HydrationTuiGradientLine -Character $horizontal -Width $rightLine
    $bottomGradient = Get-HydrationTuiGradientLine -Character $horizontal -Width ($width - 2)

    [Console]::WriteLine('')
    [Console]::WriteLine(('  {0}{1}{2}{3}{4}{5}{6}{7}' -f $palette.Surface, $topLeft, $leftGradient, "$($palette.Bold)$($palette.Text)", $titleText, $palette.Reset, $rightGradient, "$($palette.Surface)$topRight$($palette.Reset)"))

    foreach ($line in $Lines) {
        $plainLine = if ($null -eq $line) { '' } else { $line }
        if ($plainLine.Length -gt $contentWidth) {
            $plainLine = $plainLine.Substring(0, [Math]::Max(0, $contentWidth - 3)) + '...'
        }
        [Console]::WriteLine(('  {0}{1}{2} {3}{4}{5} {6}{7}{8}' -f $palette.Surface, $vertical, $palette.Reset, $palette.Text, $plainLine.PadRight($contentWidth), $palette.Reset, $palette.Surface, $vertical, $palette.Reset))
    }

    [Console]::WriteLine(('  {0}{1}{2}{3}{4}' -f $palette.Surface, $bottomLeft, $bottomGradient, $bottomRight, $palette.Reset))
}

function Show-HydrationTuiOptionPanel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [object[]]$Options
    )

    Clear-HydrationTuiScreen
    Show-HydrationTuiHeader
    Show-HydrationTuiPanel -Title $Title -Lines @(
        foreach ($option in $Options) {
            "{0}. {1}" -f $option.Number, $option.Label
        }
    )
}

function Show-HydrationTuiReview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Settings
    )

    $selectedTargets = @(
        foreach ($option in Get-HydrationTuiImportOption) {
            if ($Settings.imports[$option.Key]) {
                $option.Label
            }
        }
    )

    $operation = if ($Settings.options.delete -and $Settings.options.dryRun) {
        'Dry-run delete'
    } elseif ($Settings.options.delete) {
        'Delete'
    } elseif ($Settings.options.dryRun) {
        'Dry-run create'
    } else {
        'Create'
    }

    Clear-HydrationTuiScreen
    $null = Show-HydrationTuiHeader
    $null = Show-HydrationTuiPanel -Title 'Review configuration' -Lines @(
        "Tenant ID: $(Get-HydrationTenantDisplay -TenantId $Settings.tenant.tenantId)"
        'Authentication: interactive'
        "Environment: $($Settings.authentication.environment)"
        "Operation: $operation"
        "Verbose: $($Settings.options.verbose)"
        "Platforms: $($Settings.platforms -join ', ')"
        "Targets: $($selectedTargets -join ', ')"
    )
}
