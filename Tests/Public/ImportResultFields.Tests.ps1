#Requires -Modules Pester

# TemplatePath on the results of the import types that do not pass Path, and the Graph status and
# code on a direct (non-batch) failure. The imports read the bundled Templates folder; Graph is faked.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../IntuneHydrationKit.psd1') -Force

    # Answers every list and lookup with no objects, every batch GET with no objects and every batch POST with 201.
    function Invoke-EmptyTenantGraph {
        param([string]$Uri, [object]$Body)

        if ($Uri -notlike '*$batch*') {
            return @{ value = @() }
        }

        $requests = if ($Body -is [string]) { ($Body | ConvertFrom-Json).requests } else { $Body.requests }
        $responses = foreach ($request in $requests) {
            if ($request.method -eq 'GET') {
                @{ id = $request.id; status = 200; body = @{ value = @() } }
            } else {
                @{ id = $request.id; status = 201; body = @{ id = "new-$($request.id)" } }
            }
        }
        return @{ responses = @($responses) }
    }

    function New-GraphErrorRecord {
        $exception = [System.Exception]::new('Response status code does not indicate success: BadRequest (Bad Request).')
        $exception | Add-Member -NotePropertyName 'Response' -NotePropertyValue ([pscustomobject]@{ StatusCode = [System.Net.HttpStatusCode]::BadRequest }) -Force
        $errorRecord = [System.Management.Automation.ErrorRecord]::new($exception, 'GraphError', 'NotSpecified', $null)
        $errorRecord.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"BadRequest","message":"Invalid value for installProgressTimeoutInMinutes"}}')
        return $errorRecord
    }

    function Get-TemplateRelativePath {
        param([string]$Folder)

        $root = Join-Path $PSScriptRoot '../../Templates'
        Get-ChildItem -Path (Join-Path $root $Folder) -Filter '*.json' -File -Recurse |
            ForEach-Object { [System.IO.Path]::GetRelativePath($root, $_.FullName).Replace('\', '/') }
    }
}

Describe 'TemplatePath on import results' {
    BeforeAll {
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        Mock Start-Sleep {} -ModuleName IntuneHydrationKit
        Mock Invoke-MgGraphRequest { Invoke-EmptyTenantGraph -Uri $Uri -Body $Body } -ModuleName IntuneHydrationKit
        Mock Get-MgContext { [pscustomobject]@{ Environment = 'Global' } } -ModuleName IntuneHydrationKit
    }

    It 'Should give every Conditional Access dry-run result the template file it came from' {
        $results = @(Import-IntuneConditionalAccessPolicy -WhatIf -WarningAction SilentlyContinue)
        $templatePaths = @(Get-TemplateRelativePath -Folder 'ConditionalAccess')

        $results | Should -HaveCount $templatePaths.Count
        foreach ($result in $results) {
            $expected = 'ConditionalAccess/' + ($result.Name -replace '^\[IHD\] ', '') + '.json'
            $result.TemplatePath | Should -BeExactly $expected -Because "$($result.Action) '$($result.Name)' maps to one template"
        }
        @($results | Where-Object { $_.Status -eq 'Requires Premium P2 license' }).Count | Should -BeGreaterThan 0
        @($results | Where-Object { $_.Status -like 'Requires private preview:*' }).Count | Should -BeGreaterThan 0
        @($results | Where-Object { $_.Action -eq 'WouldCreate' }).Count | Should -BeGreaterThan 0
    }

    It 'Should give each created device filter the filter file that defined it' {
        $results = @(Import-IntuneDeviceFilter -Platform 'iOS')

        $results | Should -Not -BeNullOrEmpty
        $results.Action | Sort-Object -Unique | Should -Be 'Created'
        $results.TemplatePath | Sort-Object -Unique | Should -Be @('Filters/iOS-Filters.json', 'Filters/iOS-OSVersion-Filters.json')
    }

    It 'Should give each dry-run device filter the filter file that defined it' {
        $results = @(Import-IntuneDeviceFilter -Platform 'iOS' -WhatIf)

        $results.Action | Sort-Object -Unique | Should -Be 'WouldCreate'
        $results.TemplatePath | Sort-Object -Unique | Should -Be @('Filters/iOS-Filters.json', 'Filters/iOS-OSVersion-Filters.json')
    }

    It 'Should give each created dynamic group the group file that defined it' {
        $results = @(InModuleScope IntuneHydrationKit {
                Invoke-HydrationGroupStep -StepLabel 'Step 3' -GroupType 'Dynamic' -TemplatePath (Join-Path $script:TemplatesPath 'DynamicGroups') -Platforms @('All') -RemoveExisting $false -WhatIfEnabled $false
            })
        $templatePaths = @(Get-TemplateRelativePath -Folder 'DynamicGroups')

        $results | Should -Not -BeNullOrEmpty
        $results.Action | Sort-Object -Unique | Should -Be 'Created'
        $results | ForEach-Object { $_.TemplatePath | Should -BeIn $templatePaths }
        ($results.TemplatePath | Sort-Object -Unique) | Should -Be ($templatePaths | Sort-Object)
    }

    It 'Should give every enrollment dry-run result the template file it came from' {
        $windowsResults = @(Import-IntuneEnrollmentProfile -Platform 'Windows' -WhatIf)
        $windowsTemplatePaths = @(Get-TemplateRelativePath -Folder 'Enrollment' | Where-Object { $_ -like 'Enrollment/Windows-*' })

        $windowsResults | Should -HaveCount 4
        $windowsResults.Action | Sort-Object -Unique | Should -Be 'WouldCreate'
        ($windowsResults.TemplatePath | Sort-Object) | Should -Be ($windowsTemplatePaths | Sort-Object)

        $allResults = @(Import-IntuneEnrollmentProfile -Platform 'All' -WhatIf)

        $allResults | Should -HaveCount 6
        ($allResults.TemplatePath | Sort-Object) | Should -Be (Get-TemplateRelativePath -Folder 'Enrollment' | Sort-Object)
        @($allResults | Where-Object { $_.Action -eq 'Skipped' -and $_.Status -eq 'No DEP token configured' }) | Should -HaveCount 2
    }

    It 'Should give every Windows update dry-run result the template file it came from' {
        Mock Test-WindowsAutopatchLicense { $true } -ModuleName IntuneHydrationKit

        $results = @(Import-IntuneWindowsUpdatePolicy -Platform 'Windows' -WhatIf)

        $results | Should -HaveCount 4
        $results.Action | Sort-Object -Unique | Should -Be 'WouldCreate'
        ($results.TemplatePath | Sort-Object) | Should -Be (Get-TemplateRelativePath -Folder 'WindowsUpdates' | Sort-Object)
    }
}

Describe 'A direct Graph call that fails' {
    BeforeAll {
        Mock Write-HydrationLog {} -ModuleName IntuneHydrationKit
        $script:GraphError = New-GraphErrorRecord
        Mock Invoke-MgGraphRequest { @{ value = @() } } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'GET' }
        Mock Invoke-MgGraphRequest { throw $script:GraphError } -ModuleName IntuneHydrationKit -ParameterFilter { $Method -eq 'POST' }

        $script:Result = InModuleScope IntuneHydrationKit {
            $templateFile = Join-Path $script:TemplatesPath 'Enrollment/Windows-ESP-Profile.json'
            $template = Get-Content -Path $templateFile -Raw | ConvertFrom-Json
            Import-HydrationEnrollmentStatusPage -Template $template -ProfileName "[IHD] $($template.displayName)" -TemplateBaseName $template.displayName -TemplateFile $templateFile
        }
    }

    It 'Should report Failed with the same Status text as before' {
        $script:Result.Action | Should -BeExactly 'Failed'
        $script:Result.Status | Should -BeExactly (Get-GraphErrorMessage -ErrorRecord $script:GraphError)
    }

    It 'Should keep the HTTP status and the error code' {
        $script:Result.HttpStatus | Should -Be 400
        $script:Result.ErrorCode | Should -BeExactly 'BadRequest'
    }

    It 'Should keep the template file' {
        $script:Result.TemplatePath | Should -BeExactly 'Enrollment/Windows-ESP-Profile.json'
    }
}
