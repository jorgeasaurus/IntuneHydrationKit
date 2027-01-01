#Requires -Modules Pester

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:ManifestPath = Join-Path $script:RepoRoot 'IntuneHydrationKit.psd1'
    Import-Module $script:ManifestPath -Force
}

Describe 'New-HydrationDeleteDecision' {
    Context 'Variant shapes and backwards-compatible properties' {
        It 'Should construct a Delete decision with Kind=Delete and IsMatch=true' {
            $decision = InModuleScope IntuneHydrationKit {
                New-HydrationDeleteDecision -Kind Delete
            }

            $decision.Kind | Should -BeExactly 'Delete'
            $decision.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.DeleteDecision'
            $decision.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.DeleteDecision.Delete'
            $decision.IsMatch | Should -BeTrue
            $decision.NeedsFullObject | Should -BeFalse
            $decision.Reason | Should -BeExactly 'Delete'
            $decision.MatchesTemplateName | Should -BeTrue
            $decision.VerificationFailed | Should -BeFalse
        }

        It 'Should construct a NeedsMarkerVerification decision with NeedsFullObject=true' {
            $decision = InModuleScope IntuneHydrationKit {
                New-HydrationDeleteDecision -Kind NeedsMarkerVerification
            }

            $decision.Kind | Should -BeExactly 'NeedsMarkerVerification'
            $decision.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.DeleteDecision.NeedsMarkerVerification'
            $decision.IsMatch | Should -BeFalse
            $decision.NeedsFullObject | Should -BeTrue
            $decision.Reason | Should -BeExactly 'NeedsMarkerVerification'
            $decision.MatchesTemplateName | Should -BeTrue
            $decision.VerificationFailed | Should -BeFalse
        }

        It 'Should construct a Skip decision for reason <Reason>' -ForEach @(
            @{ Reason = 'TemplateNameSetMissing'; MatchesTemplate = $false; Message = 'template names are required' }
            @{ Reason = 'TemplateNameNotInScope'; MatchesTemplate = $false; Message = 'not in current template set' }
            @{ Reason = 'ImportPrefixMissing'; MatchesTemplate = $true; Message = 'name does not carry the import prefix' }
            @{ Reason = 'NotHydrationKitObject'; MatchesTemplate = $true; Message = 'not created by Intune Hydration Kit' }
        ) {
            $decision = InModuleScope IntuneHydrationKit -Parameters @{
                SkipReason      = $Reason
                MatchesTemplate = $MatchesTemplate
                SkipMessage     = $Message
            } {
                New-HydrationDeleteDecision -Kind Skip -Reason $SkipReason -Message $SkipMessage -MatchesTemplateName $MatchesTemplate
            }

            $decision.Kind | Should -BeExactly 'Skip'
            $decision.IsMatch | Should -BeFalse
            $decision.NeedsFullObject | Should -BeFalse
            $decision.Reason | Should -BeExactly $Reason
            $decision.Message | Should -BeExactly $Message
            $decision.MatchesTemplateName | Should -Be $MatchesTemplate
            $decision.VerificationFailed | Should -BeFalse
        }

        It 'Should construct a VerificationFailed decision carrying ErrorRecord, HttpStatus, and ErrorCode' {
            $errRecord = [System.Management.Automation.ErrorRecord]::new(
                [System.Exception]::new('Throttled'),
                'TooManyRequests',
                [System.Management.Automation.ErrorCategory]::LimitsExceeded,
                $null
            )
            $decision = InModuleScope IntuneHydrationKit -Parameters @{ Err = $errRecord } {
                New-HydrationDeleteDecision `
                    -Kind VerificationFailed `
                    -Message 'Could not verify ownership; not deleted: TooManyRequests' `
                    -MatchesTemplateName $true `
                    -ErrorRecord $Err `
                    -HttpStatus 429 `
                    -ErrorCode 'TooManyRequests'
            }

            $decision.Kind | Should -BeExactly 'VerificationFailed'
            $decision.IsMatch | Should -BeFalse
            $decision.NeedsFullObject | Should -BeTrue
            $decision.Reason | Should -BeExactly 'MarkerVerificationFailed'
            $decision.VerificationFailed | Should -BeTrue
            $decision.ErrorRecord | Should -Be $errRecord
            $decision.HttpStatus | Should -Be 429
            $decision.ErrorCode | Should -BeExactly 'TooManyRequests'
        }

        It 'Should require Reason when Kind is Skip' {
            {
                InModuleScope IntuneHydrationKit {
                    New-HydrationDeleteDecision -Kind Skip -Message 'missing reason'
                }
            } | Should -Throw '*Reason*'
        }

        It 'Should reject unknown Kind or Reason values via ValidateSet' {
            { InModuleScope IntuneHydrationKit { New-HydrationDeleteDecision -Kind 'AllowDelete' } } | Should -Throw
            { InModuleScope IntuneHydrationKit { New-HydrationDeleteDecision -Kind Skip -Reason 'InvalidReason' } } | Should -Throw
        }
    }

    Context 'PSTypeName binding, reload safety, and resolver integration' {
        It 'Should return tagged DeleteDecision objects from Resolve-HydrationDeleteDecision' {
            $decision = InModuleScope IntuneHydrationKit {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                [void]$names.Add('Sample Policy')
                Resolve-HydrationDeleteDecision `
                    -Name '[IHD] Sample Policy' `
                    -Description 'Imported by Intune Hydration Kit' `
                    -KnownTemplateNames $names
            }

            $decision.Kind | Should -BeExactly 'Delete'
            $decision.PSObject.TypeNames | Should -Contain 'IntuneHydrationKit.DeleteDecision'
            $decision.IsMatch | Should -BeTrue
        }

        It 'Should bind to [PSTypeName] parameter after double Import-Module -Force reload' {
            $beforeReload = InModuleScope IntuneHydrationKit {
                New-HydrationDeleteDecision -Kind Skip -Reason NotHydrationKitObject -Message 'manual' -MatchesTemplateName $true
            }

            Import-Module $script:ManifestPath -Force
            Import-Module $script:ManifestPath -Force

            function Test-AcceptDeleteDecision {
                param(
                    [Parameter(Mandatory)]
                    [PSTypeName('IntuneHydrationKit.DeleteDecision')]
                    [PSCustomObject]$Decision
                )
                return "$($Decision.Kind):$($Decision.Reason)"
            }

            Test-AcceptDeleteDecision -Decision $beforeReload | Should -BeExactly 'Skip:NotHydrationKitObject'
            { Test-AcceptDeleteDecision -Decision ([pscustomobject]@{ Kind = 'Skip' }) } | Should -Throw
        }

        It 'Should serialize cleanly to JSON without leaking PSTypeName' {
            $decision = InModuleScope IntuneHydrationKit {
                New-HydrationDeleteDecision -Kind Delete
            }

            $parsed = ($decision | ConvertTo-Json -Depth 5 -Compress) | ConvertFrom-Json -AsHashtable
            $parsed.ContainsKey('PSTypeName') | Should -BeFalse
            $parsed['Kind'] | Should -BeExactly 'Delete'
            $parsed['IsMatch'] | Should -BeTrue
        }
    }
}
