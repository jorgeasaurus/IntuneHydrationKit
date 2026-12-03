---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Repair-IntuneBaselineScopeTag

## SYNOPSIS
Repairs hydration kit Settings Catalog policies that reference a scope tag missing from the tenant

## SYNTAX

```
Repair-IntuneBaselineScopeTag [-PolicyId <String[]>] [-StaleScopeTagId <String[]>] [-IncludeUnmanaged]
 [-ProgressAction <ActionPreference>] [-WhatIf] [-Confirm] [<CommonParameters>]
```

## DESCRIPTION
IntuneHydrationKit 1.4.1 and earlier imported the 80 CISv3 Edge L1 policies with the source
tenant's scope tag ID (2).
In a tenant without that tag the Intune admin center shows "Scope tag deleted".
Updating the module does not repair them because existing policies are skipped on import.

This command finds Settings Catalog policies created by the kit (hydration marker in the
description) whose roleScopeTagIds reference an ID that does not exist in the tenant, removes
the missing IDs, and falls back to the built-in Default scope tag (0) when no valid ID remains.
Only roleScopeTagIds is changed; settings and assignments are untouched.
Each change is read back and verified.

A scope tag ID that exists in the tenant is left alone by default, because a deliberate tag
cannot be told apart from a coincidental match.
Use -StaleScopeTagId to remove specific existing IDs as well.

Reading the tenant's scope tags requires the DeviceManagementRBAC.Read.All permission, which
Connect-IntuneHydration does not request by default.
Connect with it explicitly, for example:

Connect-IntuneHydration -TenantId \<tenant\> -Interactive -Scopes 'DeviceManagementConfiguration.ReadWrite.All', 'DeviceManagementRBAC.Read.All'

## EXAMPLES

### EXAMPLE 1
```
Repair-IntuneBaselineScopeTag -WhatIf
```

Lists the policies that would be repaired without changing anything.

### EXAMPLE 2
```
Repair-IntuneBaselineScopeTag
```

Repairs every hydration kit Settings Catalog policy that references a missing scope tag.

### EXAMPLE 3
```
Repair-IntuneBaselineScopeTag -StaleScopeTagId 2 -WhatIf
```

Previews removing scope tag 2 from hydration kit policies in a tenant where a tag with ID 2 exists.

## PARAMETERS

### -PolicyId
Limit the repair to these policy IDs.
Explicitly listed policies are repaired even without the
hydration marker.

```yaml
Type: String[]
Parameter Sets: (All)
Aliases:

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -StaleScopeTagId
Scope tag IDs to remove even though they exist in the tenant.
Use when the tenant has its own
scope tag with the same ID as the one carried by the templates (2).
The Default scope tag (0)
is never removed.

```yaml
Type: String[]
Parameter Sets: (All)
Aliases:

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -IncludeUnmanaged
Also repair Settings Catalog policies that do not carry the hydration marker.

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

### PSCustomObject with Name, Id, Before, After, Status and Reason for each policy that needed repair.
### Status is Repaired, WouldRepair, Skipped or Failed.
## NOTES

## RELATED LINKS
