#Requires -Modules Pester

BeforeAll {
    . $PSScriptRoot/../../Private/Auth/Update-HydrationGraphTokenIfNeeded.ps1
    . $PSScriptRoot/../../Private/Graph/Get-HydrationCreateName.ps1
    . $PSScriptRoot/../../Private/Graph/Test-HydrationCreateResendable.ps1
    . $PSScriptRoot/../../Private/Graph/Resolve-HydrationUnknownCreate.ps1
    . $PSScriptRoot/../../Private/Graph/Get-GraphPagedResults.ps1
    . $PSScriptRoot/../../Private/Hydration/Get-HydrationMarkerSet.ps1
    . $PSScriptRoot/../../Private/Hydration/Test-HydrationKitObject.ps1
    $script:HydrationMarker = 'Imported by Intune Hydration Kit'
    $script:HydrationMarkerAlt = 'Imported by Intune-Hydration-Kit'
}

Describe 'Get-HydrationCreateName' {
    It 'Should read <Property> from <Case>' -ForEach @(
        @{ Case = 'a JSON string'; Body = '{"name":"A","displayName":"B"}'; Property = 'name'; Value = 'A' }
        @{ Case = 'a hashtable'; Body = @{ displayName = 'B' }; Property = 'displayName'; Value = 'B' }
        @{ Case = 'an object'; Body = [pscustomobject]@{ displayName = 'B' }; Property = 'displayName'; Value = 'B' }
    ) {
        $name = Get-HydrationCreateName -Body $Body

        $name.Property | Should -BeExactly $Property
        $name.Value | Should -BeExactly $Value
    }

    It 'Should return nothing for a body without a name' {
        Get-HydrationCreateName -Body @{ description = 'x' } | Should -BeNullOrEmpty
    }
}

Describe 'Test-HydrationCreateResendable' {
    It 'Should be <Expected> for status <Status>, <Used> of 3 retries, name "<Name>"' -ForEach @(
        @{ Status = 503; Used = 0; Name = 'A'; Expected = $true }
        @{ Status = 503; Used = 3; Name = 'A'; Expected = $false }
        @{ Status = 503; Used = 0; Name = ''; Expected = $false }
        @{ Status = 500; Used = 0; Name = 'A'; Expected = $false }
        @{ Status = 504; Used = 0; Name = 'A'; Expected = $false }
        @{ Status = $null; Used = 0; Name = 'A'; Expected = $false }
    ) {
        Test-HydrationCreateResendable -StatusCode $Status -Body @{ displayName = $Name } -RetriesUsed $Used -MaxRetries 3 | Should -Be $Expected
    }
}

