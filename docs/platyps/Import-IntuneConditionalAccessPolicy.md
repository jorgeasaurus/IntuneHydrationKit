---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Import-IntuneConditionalAccessPolicy

## SYNOPSIS
Imports Conditional Access starter pack

## SYNTAX

```
Import-IntuneConditionalAccessPolicy [[-TemplatePath] <String>] [[-Prefix] <String>] [-RemoveExisting]
 [-ProgressAction <ActionPreference>] [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION
Imports CA policies from templates with state forced to disabled.
All policies are created in disabled state for safety.

## EXAMPLES

### EXAMPLE 1
```
Import-IntuneConditionalAccessPolicy -TemplatePath ./Templates/ConditionalAccess
```

### EXAMPLE 2
```
Import-IntuneConditionalAccessPolicy -TemplatePath ./Templates/ConditionalAccess -Prefix "Hydration - "
```

## PARAMETERS

### -TemplatePath
Path to the CA template directory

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

### -Prefix
Optional prefix to add to policy names

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: 2
Default value: $script:ImportPrefix
Accept pipeline input: False
Accept wildcard characters: False
```

### -RemoveExisting
If specified, removes existing objects created by this kit instead of importing new ones.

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
All policies are imported in disabled state. Before enabling policies, exclude your tenant's emergency access (break-glass) accounts under Users > Exclude (all-user templates exclude only the built-in Directory Synchronization Accounts role by default). Before enabling `Require compliant device`, deploy Intune compliance policies. Before enabling `Require app protection policy`, assign iOS and Android Intune App Protection Policies (such as those in `Templates/AppProtection/`) and ensure devices have the required broker app (Microsoft Authenticator on iOS, Intune Company Portal on Android).

## RELATED LINKS
