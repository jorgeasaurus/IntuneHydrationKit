function Test-HydrationTuiCancelValue {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()]
        [string]$Value
    )

    if ($null -eq $Value) {
        return $false
    }

    return $Value.Trim() -in @('q', 'quit', 'cancel', 'exit')
}

function Get-HydrationTuiKeyAction {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [System.ConsoleKeyInfo]$KeyInfo
    )

    switch ($KeyInfo.Key) {
        'UpArrow' { return 'MoveUp' }
        'DownArrow' { return 'MoveDown' }
        'Enter' { return 'Confirm' }
        'Escape' { return 'Cancel' }
        'Spacebar' { return 'Toggle' }
    }

    $typedCharacter = $KeyInfo.KeyChar.ToString()
    if ($typedCharacter.Equals('a', [System.StringComparison]::OrdinalIgnoreCase)) {
        return 'SelectAll'
    }

    if ($typedCharacter.Equals('q', [System.StringComparison]::OrdinalIgnoreCase)) {
        return 'Cancel'
    }

    return $null
}

function Read-HydrationTuiInput {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt
    )

    $value = Read-Host -Prompt "$Prompt (q to cancel)"
    if (Test-HydrationTuiCancelValue -Value $value) {
        return [pscustomobject]@{
            Cancelled = $true
            Value     = $null
        }
    }

    return [pscustomobject]@{
        Cancelled = $false
        Value     = $value
    }
}

function Confirm-HydrationTuiChoice {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter()]
        [bool]$Default,

        [Parameter()]
        [bool]$ClearScreen = $true
    )

    $suffix = if ($Default) { '[Y/n]' } else { '[y/N]' }
    if ($ClearScreen) {
        Clear-HydrationTuiScreen
        $null = Show-HydrationTuiHeader
    }

    while ($true) {
        $inputResult = Read-HydrationTuiInput -Prompt "$Prompt $suffix"
        if ($inputResult.Cancelled) {
            return $null
        }

        $value = $inputResult.Value.Trim()
        if ([string]::IsNullOrWhiteSpace($value)) {
            return $Default
        }

        if ($value -in @('y', 'yes')) {
            return $true
        }

        if ($value -in @('n', 'no')) {
            return $false
        }

        Write-Warning 'Enter yes or no.'
    }
}

function Resolve-HydrationTuiOptionSelection {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)]
        [object[]]$Options,

        [Parameter()]
        [AllowEmptyString()]
        [string]$Selection,

        [Parameter()]
        [switch]$AllowAllKeyword
    )

    $tokens = @($Selection -split '[,\s]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($tokens.Count -eq 0) {
        return @()
    }

    $selectedOptions = [System.Collections.Generic.List[object]]::new()
    $selectedNumbers = [System.Collections.Generic.HashSet[int]]::new()

    foreach ($token in $tokens) {
        $trimmedToken = $token.Trim()
        if ($AllowAllKeyword -and $trimmedToken.Equals('all', [System.StringComparison]::OrdinalIgnoreCase)) {
            $trimmedToken = '0'
        }

        $number = 0
        if (-not [int]::TryParse($trimmedToken, [ref]$number)) {
            throw "Invalid selection '$token'. Enter option numbers separated by commas."
        }

        $match = $Options | Where-Object { $_.Number -eq $number } | Select-Object -First 1
        if (-not $match) {
            throw "Invalid option number '$number'."
        }

        if ($selectedNumbers.Add($number)) {
            $selectedOptions.Add($match)
        }
    }

    return $selectedOptions.ToArray()
}

function Set-HydrationTuiMultiSelectToggle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [bool[]]$Checked,

        [Parameter(Mandatory)]
        [int]$SelectedIndex,

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    $Checked[$SelectedIndex] = -not $Checked[$SelectedIndex]
    if (-not ($ExclusiveFirst -and $Checked[$SelectedIndex])) {
        return
    }

    if ($SelectedIndex -eq 0) {
        for ($index = 1; $index -lt $Checked.Count; $index++) {
            $Checked[$index] = $false
        }
        return
    }

    $Checked[0] = $false
}