Describe 'Resolve-HydrationUnknownCreate' {
    BeforeEach {
        $script:StrictImportPrefix = $false
        $script:reads = @(, @())
        $script:readUris = [System.Collections.Generic.List[string]]::new()
        Mock Start-Sleep {}
        Mock Get-GraphPagedResults {
            $script:readUris.Add($Uri)
            return $script:reads[[Math]::Min($script:readUris.Count, $script:reads.Count) - 1]
        }
        $script:body = @{ '@odata.type' = '#microsoft.graph.typeOne'; displayName = '[IHD] Windows Devices'; description = 'x - Imported by Intune Hydration Kit' }
        $script:resolve = {
            param($Uri = 'beta/test/items', $Status = 503, $Body = $script:body)
            Resolve-HydrationUnknownCreate -Uri $Uri -Creates @([pscustomobject]@{ Body = $Body; StatusCode = $Status }) -RetriesUsed 0 -MaxRetries 3
        }
    }

    AfterAll { $script:StrictImportPrefix = $false }

    It 'Should find an object that appears only in the second read' {
        $script:reads = @(@(), @([pscustomobject]@{ id = 'late'; displayName = '[IHD] Windows Devices' }))

        $decision = & $script:resolve

        $decision.Action | Should -Be 'Recovered'
        $decision.Object.id | Should -Be 'late'
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 3 }
        Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 5 }
    }

    It 'Should not read the tenant for a body without a name' {
        $decision = & $script:resolve -Body @{ description = 'x' }

        $decision.Action | Should -Be 'Fail'
        $decision.Note | Should -BeLike '*has no name to look for*'
        $script:readUris | Should -HaveCount 0
    }

    It 'Should tell a tenant that cannot be read from a body without a name' {
        Mock Get-GraphPagedResults { throw 'read refused' }

        $decisions = Resolve-HydrationUnknownCreate -Uri 'beta/test/items' -RetriesUsed 0 -MaxRetries 3 -Creates @(
            [pscustomobject]@{ Body = $script:body; StatusCode = 503 }
            [pscustomobject]@{ Body = @{ description = 'x' }; StatusCode = 503 }
        )

        $decisions[0].Note | Should -BeLike '*could not be read*'
        $decisions[1].Note | Should -BeLike '*has no name to look for*'
    }

    It 'Should <Action> when the same name belongs to <Case>' -ForEach @(
        @{ Case = 'an object of another type'; Action = 'Resend'; Object = @{ '@odata.type' = '#microsoft.graph.typeTwo' } }
        @{ Case = 'an object without the marker in its description'; Action = 'Resend'; Object = @{ description = 'Manual' } }
        @{ Case = 'an object without the marker in its notes'; Action = 'Resend'; Object = @{ notes = 'Manual' } }
        @{ Case = 'an object without description and type'; Action = 'Recovered'; Object = @{} }
        @{ Case = 'an object with the marker and the type in another case'; Action = 'Recovered'; Object = @{ '@odata.type' = '#Microsoft.Graph.TypeOne'; description = 'Imported by Intune-Hydration-Kit' } }
    ) {
        $tenantObject = @{ id = 'x'; displayName = '[IHD] Windows Devices' } + $Object
        $script:reads = @(, @([pscustomobject]$tenantObject))

        (& $script:resolve).Action | Should -Be $Action
    }

    It 'Should accept a name in another case unless the prefix is strict' {
        $script:reads = @(, @([pscustomobject]@{ id = 'x'; displayName = '[ihd] windows devices' }))

        (& $script:resolve).Action | Should -Be 'Recovered'
        $script:StrictImportPrefix = $true
        (& $script:resolve).Action | Should -Be 'Resend'
    }

    Context 'When the collection is groups' {
        It 'Should look for the group with an encoded name filter' {
            $null = & $script:resolve -Uri 'v1.0/groups' -Body @{ displayName = "[IHD] Jo's R&D" }

            [System.Uri]::UnescapeDataString($script:readUris[0]) | Should -BeExactly "v1.0/groups?`$filter=displayName eq '[IHD] Jo''s R&D'&`$select=id,displayName,description"
            $script:readUris[0] | Should -BeLike '*R%26D*'
        }

        It 'Should take the group with the exact name and the marker' {
            $script:reads = @(, @([pscustomobject]@{ id = 'exact'; displayName = '[IHD] Windows Devices'; description = 'Imported by Intune Hydration Kit' }))

            (& $script:resolve -Uri 'beta/groups').Object.id | Should -Be 'exact'
        }

        It 'Should not take <Case>' -ForEach @(
            @{ Case = 'a group whose name differs in case'; Name = '[IHD] windows devices'; Description = 'Imported by Intune Hydration Kit' }
            @{ Case = 'an untagged group'; Name = '[IHD] Windows Devices'; Description = 'Manual group' }
            @{ Case = 'a group without a description'; Name = '[IHD] Windows Devices'; Description = $null }
            @{ Case = 'a tagged group with the legacy unprefixed name'; Name = 'Windows Devices'; Description = 'Imported by Intune Hydration Kit' }
        ) {
            $script:reads = @(, @([pscustomobject]@{ id = 'look-alike'; displayName = $Name; description = $Description }))

            $decision = & $script:resolve -Uri 'beta/groups' -Status 500

            $decision.Action | Should -Be 'Fail'
            $decision.Object | Should -BeNullOrEmpty
        }
    }
}
