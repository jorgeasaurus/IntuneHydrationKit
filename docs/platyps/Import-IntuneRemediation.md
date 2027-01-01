---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Import-IntuneRemediation

## SYNOPSIS
Imports Windows remediation script packages (device health scripts) from templates

## SYNTAX

```
Import-IntuneRemediation [[-TemplatePath] <String>] [[-Platform] <String[]>] [-RemoveExisting]
 [-ProgressAction <ActionPreference>] [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION
Reads JSON templates and their bundled detection/remediation PowerShell scripts from Templates/Remediations (including Windows - Disk Cleanup and Windows - Time Synchronization) and creates unassigned Intune Remediations via Microsoft Graph (`beta/deviceManagement/deviceHealthScripts`).

Intune Remediations require Windows 10/11 Enterprise E3/E5, Education A3/A5, or VDA licensing. When the required license is missing or the `deviceHealthScripts` endpoint is unavailable, templates are skipped with a clear message and no tenant writes are performed.

## EXAMPLES

### EXAMPLE 1
```
Import-IntuneRemediation -WhatIf
```

### EXAMPLE 2
```
Import-IntuneRemediation -Platform Windows
```

### EXAMPLE 3
```
Import-IntuneRemediation -RemoveExisting -Confirm:$false
```

## PARAMETERS

### -TemplatePath
Path to the remediations template directory (defaults to Templates/Remediations)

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
Filter templates by platform. Valid values: Windows, All. Defaults to 'All'.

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
If specified, removes existing remediation scripts created by this kit instead of importing new ones.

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

### PSCustomObject[]

## NOTES
Imported remediations are created unassigned by design so administrators can review the detection and remediation scripts and assign schedules in the Microsoft Intune admin center under **Devices > Scripts and remediations > Remediations**.

## RELATED LINKS
[Use Remediations to detect and fix support issues](https://learn.microsoft.com/en-us/intune/device-management/tools/deploy-remediations)