function Set-HydrationTuiMultiSelectAll {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [bool[]]$Checked,

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    if ($ExclusiveFirst) {
        $Checked[0] = $true
        for ($index = 1; $index -lt $Checked.Count; $index++) {
            $Checked[$index] = $false
        }
        return
    }

    $targetValue = $Checked -contains $false
    for ($index = 0; $index -lt $Checked.Count; $index++) {
        $Checked[$index] = $targetValue
    }
}

function Update-HydrationTuiMultiSelectState {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [int]$SelectedIndex,

        [Parameter(Mandatory)]
        [bool[]]$Checked,

        [Parameter()]
        [AllowNull()]
        [string]$Action,

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    $nextChecked = [bool[]]$Checked.Clone()
    $count = $nextChecked.Count
    if ($count -eq 0) {
        return [pscustomobject]@{
            SelectedIndex = 0
            Checked       = $nextChecked
            Confirmed     = $false
            Cancelled     = $Action -eq 'Cancel'
        }
    }

    $nextSelectedIndex = [Math]::Max(0, [Math]::Min($count - 1, $SelectedIndex))

    switch ($Action) {
        'MoveUp' { $nextSelectedIndex = ($nextSelectedIndex - 1 + $count) % $count }
        'MoveDown' { $nextSelectedIndex = ($nextSelectedIndex + 1) % $count }
        'Toggle' { Set-HydrationTuiMultiSelectToggle -Checked $nextChecked -SelectedIndex $nextSelectedIndex -ExclusiveFirst:$ExclusiveFirst }
        'SelectAll' { Set-HydrationTuiMultiSelectAll -Checked $nextChecked -ExclusiveFirst:$ExclusiveFirst }
        default { Write-Debug "No multi-select state transition for key action '$Action'." }
    }

    return [pscustomobject]@{
        SelectedIndex = $nextSelectedIndex
        Checked       = $nextChecked
        Confirmed     = ($Action -eq 'Confirm') -and ($nextChecked -contains $true)
        Cancelled     = $Action -eq 'Cancel'
    }
}

function Format-HydrationTuiChoiceLine {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Choice,

        [Parameter()]
        [bool]$IsSelected,

        [Parameter()]
        [bool]$IsChecked,

        [Parameter(Mandatory)]
        [hashtable]$Palette,

        [Parameter()]
        [switch]$Multiple
    )

    $prefix = if ($IsSelected) { '  > ' } else { '    ' }
    $style = if ($IsSelected) {
        $Palette.Highlight + $Palette.Bold
    } elseif ($Multiple -and $IsChecked) {
        $Palette.Success
    } else {
        $Palette.Text
    }

    $label = if ($Multiple) {
        $box = if ($IsChecked) { '[x]' } else { '[ ]' }
        "$prefix$box $Choice"
    } else {
        "$prefix$Choice"
    }

    return ('{0}{1}{2}' -f $style, $label, $Palette.Reset)
}

