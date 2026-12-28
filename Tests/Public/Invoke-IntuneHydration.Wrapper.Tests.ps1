#Requires -Modules Pester

Describe 'Invoke-IntuneHydration.ps1 wrapper common parameter forwarding' {
    BeforeAll {
        $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:WrapperSource = Join-Path $script:RepoRoot 'Invoke-IntuneHydration.ps1'
        $script:StubDir = Join-Path $TestDrive 'WrapperStub'
        New-Item -Path $script:StubDir -ItemType Directory -Force | Out-Null

        Copy-Item -Path $script:WrapperSource -Destination (Join-Path $script:StubDir 'Invoke-IntuneHydration.ps1') -Force

        @'
@{
    RootModule        = 'IntuneHydrationKit.psm1'
    ModuleVersion     = '0.0.1'
    GUID              = '11111111-2222-3333-4444-555555555555'
    FunctionsToExport = @('Invoke-IntuneHydration')
}
'@ | Set-Content -Path (Join-Path $script:StubDir 'IntuneHydrationKit.psd1') -Encoding utf8

        @'
function Invoke-IntuneHydration {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$TenantId,
        [switch]$Interactive,
        [switch]$Create,
        [switch]$Delete,
        [switch]$DeviceFilters,
        [string[]]$Platform
    )

    $captured = [ordered]@{}
    foreach ($key in ($PSBoundParameters.Keys | Sort-Object)) {
        $value = $PSBoundParameters[$key]
        $captured[$key] = if ($value -is [System.Management.Automation.SwitchParameter]) { [bool]$value } else { $value }
    }
    $captured['_ConfirmPreference'] = [string]$ConfirmPreference
    $captured['_VerbosePreference'] = [string]$VerbosePreference
    $captured['_WhatIfPreference'] = [bool]$WhatIfPreference
    [System.IO.File]::WriteAllText($env:IHK_WRAPPER_CAPTURE_PATH, ($captured | ConvertTo-Json -Compress))

    return @{ Success = $true }
}
'@ | Set-Content -Path (Join-Path $script:StubDir 'IntuneHydrationKit.psm1') -Encoding utf8

        $script:TestWrapperPath = Join-Path $script:StubDir 'Invoke-IntuneHydration.ps1'
        $script:PwshExecutable = (Get-Process -Id $PID).Path

        function Invoke-StubWrapper {
            param(
                [Parameter(Mandatory)]
                [string]$ScriptBody
            )

            $capturePath = Join-Path $script:StubDir ("capture-$([guid]::NewGuid().ToString('N')).json")
            $runnerPath = Join-Path $script:StubDir ("runner-$([guid]::NewGuid().ToString('N')).ps1")
            $env:IHK_WRAPPER_CAPTURE_PATH = $capturePath
            try {
                $ScriptBody | Set-Content -Path $runnerPath -Encoding utf8
                & $script:PwshExecutable -NoLogo -NoProfile -NonInteractive -File $runnerPath | Out-Null
                $LASTEXITCODE | Should -Be 0
                return Get-Content -Path $capturePath -Raw | ConvertFrom-Json -AsHashtable
            } finally {
                Remove-Item Env:IHK_WRAPPER_CAPTURE_PATH -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Should forward -Confirm, -Verbose, -Debug, and -WhatIf to Invoke-IntuneHydration' {
        $captured = Invoke-StubWrapper -ScriptBody @"
& '$($script:TestWrapperPath)' -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Delete -DeviceFilters -Confirm -Verbose -Debug -WhatIf
"@

        $captured['Confirm'] | Should -BeTrue
        $captured['Verbose'] | Should -BeTrue
        $captured['Debug'] | Should -BeTrue
        $captured['WhatIf'] | Should -BeTrue
        $captured['_ConfirmPreference'] | Should -Be 'Low'
        $captured['_VerbosePreference'] | Should -Be 'Continue'
        $captured['_WhatIfPreference'] | Should -BeTrue
    }

    It 'Should forward explicit -Confirm:$false and preserve caller VerbosePreference' {
        $captured = Invoke-StubWrapper -ScriptBody @"
`$VerbosePreference = 'Continue'
& '$($script:TestWrapperPath)' -TenantId '12345678-1234-1234-1234-123456789abc' -Interactive -Delete -DeviceFilters -Confirm:`$false
"@

        $captured.ContainsKey('Confirm') | Should -BeTrue
        $captured['Confirm'] | Should -BeFalse
        $captured['_ConfirmPreference'] | Should -Be 'None'
        $captured['Verbose'] | Should -BeTrue
        $captured['_VerbosePreference'] | Should -Be 'Continue'
    }
}
