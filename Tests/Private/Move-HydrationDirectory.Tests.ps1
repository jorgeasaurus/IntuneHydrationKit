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

    It 'Should throw and preserve existing destination contents when DestinationPath already exists' {
        $workRoot = Join-Path -Path $TestDrive -ChildPath ("move-existing-" + [guid]::NewGuid().ToString('N'))
        $src = Join-Path -Path $workRoot -ChildPath 'OpenIntuneBaseline-main'
        $dest = Join-Path -Path $workRoot -ChildPath '[IHD] ExistingTarget'

        [System.IO.Directory]::CreateDirectory((Join-Path -Path $src -ChildPath 'WINDOWS/SettingsCatalog')) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $src -ChildPath 'WINDOWS/SettingsCatalog/policy.json'), '{"nested":false}')

        [System.IO.Directory]::CreateDirectory($dest) | Out-Null
        $existingFile = Join-Path -Path $dest -ChildPath 'keep-me.txt'
        [System.IO.File]::WriteAllText($existingFile, 'preserve')

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Src = $src; Dst = $dest } {
                Move-HydrationDirectory -SourcePath $Src -DestinationPath $Dst
            }
        } | Should -Throw

        [System.IO.File]::Exists($existingFile) | Should -BeTrue
        [System.IO.File]::ReadAllText($existingFile) | Should -Be 'preserve'
        [System.IO.File]::Exists((Join-Path -Path $src -ChildPath 'WINDOWS/SettingsCatalog/policy.json')) | Should -BeTrue
    }

    It 'Should throw when SourcePath does not exist' {
        $workRoot = Join-Path -Path $TestDrive -ChildPath ("move-missing-" + [guid]::NewGuid().ToString('N'))
        $src = Join-Path -Path $workRoot -ChildPath 'MissingSource'
        $dest = Join-Path -Path $workRoot -ChildPath '[IHD] Dest'

        {
            InModuleScope IntuneHydrationKit -Parameters @{ Src = $src; Dst = $dest } {
                Move-HydrationDirectory -SourcePath $Src -DestinationPath $Dst
            }
        } | Should -Throw

        [System.IO.Directory]::Exists($dest) | Should -BeFalse
    }

    It 'Should copy and then remove the source when the direct move fails' {
        # A missing destination parent makes Directory.Move throw an IOException, as a cross-volume move does.
        $workRoot = Join-Path -Path $TestDrive -ChildPath ("move-fallback-" + [guid]::NewGuid().ToString('N'))
        $src = Join-Path -Path $workRoot -ChildPath 'Source'
        $dest = Join-Path -Path $workRoot -ChildPath 'MissingParent/[IHD] Dest'
        [System.IO.Directory]::CreateDirectory((Join-Path -Path $src -ChildPath 'A/B')) | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $src -ChildPath 'A/B/policy.json'), 'x')

        InModuleScope IntuneHydrationKit -Parameters @{ Src = $src; Dst = $dest } {
            Move-HydrationDirectory -SourcePath $Src -DestinationPath $Dst
        }

        [System.IO.File]::ReadAllText((Join-Path -Path $dest -ChildPath 'A/B/policy.json')) | Should -Be 'x'
        [System.IO.Directory]::Exists($src) | Should -BeFalse
    }
}