function Show-HydrationTuiSelectFrame {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$Instructions,

        [Parameter(Mandatory)]
        [string[]]$Choices,

        [Parameter(Mandatory)]
        [int]$SelectedIndex,

        [Parameter(Mandatory)]
        [bool[]]$Checked,

        [Parameter(Mandatory)]
        [hashtable]$Palette,

        [Parameter()]
        [switch]$Multiple
    )

    Clear-HydrationTuiScreen
    Show-HydrationTuiHeader
    Show-HydrationTuiPanel -Title $Title -Lines @($Instructions)

    for ($index = 0; $index -lt $Choices.Count; $index++) {
        $line = Format-HydrationTuiChoiceLine `
            -Choice $Choices[$index] `
            -IsSelected ($index -eq $SelectedIndex) `
            -IsChecked $Checked[$index] `
            -Palette $Palette `
            -Multiple:$Multiple
        [Console]::WriteLine($line)
    }
}

function Step-HydrationTuiSingleSelect {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [int]$SelectedIndex,

        [Parameter(Mandatory)]
        [int]$ChoiceCount,

        [Parameter()]
        [AllowNull()]
        [string]$Action
    )

    switch ($Action) {
        'MoveUp' {
            return [pscustomobject]@{ Done = $false; SelectedIndex = ($SelectedIndex - 1 + $ChoiceCount) % $ChoiceCount; Result = $null }
        }
        'MoveDown' {
            return [pscustomobject]@{ Done = $false; SelectedIndex = ($SelectedIndex + 1) % $ChoiceCount; Result = $null }
        }
        'Confirm' {
            return [pscustomobject]@{ Done = $true; SelectedIndex = $SelectedIndex; Result = [pscustomobject]@{ Cancelled = $false; Indices = @($SelectedIndex) } }
        }
        'Cancel' {
            return [pscustomobject]@{ Done = $true; SelectedIndex = $SelectedIndex; Result = [pscustomobject]@{ Cancelled = $true; Indices = @() } }
        }
        default {
            return [pscustomobject]@{ Done = $false; SelectedIndex = $SelectedIndex; Result = $null }
        }
    }
}

function Step-HydrationTuiMultiSelect {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [int]$SelectedIndex,

        [Parameter(Mandatory)]
        [bool[]]$Checked,

        [Parameter()]
        [AllowNull()]
        [string]$Action,

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    $state = Update-HydrationTuiMultiSelectState -SelectedIndex $SelectedIndex -Checked $Checked -Action $Action -ExclusiveFirst:$ExclusiveFirst
    if ($state.Cancelled) {
        return [pscustomobject]@{ Done = $true; SelectedIndex = $state.SelectedIndex; Checked = [bool[]]$state.Checked; Result = [pscustomobject]@{ Cancelled = $true; Indices = @() } }
    }
    if ($state.Confirmed) {
        $selected = @(0..($state.Checked.Count - 1) | Where-Object { $state.Checked[$_] })
        return [pscustomobject]@{ Done = $true; SelectedIndex = $state.SelectedIndex; Checked = [bool[]]$state.Checked; Result = [pscustomobject]@{ Cancelled = $false; Indices = $selected } }
    }

    return [pscustomobject]@{ Done = $false; SelectedIndex = $state.SelectedIndex; Checked = [bool[]]$state.Checked; Result = $null }
}

function Show-HydrationTuiSelect {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string[]]$Choices,

        [Parameter()]
        [switch]$Multiple,

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    if ($Choices.Count -eq 0) {
        return [pscustomobject]@{ Cancelled = $false; Indices = @() }
    }

    $palette = Get-HydrationTuiPalette
    $selectedIndex = 0
    $checked = [bool[]]::new($Choices.Count)
    $instructions = if (-not $Multiple) {
        'Use arrow keys to navigate, Enter to select, q to cancel.'
    } elseif ($ExclusiveFirst) {
        'Space toggles, A selects All, Enter confirms, q cancels.'
    } else {
        'Space toggles, A selects all, Enter confirms, q cancels.'
    }

    try {
        try { [Console]::CursorVisible = $false } catch { $null = $_ }

        while ($true) {
            Show-HydrationTuiSelectFrame `
                -Title $Title `
                -Instructions $instructions `
                -Choices $Choices `
                -SelectedIndex $selectedIndex `
                -Checked $checked `
                -Palette $palette `
                -Multiple:$Multiple

            $action = Get-HydrationTuiKeyAction -KeyInfo ([Console]::ReadKey($true))
            if (-not $Multiple) {
                $step = Step-HydrationTuiSingleSelect -SelectedIndex $selectedIndex -ChoiceCount $Choices.Count -Action $action
                if ($step.Done) { return $step.Result }
                $selectedIndex = $step.SelectedIndex
                continue
            }

            $multiStep = Step-HydrationTuiMultiSelect -SelectedIndex $selectedIndex -Checked $checked -Action $action -ExclusiveFirst:$ExclusiveFirst
            if ($multiStep.Done) { return $multiStep.Result }
            $selectedIndex = $multiStep.SelectedIndex
            $checked = $multiStep.Checked
        }
    } finally {
        try { [Console]::CursorVisible = $true } catch { $null = $_ }
    }
}

