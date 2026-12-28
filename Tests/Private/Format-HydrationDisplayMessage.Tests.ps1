#Requires -Modules Pester

Describe 'Format-HydrationDisplayMessage outside Pester' {
    BeforeAll {
        # The function returns plain text early when Pester is loaded, so these cases run in a new process.
        $script:Path = (Resolve-Path "$PSScriptRoot/../../Private/Hydration/Format-HydrationDisplayMessage.ps1").Path
        function Invoke-InNewProcess {
            param([string]$Setup, [string]$Path = $script:Path)
            $command = "`$env:NO_COLOR = ''; . '$($Path -replace "'", "''")'; $Setup; (Format-HydrationDisplayMessage -Message 'Hello' -Emoji '') -replace [char]27, 'ESC'"
            return (& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command $command 2>&1) -join "`n"
        }
    }

    It 'Should return the plain message when $PSStyle does not exist (PowerShell 7.0 and 7.1)' {
        # $PSStyle is constant, so read a variable that does not exist instead
        $copy = Join-Path $TestDrive 'NoPSStyle.ps1'
        Set-Content -LiteralPath $copy -Encoding utf8 -Value ((Get-Content -LiteralPath $script:Path -Raw -Encoding utf8) -replace '\$PSStyle\b', '$NoSuchVariable')

        Invoke-InNewProcess -Setup '$null = 1' -Path $copy | Should -BeExactly 'Hello'
    }

    It 'Should return the plain message when output rendering is PlainText' {
        Invoke-InNewProcess -Setup "`$PSStyle.OutputRendering = 'PlainText'" | Should -BeExactly 'Hello'
    }

    It 'Should add color when output rendering is Ansi' {
        Invoke-InNewProcess -Setup "`$PSStyle.OutputRendering = 'Ansi'" | Should -BeLike 'ESC*Hello*ESC*'
    }

    It 'Should not name the OutputRendering type, which PowerShell 7.0 cannot resolve' {
        Get-Content -LiteralPath $script:Path -Raw | Should -Not -Match '\[System\.Management\.Automation\.OutputRendering\]'
    }
}
