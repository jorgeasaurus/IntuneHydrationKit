#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/WinGet/Get-IntuneWinUploadUriDiagnostic.ps1
    $script:FakeUri = 'https://fakeacct01.blob.core.windows.net/fakecontainer/fake.intunewin.bin?sv=2023-11-03&st=2026-12-08T17:40:00Z&se=2026-12-08T18:40:00Z&sr=b&sp=rw&sig=SECRETSIG'
}

Describe 'Get-IntuneWinUploadUriDiagnostic' {
    It 'Should return the host and the allowlisted SAS fields' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri $script:FakeUri -Now ([datetimeoffset]'2026-12-08T17:42:00Z')

        @($result.Keys) | Should -Be @('host', 'sv', 'st', 'se', 'sp', 'sasExpiresInSeconds', 'sasParams')
        $result.host | Should -Be 'fakeacct01.blob.core.windows.net'
        $result.sv | Should -Be '2023-11-03'
        $result.st | Should -Be '2026-12-08T17:40:00Z'
        $result.se | Should -Be '2026-12-08T18:40:00Z'
        $result.sp | Should -Be 'rw'
        $result.sasExpiresInSeconds | Should -Be 3480
        ($result.Values -join ' ') | Should -Not -Match 'SECRETSIG|fakecontainer|sig='
    }

    It 'Should list the SAS parameter names sorted and without values' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri 'https://fakeacct01.blob.core.windows.net/fakecontainer/fake.bin?sv=2026-06-06&si=fakepolicy&sr=b&sig=FAKESIG'

        $result.sasParams | Should -BeExactly 'si,sig,sr,sv'
        ($result.Values -join ' ') | Should -Not -Match 'FAKESIG|fakepolicy'
    }

    It 'Should drop a valueless token and names that are not short lowercase words' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri 'https://fakeacct01.blob.core.windows.net/c/b?sv=1&LEAKEDTOKEN&sig=FAKESIG&Upper=1&sig=again&averyveryverylongname=1'

        $result.sasParams | Should -BeExactly 'sig,sv'
        ($result.Values -join ' ') | Should -Not -Match 'LEAKEDTOKEN|FAKESIG|Upper|averyveryverylongname'
    }

    It 'Should give a negative sasExpiresInSeconds for an expired SAS' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri $script:FakeUri -Now ([datetimeoffset]'2026-12-08T19:00:00Z')

        $result.sasExpiresInSeconds | Should -Be -1200
    }

    It 'Should leave sasExpiresInSeconds empty when se does not parse' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri 'https://fakeacct01.blob.core.windows.net/c/b?sv=2023-11-03&se=notadate&sig=SECRETSIG'

        $result.se | Should -Be 'notadate'
        $result.sasExpiresInSeconds | Should -Be ''
    }

    It 'Should return empty fields for a value that is not a URL' {
        $result = Get-IntuneWinUploadUriDiagnostic -Uri 'not a url sig=SECRETSIG'

        $result.host | Should -Be ''
        ($result.Values -join '') | Should -Be ''
    }
}