function Read-HydrationTuiSingleOption {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [object[]]$Options,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter(Mandatory)]
        [scriptblock]$ConvertOption
    )

    $choices = @($Options | ForEach-Object { $_.Label })

    if (Test-HydrationTuiArrowKeySupport) {
        $selection = Show-HydrationTuiSelect -Title $Title -Choices $choices
        if ($null -eq $selection -or $selection.Cancelled -or $selection.Indices.Count -eq 0) {
            return $null
        }

        return & $ConvertOption $Options[$selection.Indices[0]]
    }

    Show-HydrationTuiOptionPanel -Title $Title -Options $Options

    while ($true) {
        $inputResult = Read-HydrationTuiInput -Prompt $Prompt
        if ($inputResult.Cancelled) {
            return $null
        }

        try {
            $selectedOptions = @(Resolve-HydrationTuiOptionSelection -Options $Options -Selection $inputResult.Value)
            if ($selectedOptions.Count -ne 1) {
                throw 'Select exactly one option.'
            }

            return & $ConvertOption $selectedOptions[0]
        } catch {
            Write-Warning $_.Exception.Message
        }
    }
}

function Read-HydrationTuiArrowMultiOption {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [object[]]$Options,

        [Parameter(Mandatory)]
        [scriptblock]$ConvertOptions,

        [Parameter()]
        [switch]$AllowEmpty,

        [Parameter()]
        [object]$EmptyValue,

        [Parameter()]
        [string]$EmptySelectionWarning = 'Select at least one option.',

        [Parameter()]
        [switch]$ExclusiveFirst
    )

    $choices = @($Options | ForEach-Object { $_.Label })
    while ($true) {
        $selection = Show-HydrationTuiSelect -Title $Title -Choices $choices -Multiple -ExclusiveFirst:$ExclusiveFirst
        if ($null -eq $selection -or $selection.Cancelled) {
            return $null
        }

        if ($selection.Indices.Count -eq 0) {
            if ($AllowEmpty) { return $EmptyValue }
            Write-Warning $EmptySelectionWarning
            continue
        }

        $selectedOptions = @($selection.Indices | ForEach-Object { $Options[$_] })
        return & $ConvertOptions $selectedOptions
    }
}

function Read-HydrationTuiTextMultiOption {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [object[]]$Options,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter(Mandatory)]
        [scriptblock]$ConvertOptions,

        [Parameter()]
        [switch]$AllowEmpty,

        [Parameter()]
        [object]$EmptyValue,

        [Parameter()]
        [string]$EmptySelectionWarning = 'Select at least one option.',

        [Parameter()]
        [switch]$AllowAllKeyword
    )

    Show-HydrationTuiOptionPanel -Title $Title -Options $Options

    while ($true) {
        $inputResult = Read-HydrationTuiInput -Prompt $Prompt
        if ($inputResult.Cancelled) {
            return $null
        }

        try {
            $selectedOptions = @(Resolve-HydrationTuiOptionSelection -Options $Options -Selection $inputResult.Value -AllowAllKeyword:$AllowAllKeyword)
            if ($selectedOptions.Count -eq 0) {
                if ($AllowEmpty) { return $EmptyValue }
                Write-Warning $EmptySelectionWarning
                continue
            }

            return & $ConvertOptions $selectedOptions
        } catch {
            Write-Warning $_.Exception.Message
        }
    }
}

function Read-HydrationTuiMultiOption {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [object[]]$Options,

        [Parameter(Mandatory)]
        [string]$Prompt,

        [Parameter(Mandatory)]
        [scriptblock]$ConvertOptions,

        [Parameter()]
        [switch]$AllowEmpty,

        [Parameter()]
        [object]$EmptyValue,

        [Parameter()]
        [string]$EmptySelectionWarning = 'Select at least one option.',

        [Parameter()]
        [switch]$ExclusiveFirst,

        [Parameter()]
        [switch]$AllowAllKeyword
    )

    if (Test-HydrationTuiArrowKeySupport) {
        return Read-HydrationTuiArrowMultiOption `
            -Title $Title `
            -Options $Options `
            -ConvertOptions $ConvertOptions `
            -AllowEmpty:$AllowEmpty `
            -EmptyValue $EmptyValue `
            -EmptySelectionWarning $EmptySelectionWarning `
            -ExclusiveFirst:$ExclusiveFirst
    }

    return Read-HydrationTuiTextMultiOption `
        -Title $Title `
        -Options $Options `
        -Prompt $Prompt `
        -ConvertOptions $ConvertOptions `
        -AllowEmpty:$AllowEmpty `
        -EmptyValue $EmptyValue `
        -EmptySelectionWarning $EmptySelectionWarning `
        -AllowAllKeyword:$AllowAllKeyword
}
