function Import-IntuneCloudPki {
    <#
    .SYNOPSIS
        Imports a Microsoft Cloud PKI root and issuing CA with trusted certificate and SCEP certificate profiles
    .DESCRIPTION
        Reads templates from Templates/Certificates and creates, in dependency order:
        1. The Cloud PKI root CA (CloudPKI folder, cloudCertificationAuthorityType rootCertificationAuthority).
        2. The Cloud PKI issuing CA, anchored to the root CA by its ID.
        3. Trusted certificate profiles per platform folder, holding the public root CA and issuing CA certificates.
           A trusted certificate template names its CA through certFileName (Cloud-PKI-Root-CA.cer for
           CloudPKI/Cloud-PKI-Root-CA.json).
        4. One SCEP certificate profile per platform folder, pointing at the issuing CA SCEP server URL and
           linked to the root CA trusted certificate profile of the same folder.

        CA and trusted certificate references are resolved at runtime. Profiles are created unassigned.
        Templates hold no private keys or secrets; Cloud PKI keeps the CA keys.

        Creates require the Microsoft Cloud PKI license (the CLOUD_PKI service plan, included in the
        Cloud PKI add-on and Microsoft 365 E5). Without it, or when the license cannot be verified, every
        template is reported as Skipped and nothing is sent to Graph.

        Delete removes SCEP profiles first, then trusted certificate profiles, then CAs, and only objects
        that carry the hydration marker and a template name. Cloud PKI deletes only a revoked issuing CA,
        and a root CA only after its issuing CAs are gone. The kit never pauses or revokes a CA, so an
        active CA is reported as Skipped with the manual steps. CAs are shared by all platforms, so a
        platform-scoped delete leaves them in place.
    .PARAMETER TemplatePath
        Path to the certificate template directory (defaults to Templates/Certificates)
    .PARAMETER Platform
        Platforms whose trusted certificate and SCEP profiles to process: Windows, macOS, iOS, Android, or All.
        The CAs are created for any platform.
    .PARAMETER RemoveExisting
        Delete the kit's Cloud PKI objects instead of creating them
    .EXAMPLE
        Import-IntuneCloudPki -WhatIf
    .EXAMPLE
        Import-IntuneCloudPki -Platform Windows, macOS
    .EXAMPLE
        Import-IntuneCloudPki -RemoveExisting
    .NOTES
        Graph endpoints: beta/deviceManagement/cloudCertificationAuthority and beta/deviceManagement/deviceConfigurations.
        The SCEP server URL keeps the {{CloudPKIFQDN}} variable; Intune replaces it on the device.
    .LINK
        https://learn.microsoft.com/en-us/intune/cloud-pki/
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter()]
        [string]$TemplatePath,

        [Parameter()]
        [ValidateSet('Windows', 'macOS', 'iOS', 'Android', 'All')]
        [string[]]$Platform = @('All'),

        [Parameter()]
        [switch]$RemoveExisting
    )

    if (-not $TemplatePath) {
        $TemplatePath = Join-Path -Path $script:TemplatesPath -ChildPath 'Certificates'
    }

    if (-not (Test-Path -Path $TemplatePath)) {
        Write-Warning "Certificate template directory not found: $TemplatePath"
        return @()
    }

    $caUri = 'beta/deviceManagement/cloudCertificationAuthority'
    $configurationUri = 'beta/deviceManagement/deviceConfigurations'
    $caType = 'CloudPkiCertificationAuthority'
    $trustedType = 'TrustedCertificateProfile'
    $scepType = 'ScepCertificateProfile'
    $caFolderName = 'CloudPKI'
    $allPlatforms = $Platform -contains 'All'

    # Classify the templates by folder and @odata.type
    $entries = [System.Collections.Generic.List[object]]::new()
    $results = @()
    foreach ($templateFile in @(Get-HydrationTemplates -Path $TemplatePath -Recurse -ResourceType 'certificate')) {
        $folderName = Split-Path -Path (Split-Path -Path $templateFile.FullName -Parent) -Leaf
        try {
            $template = Get-Content -Path $templateFile.FullName -Raw -Encoding utf8 | ConvertFrom-Json -ErrorAction Stop
        } catch {
            Write-HydrationLog -Message "  Failed: $($templateFile.Name) - template is not valid JSON" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type $caType -Action 'Failed' -Status "Template is not valid JSON: $($_.Exception.Message)"
            continue
        }

        $odataType = [string]$template.'@odata.type'
        $kind = if ($odataType -eq '#microsoft.graph.cloudCertificationAuthority' -and $template.cloudCertificationAuthorityType -eq 'rootCertificationAuthority') {
            'RootCA'
        } elseif ($odataType -eq '#microsoft.graph.cloudCertificationAuthority' -and $template.cloudCertificationAuthorityType -eq 'issuingCertificationAuthority') {
            'IssuingCA'
        } elseif ($odataType -like '#microsoft.graph.*TrustedRootCertificate') {
            'TrustedRoot'
        } elseif ($odataType -like '#microsoft.graph.*ScepCertificateProfile') {
            'Scep'
        } else {
            $null
        }

        $resultType = switch ($kind) {
            'TrustedRoot' { $trustedType }
            'Scep' { $scepType }
            default { $caType }
        }

        if (-not $kind -or [string]::IsNullOrWhiteSpace([string]$template.displayName)) {
            Write-HydrationLog -Message "  Failed: $($templateFile.Name) - unsupported certificate template" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type $resultType -Action 'Failed' -Status 'Unsupported certificate template: needs displayName and a Cloud PKI CA, trusted root certificate, or SCEP certificate @odata.type'
            continue
        }

        $isCa = $kind -in @('RootCA', 'IssuingCA')
        if ($isCa -ne ($folderName -eq $caFolderName)) {
            Write-HydrationLog -Message "  Failed: $($templateFile.Name) - CA templates belong in the $caFolderName folder and profiles in a platform folder" -Level Warning
            $results += New-HydrationResult -Name $templateFile.Name -Path $templateFile.FullName -Type $resultType -Action 'Failed' -Status "CA templates belong in the $caFolderName folder and profiles in a platform folder"
            continue
        }

        if (-not $isCa -and -not $allPlatforms -and $folderName -notin $Platform) {
            Write-Verbose "Skipping $($templateFile.Name) - platform $folderName is not in scope"
            continue
        }

        $entries.Add([pscustomobject]@{
                File       = $templateFile
                Kind       = $kind
                Folder     = $folderName
                Template   = $template
                OdataType  = $odataType
                ResultType = $resultType
                Name       = "$($script:ImportPrefix)$($template.displayName)"
                LegacyName = [string]$template.displayName
                CertSource = $null
            })
    }

    $rootEntries = @($entries | Where-Object { $_.Kind -eq 'RootCA' })
    $issuingEntries = @($entries | Where-Object { $_.Kind -eq 'IssuingCA' })
    if ($rootEntries.Count -gt 1 -or $issuingEntries.Count -gt 1) {
        Write-Warning "The $caFolderName folder must hold one root CA and one issuing CA template"
        $results += New-HydrationResult -Name $caFolderName -Path (Join-Path -Path $TemplatePath -ChildPath $caFolderName) -Type $caType -Action 'Failed' -Status "The $caFolderName folder must hold one root CA and one issuing CA template"
        return $results
    }
    $rootEntry = $rootEntries | Select-Object -First 1
    $issuingEntry = $issuingEntries | Select-Object -First 1

    # A trusted certificate profile holds the certificate of the CA template whose file name matches its
    # certFileName, for example Cloud-PKI-Root-CA.cer for CloudPKI/Cloud-PKI-Root-CA.json.
    $caKindByFileName = @{}
    foreach ($caEntry in @(@($rootEntry, $issuingEntry) | Where-Object { $_ })) {
        $caKindByFileName[$caEntry.File.BaseName] = $caEntry.Kind
    }
    foreach ($trustedEntry in @($entries | Where-Object { $_.Kind -eq 'TrustedRoot' })) {
        $certBaseName = [System.IO.Path]::GetFileNameWithoutExtension([string]$trustedEntry.Template.certFileName)
        if ($certBaseName -and $caKindByFileName.ContainsKey($certBaseName)) {
            $trustedEntry.CertSource = $caKindByFileName[$certBaseName]
            continue
        }

        Write-HydrationLog -Message "  Failed: $($trustedEntry.File.Name) - certFileName does not name a CA template" -Level Warning
        $results += New-HydrationResult -Name $trustedEntry.Name -Path $trustedEntry.File.FullName -Type $trustedType -Action 'Failed' -Status "certFileName must name a CA template in the $caFolderName folder, for example Cloud-PKI-Root-CA.cer"
        [void]$entries.Remove($trustedEntry)
    }

    $profileEntries = @($entries | Where-Object { $_.Kind -in @('TrustedRoot', 'Scep') })
    $platformFolders = @($profileEntries | ForEach-Object { $_.Folder } | Sort-Object -Unique)

    if ($entries.Count -eq 0) {
        Write-Warning "No certificate templates found in: $TemplatePath"
        return $results
    }

    $profileTypes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($profileEntry in $profileEntries) {
        [void]$profileTypes.Add($profileEntry.OdataType)
    }

    function Get-ExistingEntryMatch {
        param(
            [Parameter(Mandatory)]
            [object]$Entry,

            [Parameter()]
            [AllowEmptyCollection()]
            [object[]]$Candidates = @()
        )

        $typedCandidates = @($Candidates | Where-Object {
                if ($Entry.Kind -in @('RootCA', 'IssuingCA')) {
                    -not $_.cloudCertificationAuthorityType -or $_.cloudCertificationAuthorityType -eq $Entry.Template.cloudCertificationAuthorityType
                } else {
                    -not $_.'@odata.type' -or $_.'@odata.type' -eq $Entry.OdataType
                }
            })
        if ($Entry.Kind -in @('RootCA', 'IssuingCA')) {
            # A CA is never adopted on its name alone: a dependent anchored to an admin's CA could not be removed.
            return Select-HydrationExistingMatch -Candidates $typedCandidates -Name $Entry.Name -RequireTagged
        }
        return Select-HydrationExistingMatch -Candidates $typedCandidates -Name $Entry.Name -LegacyName $Entry.LegacyName -PreferTagged
    }

    function New-EntryNameSet {
        param([Parameter(Mandatory)][string[]]$Kind)

        $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in @($entries | Where-Object { $_.Kind -in $Kind })) {
            [void]$names.Add($entry.LegacyName)
        }
        return , $names
    }

    if ($RemoveExisting) {
        $listFailures = [System.Collections.Generic.List[object]]::new()

        # 1. SCEP profiles, then 2. trusted certificate profiles: a trusted certificate profile can be deleted
        # only when no SCEP profile references it.
        $scepNames = New-EntryNameSet -Kind 'Scep'
        $trustedNames = New-EntryNameSet -Kind 'TrustedRoot'
        $scepTypes = @($profileEntries | Where-Object { $_.Kind -eq 'Scep' } | ForEach-Object { $_.OdataType })
        $trustedTypes = @($profileEntries | Where-Object { $_.Kind -eq 'TrustedRoot' } | ForEach-Object { $_.OdataType })
        $scepFilter = {
            param($graphObject)
            $graphObject.'@odata.type' -in $scepTypes
        }.GetNewClosure()
        $trustedFilter = {
            param($graphObject)
            $graphObject.'@odata.type' -in $trustedTypes
        }.GetNewClosure()

        $scepFailed = $false
        if ($scepNames.Count -gt 0) {
            $scepCandidates = @(Get-HydrationDeleteCandidates -Endpoint $configurationUri -KnownTemplateNames $scepNames -ListFailures $listFailures -CandidateFilter $scepFilter)
            $scepFailed = $listFailures.Count -gt 0
            foreach ($failure in $listFailures) {
                $results += New-HydrationLookupFailedResult -Name 'SCEP certificate profiles' -Type $scepType -Delete -ErrorRecord $failure.ErrorRecord
            }
            $scepResults = @(Invoke-HydrationDeleteCandidates -Candidates $scepCandidates -ResultType $scepType -Label 'SCEP certificate profile(s)')
            if (@($scepResults | Where-Object { $_.Action -eq 'Failed' }).Count -gt 0) {
                $scepFailed = $true
            }
            $results += $scepResults
        }

        $profilesFailed = $scepFailed
        if ($trustedNames.Count -gt 0) {
            if ($scepFailed) {
                Write-HydrationLog -Message '  Skipped: trusted certificate profiles - not all SCEP profiles that may reference them were deleted' -Level Warning
                $results += New-HydrationResult -Name 'Trusted certificate profiles' -Type $trustedType -Action 'Skipped' -Status 'Not deleted: not all SCEP profiles that may reference them were deleted. Run the delete again'
            } else {
                $listFailures.Clear()
                $trustedCandidates = @(Get-HydrationDeleteCandidates -Endpoint $configurationUri -KnownTemplateNames $trustedNames -ListFailures $listFailures -CandidateFilter $trustedFilter)
                $profilesFailed = $listFailures.Count -gt 0
                foreach ($failure in $listFailures) {
                    $results += New-HydrationLookupFailedResult -Name 'Trusted certificate profiles' -Type $trustedType -Delete -ErrorRecord $failure.ErrorRecord
                }
                $trustedResults = @(Invoke-HydrationDeleteCandidates -Candidates $trustedCandidates -ResultType $trustedType -Label 'trusted certificate profile(s)')
                if (@($trustedResults | Where-Object { $_.Action -eq 'Failed' }).Count -gt 0) {
                    $profilesFailed = $true
                }
                $results += $trustedResults
            }
        }

        # 3. Issuing CA, then 4. root CA. CAs are shared by every platform.
        if (-not $allPlatforms) {
            Write-Verbose 'Skipping Cloud PKI CAs - they are shared by all platforms and a platform-scoped delete leaves them in place'
            return $results
        }
        if (-not $rootEntry -and -not $issuingEntry) {
            return $results
        }
        if ($profilesFailed) {
            Write-HydrationLog -Message '  Skipped: Cloud PKI CAs - not all certificate profiles were deleted' -Level Warning
            $results += New-HydrationResult -Name 'Cloud PKI CAs' -Type $caType -Action 'Skipped' -Status 'Not deleted: not all certificate profiles were deleted. Run the delete again'
            return $results
        }

        try {
            if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                $null = Update-HydrationGraphTokenIfNeeded
            }
            $tenantCas = @(Get-GraphPagedResults -Uri $caUri)
        } catch {
            $caListError = $_
            # Without the license the tenant has no Cloud PKI CAs to read; that is not a failed delete.
            if (-not (Test-HydrationCloudPkiLicense).IsLicensed) {
                Write-HydrationLog -Message '  Skipped: Cloud PKI CAs - Microsoft Cloud PKI license is missing' -Level Info
                $results += New-HydrationResult -Name 'Cloud PKI CAs' -Type $caType -Action 'Skipped' -Status 'Skipped: Microsoft Cloud PKI license is missing, so there are no Cloud PKI CAs to delete'
                return $results
            }
            $results += New-HydrationLookupFailedResult -Name 'Cloud PKI CAs' -Type $caType -Delete -ErrorRecord $caListError
            return $results
        }

        $caNames = New-EntryNameSet -Kind 'RootCA', 'IssuingCA'
        $deletedCaIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $manualSteps = 'Cloud PKI deletes an issuing CA only after it is paused, its leaf certificates are revoked, and the CA is revoked. The kit does not revoke CAs; do it in the Intune admin center (Tenant administration > Cloud PKI), then run the delete again'

        foreach ($caKind in @('issuingCertificationAuthority', 'rootCertificationAuthority')) {
            foreach ($ca in @($tenantCas | Where-Object { $_.cloudCertificationAuthorityType -eq $caKind })) {
                $caName = [string]$ca.displayName
                if ([string]::IsNullOrWhiteSpace($caName)) {
                    continue
                }

                $deleteDecision = Resolve-HydrationMarkedDeleteCandidate -Name $caName -Description $ca.description -KnownTemplateNames $caNames -FullObjectUri "$caUri/$($ca.id)"
                if (-not $deleteDecision.IsMatch) {
                    Write-Verbose "Skipping '$caName' - $($deleteDecision.Message)"
                    continue
                }

                if ($caKind -eq 'issuingCertificationAuthority' -and $ca.certificationAuthorityStatus -ne 'revoked') {
                    Write-HydrationLog -Message "  Skipped: $caName - CA is $($ca.certificationAuthorityStatus), not revoked" -Level Warning
                    $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'Skipped' -Status "Not deleted: CA status is '$($ca.certificationAuthorityStatus)'. $manualSteps"
                    continue
                }

                if ($caKind -eq 'rootCertificationAuthority') {
                    $anchored = @($tenantCas | Where-Object {
                            $_.cloudCertificationAuthorityType -ne 'rootCertificationAuthority' -and
                            [string]$_.certificationAuthorityIssuerId -eq [string]$ca.id -and
                            -not $deletedCaIds.Contains([string]$_.id)
                        })
                    if ($anchored.Count -gt 0) {
                        Write-HydrationLog -Message "  Skipped: $caName - $($anchored.Count) issuing CA(s) are still anchored to it" -Level Warning
                        $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'Skipped' -Status "Not deleted: $($anchored.Count) issuing CA(s) are still anchored to this root CA. A root CA can be deleted only after its issuing CAs. $manualSteps"
                        continue
                    }
                }

                if ($PSCmdlet.ShouldProcess($caName, 'Delete Cloud PKI certification authority')) {
                    try {
                        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
                            $null = Update-HydrationGraphTokenIfNeeded
                        }
                        $null = Invoke-MgGraphRequest -Method DELETE -Uri "$caUri/$($ca.id)" -ErrorAction Stop
                        [void]$deletedCaIds.Add([string]$ca.id)
                        Write-HydrationLog -Message "  Deleted: $caName" -Level Info
                        $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'Deleted' -Status 'Success'
                    } catch {
                        $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
                        if (Test-GraphResourceNotFound -ErrorRecord $_) {
                            [void]$deletedCaIds.Add([string]$ca.id)
                            Write-HydrationLog -Message "  Skipped: $caName (already deleted)" -Level Info
                            $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'Skipped' -Status 'Already deleted' -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                            continue
                        }
                        Write-HydrationLog -Message "  Failed: $caName - $($errorDetail.Message)" -Level Warning
                        $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'Failed' -Status "Delete failed: $($errorDetail.Message)" -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode
                    }
                } else {
                    [void]$deletedCaIds.Add([string]$ca.id)
                    Write-HydrationLog -Message "  WouldDelete: $caName" -Level Info
                    $results += New-HydrationResult -Name $caName -Id $ca.id -Type $caType -Action 'WouldDelete' -Status 'DryRun'
                }
            }
        }

        return $results
    }

    # Create: requires the Microsoft Cloud PKI license
    $license = Test-HydrationCloudPkiLicense
    if (-not $license.IsLicensed) {
        $status = if ($license.Error) {
            "Skipped: the Microsoft Cloud PKI license could not be verified ($($license.Error)). Nothing was created"
        } else {
            'Skipped: Microsoft Cloud PKI license is missing (Cloud PKI add-on or Microsoft 365 E5 required)'
        }
        Write-HydrationLog -Message "  $status" -Level Warning
        foreach ($entry in $entries) {
            $results += New-HydrationResult -Name $entry.Name -Path $entry.File.FullName -Type $entry.ResultType -Action 'Skipped' -Status $status
        }
        return $results
    }

    $caListFailed = $false
    $existingCas = @()
    try {
        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        $existingCas = @(Get-GraphPagedResults -Uri $caUri)
    } catch {
        Write-Warning "Could not retrieve existing Cloud PKI CAs: $_"
        $caListFailed = $true
    }

    $profileListFailed = $false
    $existingProfiles = @()
    if ($profileEntries.Count -gt 0) {
        try {
            $existingProfiles = @(Get-GraphPagedResults -Uri "$configurationUri`?`$select=id,displayName,description" | Where-Object { -not $_.'@odata.type' -or $profileTypes.Contains([string]$_.'@odata.type') })
        } catch {
            Write-Warning "Could not retrieve existing device configurations: $_"
            $profileListFailed = $true
        }
    }

    # Each dependency ends in one state: Ready (Object holds the Graph object), Pending (would be created
    # in a dry run), or Unavailable (Reason says why dependents are skipped).
    function New-DependencyState {
        param([string]$State, [object]$Object, [string]$Reason)
        return [pscustomobject]@{ State = $State; Object = $Object; Reason = $Reason }
    }

    function Invoke-EntryCreate {
        param(
            [Parameter(Mandatory)]
            [string]$Uri,

            [Parameter(Mandatory)]
            [object]$Body
        )

        if ($script:HydrationState -and $script:HydrationState.RefreshToken -and $script:HydrationState.TokenExpiresAt) {
            $null = Update-HydrationGraphTokenIfNeeded
        }
        return Invoke-HydrationGraphCreate -Uri $Uri -Body ($Body | ConvertTo-Json -Depth 20) -ContentType 'application/json' -ErrorAction Stop
    }

    function New-EntryBody {
        param([Parameter(Mandatory)][object]$Entry)

        $body = Copy-DeepObject -InputObject $Entry.Template
        Remove-ReadOnlyGraphProperties -InputObject $body
        $body.displayName = $Entry.Name
        $description = New-HydrationDescription -ExistingText ([string]$Entry.Template.description)
        if ($body.PSObject.Properties['description']) {
            $body.description = $description
        } else {
            $body | Add-Member -NotePropertyName 'description' -NotePropertyValue $description
        }
        return $body
    }

    function Set-BodyProperty {
        param([object]$Body, [string]$Name, [object]$Value)
        if ($Body.PSObject.Properties[$Name]) {
            $Body.$Name = $Value
        } else {
            $Body | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
        }
    }

    # Processes one CA entry and returns its dependency state.
    function Invoke-CertificationAuthorityEntry {
        param(
            [Parameter(Mandatory)]
            [object]$Entry,

            [Parameter()]
            [AllowNull()]
            [object]$IssuerState,

            [Parameter(Mandatory)]
            [string[]]$RequiredProperty
        )

        if ($caListFailed) {
            $resultList.Add((New-HydrationLookupFailedResult -Name $Entry.Name -Path $Entry.File.FullName -Type $caType))
            return New-DependencyState 'Unavailable' $null 'existing Cloud PKI CAs could not be read'
        }

        $existing = Get-ExistingEntryMatch -Entry $Entry -Candidates $existingCas
        if ($existing) {
            Write-HydrationLog -Message "  Skipped: $($Entry.Name)" -Level Info
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Id $existing.id -Path $Entry.File.FullName -Type $caType -Action 'Skipped' -Status 'Already exists'))
            if ([string]$existing.certificationAuthorityStatus -in @('revoked', 'paused')) {
                $hint = if ($existing.certificationAuthorityStatus -eq 'revoked') {
                    'Run the delete to remove it, then run the hydration again'
                } else {
                    'Resume it in the Intune admin center (Tenant administration > Cloud PKI), then run the hydration again'
                }
                return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' is $($existing.certificationAuthorityStatus). $hint"
            }
            if ($WhatIfPreference) {
                return New-DependencyState 'Pending' $existing $null
            }
            $ready = Wait-HydrationCloudPkiCertificationAuthority -CertificationAuthority $existing -RequiredProperty $RequiredProperty
            if (Test-HydrationCloudPkiCertificationAuthorityReady -CertificationAuthority $ready -RequiredProperty $RequiredProperty) {
                return New-DependencyState 'Ready' $ready $null
            }
            return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' is not ready yet (status '$($ready.certificationAuthorityStatus)'). Run the hydration again"
        }

        if ($IssuerState -and $IssuerState.State -eq 'Pending' -and -not $WhatIfPreference) {
            $IssuerState = New-DependencyState 'Unavailable' $null 'the root CA was not created'
        }
        if ($IssuerState -and $IssuerState.State -eq 'Unavailable') {
            $status = "Skipped: dependency not available - $($IssuerState.Reason)"
            Write-HydrationLog -Message "  Skipped: $($Entry.Name) - $($IssuerState.Reason)" -Level Warning
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $caType -Action 'Skipped' -Status $status))
            return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' was not created"
        }

        if (-not $PSCmdlet.ShouldProcess($Entry.Name, 'Create Cloud PKI certification authority')) {
            Write-HydrationLog -Message "  WouldCreate: $($Entry.Name)" -Level Info
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $caType -Action 'WouldCreate' -Status 'DryRun'))
            return New-DependencyState 'Pending' $null $null
        }

        $body = New-EntryBody -Entry $Entry
        if ($IssuerState) {
            Set-BodyProperty -Body $body -Name 'certificationAuthorityIssuerId' -Value ([string]$IssuerState.Object.id)
        }

        try {
            $created = Invoke-EntryCreate -Uri $caUri -Body $body
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            Write-HydrationLog -Message "  Failed: $($Entry.Name) - $($errorDetail.Message)" -Level Warning
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $caType -Action 'Failed' -Status $errorDetail.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode))
            return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' could not be created"
        }

        Write-HydrationLog -Message "  Created: $($Entry.Name)" -Level Info
        $ready = Wait-HydrationCloudPkiCertificationAuthority -CertificationAuthority $created -RequiredProperty $RequiredProperty
        if (Test-HydrationCloudPkiCertificationAuthorityReady -CertificationAuthority $ready -RequiredProperty $RequiredProperty) {
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Id $created.id -Path $Entry.File.FullName -Type $caType -Action 'Created' -Status 'Success'))
            return New-DependencyState 'Ready' $ready $null
        }

        $resultList.Add((New-HydrationResult -Name $Entry.Name -Id $created.id -Path $Entry.File.FullName -Type $caType -Action 'Created' -Status "Created; not active yet (status '$($ready.certificationAuthorityStatus)'). Run the hydration again to create the objects that depend on it"))
        return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' is not active yet. Run the hydration again"
    }

    # Processes one profile entry and returns its dependency state. $Prepare adds the runtime references to the body.
    function Invoke-ProfileEntry {
        param(
            [Parameter(Mandatory)]
            [object]$Entry,

            [Parameter(Mandatory)]
            [object[]]$Dependencies,

            [Parameter(Mandatory)]
            [scriptblock]$Prepare
        )

        if ($profileListFailed) {
            $resultList.Add((New-HydrationLookupFailedResult -Name $Entry.Name -Path $Entry.File.FullName -Type $Entry.ResultType))
            return New-DependencyState 'Unavailable' $null 'existing device configurations could not be read'
        }

        $existing = Get-ExistingEntryMatch -Entry $Entry -Candidates $existingProfiles
        if ($existing) {
            Write-HydrationLog -Message "  Skipped: $($Entry.Name)" -Level Info
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Id $existing.id -Path $Entry.File.FullName -Type $Entry.ResultType -Action 'Skipped' -Status 'Already exists'))
            return New-DependencyState 'Ready' $existing $null
        }

        $unavailable = @($Dependencies | Where-Object { $_.State -eq 'Unavailable' -or ($_.State -eq 'Pending' -and -not $WhatIfPreference) }) | Select-Object -First 1
        if ($unavailable) {
            $reason = if ($unavailable.Reason) { $unavailable.Reason } else { 'a dependency was not created' }
            Write-HydrationLog -Message "  Skipped: $($Entry.Name) - $reason" -Level Warning
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $Entry.ResultType -Action 'Skipped' -Status "Skipped: dependency not available - $reason"))
            return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' was not created"
        }

        if (-not $PSCmdlet.ShouldProcess($Entry.Name, 'Create certificate profile')) {
            Write-HydrationLog -Message "  WouldCreate: $($Entry.Name)" -Level Info
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $Entry.ResultType -Action 'WouldCreate' -Status 'DryRun'))
            return New-DependencyState 'Pending' $null $null
        }

        try {
            $body = New-EntryBody -Entry $Entry
            & $Prepare $body
            $created = Invoke-EntryCreate -Uri $configurationUri -Body $body
        } catch {
            $errorDetail = Get-GraphErrorDetail -ErrorRecord $_
            Write-HydrationLog -Message "  Failed: $($Entry.Name) - $($errorDetail.Message)" -Level Warning
            $resultList.Add((New-HydrationResult -Name $Entry.Name -Path $Entry.File.FullName -Type $Entry.ResultType -Action 'Failed' -Status $errorDetail.Message -HttpStatus $errorDetail.HttpStatus -ErrorCode $errorDetail.ErrorCode))
            return New-DependencyState 'Unavailable' $null "'$($Entry.Name)' could not be created"
        }

        Write-HydrationLog -Message "  Created: $($Entry.Name)" -Level Info
        $resultList.Add((New-HydrationResult -Name $Entry.Name -Id $created.id -Path $Entry.File.FullName -Type $Entry.ResultType -Action 'Created' -Status 'Success'))
        return New-DependencyState 'Ready' $created $null
    }

    $resultList = [System.Collections.Generic.List[object]]::new()
    foreach ($earlyResult in $results) {
        $resultList.Add($earlyResult)
    }

    $missingCaState = New-DependencyState 'Unavailable' $null "no CA template in the $caFolderName folder"
    $rootState = if ($rootEntry) {
        Invoke-CertificationAuthorityEntry -Entry $rootEntry -RequiredProperty 'certificateDownloadUrl'
    } else {
        $missingCaState
    }
    $issuingState = if ($issuingEntry) {
        Invoke-CertificationAuthorityEntry -Entry $issuingEntry -IssuerState $rootState -RequiredProperty 'scepServerUrl', 'certificateDownloadUrl'
    } else {
        $missingCaState
    }

    # The trusted certificate link must name the Graph host of the connected cloud.
    $graphBaseUri = [string]$script:GraphEndpoint
    if (-not $graphBaseUri -and -not $WhatIfPreference -and @($profileEntries | Where-Object { $_.Kind -eq 'Scep' }).Count -gt 0) {
        $graphEnvironment = (Get-MgContext).Environment
        if (-not $graphEnvironment) {
            $graphEnvironment = 'Global'
        }
        $graphBaseUri = [string](Get-HydrationGraphEnvironmentInfo -Environment $graphEnvironment).Endpoint
    }
    $graphBaseUri = ([string]$graphBaseUri).TrimEnd('/')
    foreach ($folder in $platformFolders) {
        $folderEntries = @($profileEntries | Where-Object { $_.Folder -eq $folder })
        $trustedEntries = @($folderEntries | Where-Object { $_.Kind -eq 'TrustedRoot' })
        $scepEntries = @($folderEntries | Where-Object { $_.Kind -eq 'Scep' })

        $duplicateSources = @($trustedEntries | Group-Object -Property CertSource | Where-Object { $_.Count -gt 1 })
        if ($duplicateSources.Count -gt 0) {
            foreach ($entry in $folderEntries) {
                $resultList.Add((New-HydrationResult -Name $entry.Name -Path $entry.File.FullName -Type $entry.ResultType -Action 'Failed' -Status "The $folder folder must hold at most one trusted certificate template per CA"))
            }
            continue
        }

        $trustedStates = @{
            RootCA    = New-DependencyState 'Unavailable' $null "no trusted root certificate template in the $folder folder"
            IssuingCA = New-DependencyState 'Unavailable' $null "no trusted issuing CA certificate template in the $folder folder"
        }
        foreach ($trustedEntry in $trustedEntries) {
            $caState = if ($trustedEntry.CertSource -eq 'RootCA') { $rootState } else { $issuingState }
            $trustedStates[$trustedEntry.CertSource] = Invoke-ProfileEntry -Entry $trustedEntry -Dependencies @($caState) -Prepare {
                param($body)
                Set-BodyProperty -Body $body -Name 'trustedRootCertificate' -Value (Get-HydrationCloudPkiCertificateContent -CertificateDownloadUrl ([string]$caState.Object.certificateDownloadUrl))
            }
        }

        # The SCEP profile links the trusted certificate of the root CA that anchors the issuing CA.
        $rootTrustedState = $trustedStates['RootCA']
        foreach ($scepEntry in $scepEntries) {
            $null = Invoke-ProfileEntry -Entry $scepEntry -Dependencies @($issuingState, $rootTrustedState) -Prepare {
                param($body)
                Set-BodyProperty -Body $body -Name 'scepServerUrls' -Value @([string]$issuingState.Object.scepServerUrl)
                Set-BodyProperty -Body $body -Name 'rootCertificate@odata.bind' -Value "$graphBaseUri/beta/deviceManagement/deviceConfigurations('$($rootTrustedState.Object.id)')"
            }
        }
    }

    return @($resultList)
}
