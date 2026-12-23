#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..\..\'
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Move-HydrationDirectory' {
    It 'Should move a directory to a bracketed destination path without matching a sibling folder' {
        $workRoot = Join-Path -Path $TestDrive -ChildPath ("move-bracket-" + [guid]::NewGuid().ToString('N'))
        $src = Join-Path -Path $workRoot -ChildPath 'OpenIntuneBaseline-main'
        $sibling = Join-Path -Path $workRoot -ChildPath 'I Dest'
        $dest = Join-Path -Path $workRoot -ChildPath '[IHD] Dest'

        [System.IO.Directory]::CreateDirectory((Join-Path -Path $src -ChildPath 'WINDOWS')) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $src -ChildPath 'WINDOWS/policy.json'), '{"ok":true}')
        [System.IO.Directory]::CreateDirectory($sibling) | Out-Null

        InModuleScope IntuneHydrationKit -Parameters @{ Src = $src; Dst = $dest } {
            Move-HydrationDirectory -SourcePath $Src -DestinationPath $Dst
        }

        [System.IO.File]::Exists((Join-Path -Path $dest -ChildPath 'WINDOWS/policy.json')) | Should -BeTrue
        [System.IO.Directory]::Exists((Join-Path -Path $sibling -ChildPath 'OpenIntuneBaseline-main')) | Should -BeFalse
    }

    It 'Should copy contents directly without nesting when Directory.Move hits an existing target' {
        $workRoot = Join-Path -Path $TestDrive -ChildPath ("move-fallback-" + [guid]::NewGuid().ToString('N'))
        $src = Join-Path -Path $workRoot -ChildPath 'OpenIntuneBaseline-main'
        $dest = Join-Path -Path $workRoot -ChildPath '[IHD] ExistingPartial'

        [System.IO.Directory]::CreateDirectory((Join-Path -Path $src -ChildPath 'WINDOWS/SettingsCatalog')) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $src -ChildPath 'WINDOWS/SettingsCatalog/policy.json'), '{"nested":false}')

        # Pre-create destination so [System.IO.Directory]::Move throws IOException and exercises the fallback path
        [System.IO.Directory]::CreateDirectory($dest) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $dest -ChildPath 'stale-partial.txt'), 'partial')

        InModuleScope IntuneHydrationKit -Parameters @{ Src = $src; Dst = $dest } {
            Move-HydrationDirectory -SourcePath $Src -DestinationPath $Dst
        }

        [System.IO.File]::Exists((Join-Path -Path $dest -ChildPath 'WINDOWS/SettingsCatalog/policy.json')) | Should -BeTrue
        [System.IO.File]::Exists((Join-Path -Path $dest -ChildPath 'stale-partial.txt')) | Should -BeFalse
        [System.IO.Directory]::Exists((Join-Path -Path $dest -ChildPath 'OpenIntuneBaseline-main')) | Should -BeFalse
    }
}
