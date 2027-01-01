#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    foreach ($name in 'Get-HydrationCreateName', 'Test-HydrationCreateResendable', 'Resolve-HydrationUnknownCreate', 'Invoke-HydrationGraphCreate',
        'Invoke-HydrationGraphPost', 'Invoke-HydrationGraphRequest', 'Get-GraphPagedResults', 'Resolve-GraphErrorRecord', 'Get-GraphStatusCode',
        'Get-HydrationBatchRetryAfterSeconds', 'Get-GraphErrorMessage') {
        . "$PSScriptRoot/../../Private/Graph/$name.ps1"
    }
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
}

Describe 'Invoke-HydrationGraphCreate' {
    BeforeEach {
        $script:StrictImportPrefix = $false
        $script:events = [System.Collections.Generic.List[string]]::new()
        $script:statuses = @(503)
        $script:posts = 0
        $script:tenant = @()
        Mock Start-Sleep { $script:events.Add("wait $Seconds") }
        Mock Get-GraphPagedResults { $script:events.Add('read'); return $script:tenant }
        Mock Invoke-HydrationGraphPost {
            $script:events.Add('post')
            $status = $script:statuses[$script:posts++]
            if ($null -eq $status) { return @{ id = 'new' } }
            $exception = [System.Exception]::new("status $status")
            if ($status) { $exception | Add-Member -NotePropertyName ResponseStatusCode -NotePropertyValue $status }
            throw $exception
        }
        $script:create = @{ Uri = 'beta/test/items'; Body = @{ displayName = 'A' } }
    }

    It 'Should wait, read the tenant and create again after HTTP 503 when the object is absent' {
        $recovered = $true

        (Invoke-HydrationGraphCreate @create -Recovered ([ref]$recovered)).id | Should -Be 'new'

        $recovered | Should -BeFalse
        $script:events | Should -Be @('post', 'wait 2', 'wait 3', 'read', 'wait 5', 'read', 'post')
    }

    It 'Should return the existing object without a second create after <Case>' -ForEach @(
        @{ Case = 'HTTP 503'; Status = 503 }
        @{ Case = 'HTTP 504'; Status = 504 }
        @{ Case = 'a lost response'; Status = 0 }
    ) {
        $script:statuses = @($Status)
        $script:tenant = @([pscustomobject]@{ id = 'found'; displayName = 'A' })
        $recovered = $false

        (Invoke-HydrationGraphCreate @create -Recovered ([ref]$recovered)).id | Should -Be 'found'

        $recovered | Should -BeTrue
        $script:posts | Should -Be 1
    }

    It 'Should throw with a note and without a second create after <Case> when the object is absent' -ForEach @(
        @{ Case = 'HTTP 500'; Status = 500 }
        @{ Case = 'a lost response'; Status = 0 }
    ) {
        $script:statuses = @($Status)

        $thrown = { Invoke-HydrationGraphCreate @create } | Should -Throw -PassThru

        $script:posts | Should -Be 1
        Get-GraphErrorMessage -ErrorRecord $thrown | Should -BeLike "*status $Status*(Outcome unknown. The object was not found in the tenant*"
    }

    It 'Should throw at once when Graph refuses the create' {
        $script:statuses = @(400)

        $thrown = { Invoke-HydrationGraphCreate @create } | Should -Throw -PassThru

        $script:events | Should -Be @('post')
        Get-GraphErrorMessage -ErrorRecord $thrown | Should -Not -BeLike '*Outcome unknown*'
    }

    It 'Should throw after the last retry' {
        $script:statuses = @(503) * 10

        { Invoke-HydrationGraphCreate @create -MaxRetries 2 } | Should -Throw

        $script:posts | Should -Be 3
    }

    It 'Should not send a create without a name again' {
        { Invoke-HydrationGraphCreate -Uri 'beta/test/items' -Body @{ description = 'x' } } | Should -Throw

        $script:events | Should -Be @('post')
    }

    Context 'Invoke-HydrationGraphRequest' {
        It 'Should check the tenant for a POST with -Create' {
            (Invoke-HydrationGraphRequest -Method POST -Create @create).id | Should -Be 'new'

            $script:posts | Should -Be 2
        }

        It 'Should not send a POST without -Create again after HTTP 503' {
            { Invoke-HydrationGraphRequest -Method POST @create } | Should -Throw

            $script:posts | Should -Be 1
            $script:events | Should -Not -Contain 'read'
        }

        It 'Should refuse -Create with another method' {
            { Invoke-HydrationGraphRequest -Method PATCH -Create @create } | Should -Throw

            $script:posts | Should -Be 0
        }
    }
}
