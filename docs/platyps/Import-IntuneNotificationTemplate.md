---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Import-IntuneNotificationTemplate

## SYNOPSIS
Imports notification message templates from JSON templates

## SYNTAX

```
Import-IntuneNotificationTemplate [[-TemplatePath] <String>] [-RemoveExisting]
 [-ProgressAction <ActionPreference>] [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION
Reads templates from Templates/Notifications (including First Alert, Second Alert, and Final Alert compliance warning templates) and creates notificationMessageTemplates with localized messages.

## EXAMPLES

### EXAMPLE 1
```
Import-IntuneNotificationTemplate
```

## PARAMETERS

### -TemplatePath
Path to the notifications template directory (defaults to Templates/Notifications)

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
Imported notification templates are not automatically attached to existing compliance policies. To wire them into a compliance policy's escalation schedule in the Microsoft Intune admin center:

1. Review and customize the localized messages under **Devices > Compliance > Notifications**.
2. Open **Devices > Compliance**, select a compliance policy, and go to **Properties > Actions for noncompliance > Edit**.
3. Add **Send email to end user** actions for `[IHD] First Alert`, `[IHD] Second Alert`, and `[IHD] Final Alert` with your chosen **Schedule (days after noncompliance)** values (for example, day 0 or 1, day 3, and day 5 or 7 before a block or retire action).
4. Optionally add **Additional recipients**, then select **Review + save**.

## RELATED LINKS
[Actions for noncompliance in Microsoft Intune](https://learn.microsoft.com/en-us/intune/intune-service/protect/actions-for-noncompliance)
