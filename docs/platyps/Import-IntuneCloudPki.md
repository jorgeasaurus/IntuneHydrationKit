---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Import-IntuneCloudPki

## SYNOPSIS
Imports a Microsoft Cloud PKI root and issuing CA with trusted certificate and SCEP certificate profiles

## SYNTAX

```
Import-IntuneCloudPki [[-TemplatePath] <String>] [[-Platform] <String[]>] [-RemoveExisting]
 [-ProgressAction <ActionPreference>] [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION
Reads templates from Templates/Certificates and creates, in dependency order:

1. The Cloud PKI root CA (CloudPKI folder, cloudCertificationAuthorityType rootCertificationAuthority).
2. The Cloud PKI issuing CA, anchored to the root CA by its ID.
3. Trusted certificate profiles per platform folder, holding the public root CA and issuing CA certificates.
   A trusted certificate template names its CA through certFileName (Cloud-PKI-Root-CA.cer for
   CloudPKI/Cloud-PKI-Root-CA.json).
4. One SCEP certificate profile per platform folder, pointing at the issuing CA SCEP server URL and linked to the root CA trusted certificate profile of the same folder.

CA and trusted certificate references are resolved at runtime. Profiles are created unassigned. Templates hold no private keys or secrets; Cloud PKI keeps the CA keys.

Creates require the Microsoft Cloud PKI license (the CLOUD_PKI service plan, included in the Cloud PKI add-on and Microsoft 365 E5). Without it, or when the license cannot be verified, every template is reported as Skipped and nothing is sent to Graph.

Delete removes SCEP profiles first, then trusted certificate profiles, then CAs, and only objects that carry the hydration marker and a template name. Cloud PKI deletes only a revoked issuing CA, and a root CA only after its issuing CAs are gone. The kit never pauses or revokes a CA, so an active CA is reported as Skipped with the manual steps. CAs are shared by all platforms, so a platform-scoped delete leaves them in place.

## EXAMPLES

### EXAMPLE 1
```
Import-IntuneCloudPki -WhatIf
```

### EXAMPLE 2
```
Import-IntuneCloudPki -Platform Windows, macOS
```

### EXAMPLE 3
```
Import-IntuneCloudPki -RemoveExisting
```

## PARAMETERS

### -TemplatePath
Path to the certificate template directory (defaults to Templates/Certificates)

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 1
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -Platform
Platforms whose trusted certificate and SCEP profiles to process: Windows, macOS, iOS, Android, or All.
The CAs are created for any platform.

```yaml
Type: String[]
Parameter Sets: (All)
Aliases:

Required: False
Position: 2
Default value: @('All')
Accept pipeline input: False
Accept wildcard characters: False
```

### -RemoveExisting
Delete the kit's Cloud PKI objects instead of creating them

```yaml
Type: SwitchParameter
Parameter Sets: (All)
Aliases:

Required: False
Position: Named
Default value: False
Accept pipeline input: False
Accept wildcard characters: False
```

### -WhatIf
Shows what would happen if the cmdlet runs.
The cmdlet is not run.

```yaml
Type: SwitchParameter
Parameter Sets: (All)
Aliases: wi

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -Confirm
Prompts you for confirmation before running the cmdlet.

```yaml
Type: SwitchParameter
Parameter Sets: (All)
Aliases: cf

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ProgressAction
Controls how progress updates are displayed during command execution.

```yaml
Type: ActionPreference
Parameter Sets: (All)
Aliases: proga

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### CommonParameters
This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable, -InformationAction, -InformationVariable, -OutVariable, -OutBuffer, -PipelineVariable, -Verbose, -WarningAction, and -WarningVariable. For more information, see [about_CommonParameters](http://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

## OUTPUTS

## NOTES
Graph endpoints: beta/deviceManagement/cloudCertificationAuthority and beta/deviceManagement/deviceConfigurations.
The SCEP server URL keeps the {{CloudPKIFQDN}} variable; Intune replaces it on the device.

## RELATED LINKS

[Microsoft Cloud PKI](https://learn.microsoft.com/en-us/intune/cloud-pki/)
