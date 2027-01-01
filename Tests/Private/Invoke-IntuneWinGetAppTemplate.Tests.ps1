#Requires -Modules Pester

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' '..'
    Get-Module -Name IntuneHydrationKit | Remove-Module -Force -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulePath 'IntuneHydrationKit.psd1') -Force
}

Describe 'Invoke-IntuneWinGetAppTemplate' {
    BeforeAll {
        $script:testWorkingRoot = Join-Path $PSScriptRoot '../../build/PesterArtifacts/Invoke-IntuneWinGetAppTemplate'
        if (Test-Path -Path $script:testWorkingRoot) {
            Remove-Item -Path $script:testWorkingRoot -Recurse -Force
        }

        $null = New-Item -Path $script:testWorkingRoot -ItemType Directory -Force

        function New-TestWinGetTemplate {
            param(
                [Parameter(Mandatory)]
                [string]$WorkingRoot
            )

            return [pscustomobject]@{
                templateId        = 'test-app'
                packageIdentifier = 'Test.App'
                displayName       = 'Test App'
                publisher         = 'Test Publisher'
                description       = 'Test app description'
                TemplatePath      = Join-Path $WorkingRoot 'test-app.json'
                install           = [pscustomobject]@{
                    experience      = 'system'
                    restartBehavior = 'suppress'
                }
                uninstall         = [pscustomobject]@{
                    behavior = 'allow'
                }
                requirements      = [pscustomobject]@{
                    minimumSupportedWindowsRelease = 'W10_22H2'
                    architectures                  = @('x64')
                    minimumFreeDiskSpaceInMB       = 1024
                    minimumMemoryInMB              = 2048
                }
                metadata          = [pscustomobject]@{
                    placeholders = [pscustomobject]@{
                        owner       = 'Test Owner'
                        scopeTagIds = @('1')
                    }
                }
                icon              = [pscustomobject]@{
                    sourceType = 'none'
                    fileName   = $null
                }
            }
        }
    }

    Context 'packageIdentifier validation' {
        It 'throws terminating error when packageIdentifier is missing' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)
                $workingDirectory = $WorkingRoot

                $template = [pscustomobject]@{
                    templateId = 'test-app'
                }

                { Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $workingDirectory } |
                    Should -Throw '*missing or blank packageIdentifier*'
            }
        }

        It 'throws terminating error when packageIdentifier is blank' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)
                $workingDirectory = $WorkingRoot

                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = ''
                }

                { Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $workingDirectory } |
                    Should -Throw '*missing or blank packageIdentifier*'
            }
        }

        It 'throws terminating error when packageIdentifier is whitespace-only' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)
                $workingDirectory = $WorkingRoot

                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = '   '
                }

                { Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $workingDirectory } |
                    Should -Throw '*missing or blank packageIdentifier*'
            }
        }

        It 'does not throw when packageIdentifier is valid' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)

                Mock New-WinGetWrapperFiles {
                    [pscustomobject]@{
                        InstallScriptPath   = Join-Path $WorkingRoot 'content\Install-WinGetPackage.ps1'
                        UninstallScriptPath = Join-Path $WorkingRoot 'content\Uninstall-WinGetPackage.ps1'
                    }
                } -ParameterFilter { $Path -and $Template }

                Mock New-IntuneWinPackagingContext { } -ParameterFilter { $SourcePath -and $OutputPath }
                Mock New-IntuneWinPackage { } -ParameterFilter { $PackagingContext }
                Mock New-WinGetOwnershipNotes { '' }
                Mock Get-WinGetDetectionRules { @() }
                Mock Get-RequirementArchitecture { 'x64' }
                Mock New-IntuneWin32AppPayload { [pscustomobject]@{ appVersion = '1.0.0' } }
                Mock Invoke-HydrationGraphRequest { [pscustomobject]@{ id = '00000000-0000-0000-0000-000000000001' } }
                Mock Publish-IntuneWin32AppContent { [pscustomobject]@{ ContentVersionId = '1' } }
                Mock Write-HydrationLog { }

                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = 'Test.App'
                    publisher         = 'Test Publisher'
                    description       = 'Test app description'
                    TemplatePath      = Join-Path $WorkingRoot 'test-app.json'
                    resolvedPackage   = [pscustomobject]@{
                        packageVersion    = '1.0.0'
                        manifestSource    = [pscustomobject]@{
                            repository  = 'microsoft/winget-pkgs'
                            ref         = 'master'
                            packagePath = 'manifests/t/Test/App'
                            versionPath = 'manifests/t/Test/App/1.0.0'
                        }
                        selectedInstaller = [pscustomobject]@{
                            Architecture    = 'x64'
                            Scope           = 'machine'
                            InstallerLocale = 'en-US'
                            InstallerType   = 'exe'
                            InstallerUrl    = 'https://example.test/app.exe'
                        }
                    }
                    package           = [pscustomobject]@{
                        match = [pscustomobject]@{
                            architectures = @('x64')
                            scope         = 'machine'
                            locale        = 'en-US'
                        }
                    }
                    install           = [pscustomobject]@{
                        experience      = 'system'
                        restartBehavior = 'suppress'
                    }
                    uninstall         = [pscustomobject]@{
                        behavior = 'allow'
                    }
                    requirements      = [pscustomobject]@{
                        minimumSupportedWindowsRelease = 'W10_22H2'
                        architectures                  = @('x64')
                        minimumFreeDiskSpaceInMB       = 1024
                        minimumMemoryInMB              = 2048
                    }
                    metadata          = [pscustomobject]@{
                        placeholders = [pscustomobject]@{
                            owner       = 'Test Owner'
                            scopeTagIds = @('1')
                        }
                    }
                    icon              = [pscustomobject]@{
                        sourceType = 'none'
                        fileName   = $null
                    }
                }

                { Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $WorkingRoot } |
                    Should -Not -Throw
            }
        }

        It 'returns a failed result when a template lacks bundled resolvedPackage metadata' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)

                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = 'Test.App'
                }

                $result = Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $WorkingRoot

                $result.Action | Should -Be 'Failed'
                $result.Status | Should -BeLike '*Open an issue requesting this app or submit a PR*'
            }
        }

        It 'uses resolved template metadata instead of live GitHub manifest resolution' {
            InModuleScope IntuneHydrationKit -Parameters @{ WorkingRoot = $script:testWorkingRoot } {
                param($WorkingRoot)

                Mock New-WinGetWrapperFiles {
                    [pscustomobject]@{
                        InstallScriptPath   = Join-Path $WorkingRoot 'content\Install-WinGetPackage.ps1'
                        UninstallScriptPath = Join-Path $WorkingRoot 'content\Uninstall-WinGetPackage.ps1'
                    }
                } -ParameterFilter { $Path -and $Template }
                Mock New-IntuneWinPackagingContext { } -ParameterFilter { $PackageMetadata.PackageVersion -eq 'latest' }
                Mock New-IntuneWinPackage { } -ParameterFilter { $PackagingContext }
                Mock New-WinGetOwnershipNotes { '' }
                Mock Get-WinGetDetectionRules { @() }
                Mock Get-RequirementArchitecture { 'x64' }
                Mock New-IntuneWin32AppPayload { [pscustomobject]@{ appVersion = 'latest' } }
                Mock Invoke-HydrationGraphRequest { [pscustomobject]@{ id = '00000000-0000-0000-0000-000000000001' } }
                Mock Publish-IntuneWin32AppContent { [pscustomobject]@{ ContentVersionId = '1' } }
                Mock Write-HydrationLog { }

                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = 'Test.App'
                    displayName       = 'Test App'
                    publisher         = 'Test Publisher'
                    description       = 'Test app description'
                    TemplatePath      = Join-Path $WorkingRoot 'test-app.json'
                    package           = [pscustomobject]@{
                        match = [pscustomobject]@{
                            architectures  = @('x64')
                            installerTypes = @('exe')
                            scope          = 'machine'
                            locale         = 'en-US'
                        }
                    }
                    resolvedPackage   = [pscustomobject]@{
                        packageVersion    = 'latest'
                        manifestSource    = [pscustomobject]@{
                            repository  = 'microsoft/winget-pkgs'
                            ref         = 'master'
                            packagePath = 'manifests/t/Test/App'
                            versionPath = 'manifests/t/Test/App'
                        }
                        selectedInstaller = [pscustomobject]@{
                            Architecture         = 'x64'
                            Scope                = 'machine'
                            InstallerLocale      = 'en-US'
                            InstallerType        = 'exe'
                            InstallerUrl         = $null
                            InstallerSha256      = $null
                            ProductCode          = $null
                            PackageFamilyName    = $null
                            NestedInstallerType  = $null
                            AppsAndFeaturesEntry = @()
                        }
                    }
                    install           = [pscustomobject]@{
                        experience      = 'system'
                        restartBehavior = 'suppress'
                    }
                    uninstall         = [pscustomobject]@{
                        behavior = 'allow'
                    }
                    requirements      = [pscustomobject]@{
                        minimumSupportedWindowsRelease = 'W10_22H2'
                        architectures                  = @('x64')
                    }
                    metadata          = [pscustomobject]@{
                        placeholders = [pscustomobject]@{
                            owner       = ''
                            scopeTagIds = @()
                        }
                    }
                    icon              = [pscustomobject]@{
                        sourceType = 'none'
                        fileName   = $null
                    }
                }

                { Invoke-IntuneWinGetAppTemplate -Template $template -DisplayName 'Test App' -WorkingDirectory $WorkingRoot } |
                    Should -Not -Throw
            }
        }

        It 'fails fast when resolved template metadata is missing core nodes' {
            InModuleScope IntuneHydrationKit {
                $template = [pscustomobject]@{
                    templateId        = 'test-app'
                    packageIdentifier = 'Test.App'
                    displayName       = 'Test App'
                    publisher         = 'Test Publisher'
                    description       = 'Test app description'
                    package           = [pscustomobject]@{
                        match = [pscustomobject]@{
                            locale = 'en-US'
                        }
                    }
                    resolvedPackage   = [pscustomobject]@{
                        packageVersion = 'latest'
                        manifestSource = [pscustomobject]@{
                            repository    = 'microsoft/winget-pkgs'
                            ref           = 'master'
                            packagePath   = 'manifests/t/Test/App'
                            versionPath   = 'manifests/t/Test/App'
                            installerFile = $null
                            localeFile    = $null
                        }
                    }
                }

                { New-WinGetPackageMetadataFromTemplate -Template $template } |
                    Should -Throw '*resolvedPackage metadata is incomplete*'
            }
        }

        It 'does not fail a successful import when staging cleanup fails' {
            $template = New-TestWinGetTemplate -WorkingRoot $script:testWorkingRoot

            InModuleScope IntuneHydrationKit -Parameters @{
                WorkingRoot = $script:testWorkingRoot
                Template    = $template
            } {
                param($WorkingRoot, $Template)

                Mock New-WinGetPackageMetadataFromTemplate {
                    [pscustomobject]@{
                        PackageIdentifier = 'Test.App'
                        PackageVersion    = '1.0.0'
                        Publisher         = 'Test Publisher'
                        ManifestPath      = 'manifests/t/Test/App/1.0.0'
                        SelectedInstaller = [pscustomobject]@{
                            Architecture    = 'x64'
                            Scope           = 'machine'
                            InstallerLocale = 'en-US'
                            InstallerType   = 'exe'
                            InstallerUrl    = 'https://example.test/app.exe'
                        }
                    }
                }
                Mock New-WinGetWrapperFiles {
                    [pscustomobject]@{
                        InstallScriptPath   = Join-Path $WorkingRoot 'content\Install-WinGetPackage.ps1'
                        UninstallScriptPath = Join-Path $WorkingRoot 'content\Uninstall-WinGetPackage.ps1'
                    }
                } -ParameterFilter { $Path -and $Template }

                Mock New-IntuneWinPackagingContext {
                    [pscustomobject]@{
                        SourcePath = $SourcePath
                        OutputPath = $OutputPath
                    }
                }
                Mock New-IntuneWinPackage {
                    [pscustomobject]@{
                        OutputPath      = Join-Path $WorkingRoot 'test-app.intunewin'
                        SetupFile       = 'Install-WinGetPackage.ps1'
                        UnencryptedSize = 1024
                    }
                } -ParameterFilter { $PackagingContext }
                Mock New-WinGetOwnershipNotes { '' }
                Mock Get-WinGetDetectionRules { @() }
                Mock Get-RequirementArchitecture { 'x64' }
                Mock New-IntuneWin32AppPayload { [pscustomobject]@{ appVersion = '1.0.0'; rules = @() } }
                Mock Invoke-HydrationGraphRequest { [pscustomobject]@{ id = '00000000-0000-0000-0000-000000000001' } }
                Mock Publish-IntuneWin32AppContent { [pscustomobject]@{ ContentVersionId = '1'; ContentFileId = 'file-1'; UploadedChunkCount = 1; PackagePath = 'package' } }
                Mock Write-HydrationLog { }
                Mock Test-Path { $true } -ParameterFilter { $Path -like (Join-Path $WorkingRoot 'test-app-*') }
                Mock Remove-Item {
                    throw 'locked staging'
                } -ParameterFilter { $Path -like (Join-Path $WorkingRoot 'test-app-*') }

                $previousErrorActionPreference = $ErrorActionPreference
                try {
                    $ErrorActionPreference = 'Stop'
                    $result = Invoke-IntuneWinGetAppTemplate -Template $Template -DisplayName 'Test App' -WorkingDirectory $WorkingRoot
                } finally {
                    $ErrorActionPreference = $previousErrorActionPreference
                }

                $result.Action | Should -Be 'Created'
                $result.Id | Should -Be '00000000-0000-0000-0000-000000000001'
            }
        }
    }

    Context 'app attempts' {
        BeforeAll {
            $script:E1 = 'Win32 content upload failed in 3 of 3 app attempts. Attempts: 1=azureStorageUriRenewalFailed, 2=renewalRefused, 3=azureStorageUriRenewalFailed (same-URL retries 5 per request, one renewUpload per attempt).'
            $script:E2 = 'Win32 content upload failed in app attempt 1 of 3 (renewalRefused). The deleted app app-1 was still in the tenant after 60 s, so no new app was created. Attempts: 1=renewalRefused.'

            # Runs one import against a fake Graph. Each app attempt's upload follows one outcome:
            # 'ok', a recreate reason (the typed IntuneWin32ContentAttemptFailed), or 'other' (an untyped error).
            function Invoke-AttemptScenario {
                param([string[]]$Outcomes, [switch]$DeleteFails, [switch]$NeverGone, [int]$PostFailsAt)

                $template = New-TestWinGetTemplate -WorkingRoot $script:testWorkingRoot
                InModuleScope IntuneHydrationKit -Parameters @{
                    WorkingRoot = $script:testWorkingRoot
                    Template    = $template
                    Outcomes    = $Outcomes
                    DeleteFails = [bool]$DeleteFails
                    NeverGone   = [bool]$NeverGone
                    PostFailsAt = $PostFailsAt
                } {
                    param($WorkingRoot, $Template, $Outcomes, $DeleteFails, $NeverGone, $PostFailsAt)

                    $fake = @{
                        Outcomes    = $Outcomes
                        DeleteFails = $DeleteFails
                        NeverGone   = $NeverGone
                        PostFailsAt = $PostFailsAt
                        PostCount   = 0
                        AppCount    = 0
                        Calls       = [System.Collections.Generic.List[string]]::new()
                        PostBodies  = [System.Collections.Generic.List[object]]::new()
                        Logged      = [System.Collections.Generic.List[string]]::new()
                    }
                    $script:AttemptFake = $fake

                    Mock New-WinGetPackageMetadataFromTemplate {
                        [pscustomobject]@{
                            PackageIdentifier = 'Test.App'
                            PackageVersion    = '1.0.0'
                            Publisher         = 'Test Publisher'
                            ManifestPath      = 'manifests/t/Test/App/1.0.0'
                            SelectedInstaller = [pscustomobject]@{ Architecture = 'x64'; Scope = 'machine'; InstallerLocale = 'en-US'; InstallerType = 'exe'; InstallerUrl = 'https://example.test/app.exe' }
                        }
                    }
                    Mock New-WinGetWrapperFiles {
                        [pscustomobject]@{
                            InstallScriptPath   = Join-Path $WorkingRoot 'content\Install-WinGetPackage.ps1'
                            UninstallScriptPath = Join-Path $WorkingRoot 'content\Uninstall-WinGetPackage.ps1'
                        }
                    }
                    Mock New-IntuneWinPackagingContext { [pscustomobject]@{ SourcePath = $SourcePath; OutputPath = $OutputPath } }
                    Mock New-IntuneWinPackage { [pscustomobject]@{ OutputPath = Join-Path $WorkingRoot 'test-app.intunewin'; SetupFile = 'Install-WinGetPackage.ps1'; UnencryptedSize = 1024 } }
                    Mock New-WinGetOwnershipNotes { '' }
                    Mock Get-WinGetDetectionRules { @() }
                    Mock Get-RequirementArchitecture { 'x64' }
                    Mock New-IntuneWin32AppPayload { [pscustomobject]@{ displayName = 'Test App'; appVersion = '1.0.0'; rules = @() } }
                    Mock Start-Sleep {}
                    Mock Write-HydrationLog { $script:AttemptFake.Logged.Add($Message) }

                    Mock Invoke-HydrationGraphRequest {
                        $fake = $script:AttemptFake
                        if ($Method -eq 'POST' -and $Uri -eq 'beta/deviceAppManagement/mobileApps') {
                            $fake.PostCount++
                            if ($fake.PostCount -eq $fake.PostFailsAt) {
                                $fake.Calls.Add('POST app refused')
                                throw 'Graph refused the app.'
                            }
                            $fake.AppCount++
                            $fake.PostBodies.Add(($Body | ConvertTo-Json -Depth 10 -Compress))
                            $fake.Calls.Add('POST app')
                            return [pscustomobject]@{ id = "app-$($fake.AppCount)" }
                        }
                        if ($Method -eq 'DELETE') {
                            $fake.Calls.Add("DELETE $(($Uri -split '/')[-1])")
                            if ($fake.DeleteFails) { throw 'app delete refused' }
                            return $null
                        }
                        throw "The fake Graph does not handle $Method $Uri."
                    }

                    Mock Publish-IntuneWin32AppContent {
                        $fake = $script:AttemptFake
                        $fake.Calls.Add("PUBLISH $AppId")
                        $outcome = $fake.Outcomes[$fake.AppCount - 1]
                        if ($outcome -eq 'ok') {
                            return [pscustomobject]@{ ContentVersionId = 'content-1'; ContentFileId = 'file-1'; UploadedChunkCount = 1; PackagePath = 'package' }
                        }
                        if ($outcome -eq 'other') { throw 'Graph refused the content file.' }
                        if ($outcome -like 'commitFile*') {
                            # A content state has no HTTP response.
                            throw [System.Management.Automation.ErrorRecord]::new([System.InvalidOperationException]::new("Intune reported Win32 content upload state '$outcome'."), 'IntuneWin32ContentAttemptFailed', [System.Management.Automation.ErrorCategory]::InvalidResult, $outcome)
                        }
                        $null = Get-Command -Name Invoke-WebRequest
                        $status = if ($outcome -eq 'contentNotCommitted') { 400 } else { 403 }
                        throw [System.Management.Automation.ErrorRecord]::new(
                            [Microsoft.PowerShell.Commands.HttpResponseException]::new("Azure Storage rejected the upload URL (403 AuthenticationFailed) during block upload. Renewal outcome '$outcome'.", [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$status)),
                            'IntuneWin32ContentAttemptFailed',
                            [System.Management.Automation.ErrorCategory]::InvalidResult,
                            $outcome
                        )
                    }

                    Mock Wait-IntuneWin32AppRemoval {
                        $script:AttemptFake.Calls.Add("WAIT $AppId")
                        return -not $script:AttemptFake.NeverGone
                    }

                    $result = Invoke-IntuneWinGetAppTemplate -Template $Template -DisplayName 'Test App' -WorkingDirectory $WorkingRoot
                    return [pscustomobject]@{
                        Result     = $result
                        Calls      = @($fake.Calls)
                        PostBodies = @($fake.PostBodies)
                        Logged     = @($fake.Logged)
                    }
                }
            }
        }

        It 'Should return Created with Attempts 2 and the second app id' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'ok'

            $run.Result.Action | Should -BeExactly 'Created'
            $run.Result.Id | Should -BeExactly 'app-2'
            $run.Result.Attempts | Should -Be 2
            @($run.Calls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @('DELETE app-1')
        }

        It 'Should recreate after <Reason>' -ForEach @(
            @{ Reason = 'renewalRefused' }
            @{ Reason = 'contentNotCommitted' }
            @{ Reason = 'commitFileFailed' }
            @{ Reason = 'commitFileTimedOut' }
        ) {
            $run = Invoke-AttemptScenario -Outcomes $Reason, 'ok'

            $run.Result.Action | Should -BeExactly 'Created'
            $run.Result.Attempts | Should -Be 2
            $run.Logged | Should -Contain "  Win32 app attempt: attempt=1/3 reason=$Reason appCleanup=deleted"
            $run.Logged | Should -Contain '  CleanupDeleted: Test App'
        }

        It 'Should delete every app shell and fail with the attempt list after 3 attempts' {
            $run = Invoke-AttemptScenario -Outcomes 'azureStorageUriRenewalFailed', 'renewalRefused', 'azureStorageUriRenewalFailed'

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Status | Should -BeExactly $script:E1
            $run.Result.HttpStatus | Should -Be 403
            $run.Result.Attempts | Should -Be 3
            @($run.Calls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @('DELETE app-1', 'DELETE app-2', 'DELETE app-3')
            @($run.Calls | Where-Object { $_ -like 'WAIT *' }) | Should -Be @('WAIT app-1', 'WAIT app-2')
            $run.Logged | Should -Contain '  Win32 app attempt: attempt=3/3 reason=azureStorageUriRenewalFailed appCleanup=deleted'
            $run.Logged | Should -Contain "  Failed: Test App - $script:E1"
            ($run.Logged -join "`n") + "`n" + $run.Result.Status | Should -Not -Match 'sig='
        }

        It 'Should fail with the attempt list and no HTTP status after 3 rejected commits' {
            $run = Invoke-AttemptScenario -Outcomes 'commitFileFailed', 'commitFileFailed', 'commitFileFailed'

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Status | Should -BeLike '*3 of 3 app attempts. Attempts: 1=commitFileFailed, 2=commitFileFailed, 3=commitFileFailed*'
            $run.Result.HttpStatus | Should -BeNullOrEmpty
            $run.Result.Attempts | Should -Be 3
            @($run.Calls | Where-Object { $_ -like 'DELETE *' }) | Should -Be @('DELETE app-1', 'DELETE app-2', 'DELETE app-3')
        }

        It 'Should report a rejected commit when the deleted app never disappears' {
            $run = Invoke-AttemptScenario -Outcomes 'commitFileFailed', 'ok' -NeverGone

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Status | Should -BeLike '*app attempt 1 of 3 (commitFileFailed)*still in the tenant*'
        }

        It 'Should post the same payload for every attempt' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'unchangedUri', 'ok'

            $run.PostBodies | Should -HaveCount 3
            $run.PostBodies[1] | Should -BeExactly $run.PostBodies[0]
            $run.PostBodies[2] | Should -BeExactly $run.PostBodies[0]
            $run.Result.Id | Should -BeExactly 'app-3'
            $run.Result.Attempts | Should -Be 3
        }

        It 'Should not post a new app until the deleted app is gone' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'ok'

            $run.Calls | Should -Be @('POST app', 'PUBLISH app-1', 'DELETE app-1', 'WAIT app-1', 'POST app', 'PUBLISH app-2')
        }

        It 'Should fail without a new app when the deleted app never disappears' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'ok' -NeverGone

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Status | Should -BeExactly $script:E2
            $run.Result.Attempts | Should -Be 1
            $run.Calls | Should -Be @('POST app', 'PUBLISH app-1', 'DELETE app-1', 'WAIT app-1')
        }

        It 'Should count only the apps created when the new app POST fails' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'ok' -PostFailsAt 2

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Attempts | Should -Be 1
            $run.Calls | Should -Be @('POST app', 'PUBLISH app-1', 'DELETE app-1', 'WAIT app-1', 'POST app refused')
        }

        It 'Should give no Attempts when the first app POST fails' {
            $run = Invoke-AttemptScenario -Outcomes 'ok' -PostFailsAt 1

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.PSObject.Properties.Name | Should -Not -Contain 'Attempts'
        }

        It 'Should not recreate after another error' {
            $run = Invoke-AttemptScenario -Outcomes 'other', 'ok'

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Attempts | Should -Be 1
            $run.Calls | Should -Be @('POST app', 'PUBLISH app-1', 'DELETE app-1')
            $run.Logged | Should -Contain '  CleanupDeleted: Test App'
        }

        It 'Should not recreate when the app shell cannot be deleted' {
            $run = Invoke-AttemptScenario -Outcomes 'renewalRefused', 'ok' -DeleteFails

            $run.Result.Action | Should -BeExactly 'Failed'
            $run.Result.Attempts | Should -Be 1
            # The attempt's DELETE fails, then the import's cleanup tries the same app once more.
            $run.Calls | Should -Be @('POST app', 'PUBLISH app-1', 'DELETE app-1', 'DELETE app-1')
            $run.Logged | Should -Contain '  Win32 app attempt: attempt=1/3 reason=renewalRefused appCleanup=failed'
            $run.Logged | Should -Contain '  CleanupFailed: Test App - app delete refused'
            $run.Result.Status | Should -BeExactly "Azure Storage rejected the upload URL (403 AuthenticationFailed) during block upload. Renewal outcome 'renewalRefused'."
        }
    }
}
