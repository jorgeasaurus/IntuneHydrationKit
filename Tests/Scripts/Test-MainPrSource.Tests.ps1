#Requires -Modules Pester

Describe 'Test-MainPrSource' {
    BeforeAll {
        $script:ScriptPath = Join-Path $PSScriptRoot '../../scripts/ci/Test-MainPrSource.ps1'
        $script:Repository = 'jorgeasaurus/IntuneHydrationKit'

        function Invoke-GuardScript {
            param(
                [string]$BaseRef,
                [string]$HeadRef,
                [string]$HeadRepository = $script:Repository
            )

            $variables = @{
                BASE_REF          = $BaseRef
                HEAD_REF          = $HeadRef
                HEAD_REPOSITORY   = $HeadRepository
                TARGET_REPOSITORY = $script:Repository
            }
            $previous = @{}
            foreach ($name in $variables.Keys) {
                $previous[$name] = [Environment]::GetEnvironmentVariable($name)
                [Environment]::SetEnvironmentVariable($name, $variables[$name])
            }
            try {
                $output = & pwsh -NoLogo -NoProfile -File $script:ScriptPath 2>&1 | Out-String
                return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output }
            }
            finally {
                foreach ($name in $previous.Keys) {
                    [Environment]::SetEnvironmentVariable($name, $previous[$name])
                }
            }
        }
    }

    It 'Should pass base <BaseRef> head <HeadRef> from <HeadRepository> (<Rule>)' -ForEach @(
        @{ BaseRef = 'dev'; HeadRef = 'feature/x'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit'; Rule = 'does not apply' }
        @{ BaseRef = 'main'; HeadRef = 'dev'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit'; Rule = 'release merge from dev' }
        @{ BaseRef = 'main'; HeadRef = 'backmerge/foo'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit'; Rule = 'backmerge/* branch' }
        @{ BaseRef = 'main'; HeadRef = 'hotfix/urgent'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit'; Rule = 'hotfix/* branch' }
        @{ BaseRef = 'main'; HeadRef = 'hotfix/[x]'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit'; Rule = 'hotfix/* branch' }
        @{ BaseRef = 'main'; HeadRef = 'dev'; HeadRepository = 'Jorgeasaurus/IntuneHydrationKit'; Rule = 'release merge from dev' }
    ) {
        $result = Invoke-GuardScript -BaseRef $BaseRef -HeadRef $HeadRef -HeadRepository $HeadRepository

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match ([regex]::Escape($Rule))
        $result.Output | Should -Not -Match '::error::'
    }

    It 'Should fail base main head <HeadRef> from <HeadRepository>' -ForEach @(
        @{ HeadRef = 'dev'; HeadRepository = 'someone/IntuneHydrationKit' }
        @{ HeadRef = 'feature/x'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit' }
        @{ HeadRef = 'Dev'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit' }
        @{ HeadRef = 'backmerge/'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit' }
        @{ HeadRef = 'hotfixfoo'; HeadRepository = 'jorgeasaurus/IntuneHydrationKit' }
        @{ HeadRef = "hotfix/x`n"; HeadRepository = 'jorgeasaurus/IntuneHydrationKit' }
    ) {
        $result = Invoke-GuardScript -BaseRef 'main' -HeadRef $HeadRef -HeadRepository $HeadRepository

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^::error::'
        $result.Output | Should -Match 'Retarget this pull request to dev'
    }
}
