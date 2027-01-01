---
external help file: IntuneHydrationKit-help.xml
Module Name: IntuneHydrationKit
online version:
schema: 2.0.0
---

# Connect-IntuneHydration

## SYNOPSIS
Connects to Microsoft Graph with required scopes for Intune hydration

## SYNTAX

### Interactive (Default)
```
Connect-IntuneHydration [[-TenantId] <String>] [-Interactive] [-Environment <String>] [-Scopes <String[]>]
 [-ForceConsent] [-ProgressAction <ActionPreference>] [<CommonParameters>]
```

### ClientSecret
```
Connect-IntuneHydration -TenantId <String> -ClientId <String> -ClientSecret <SecureString>
 [-Environment <String>] [-ProgressAction <ActionPreference>] [<CommonParameters>]
```

### AccessToken
```
Connect-IntuneHydration -TenantId <String> -AccessToken <SecureString> [-Environment <String>]
 [-ProgressAction <ActionPreference>] [<CommonParameters>]
```

## DESCRIPTION
Establishes authentication to Microsoft Graph using interactive, client secret or access token auth.
Supports multiple cloud environments: Global (Commercial), USGov, USGovDoD, Germany, China.

Access token auth connects with a token minted elsewhere, for example by a pipeline through a
federated credential. The token's tenant (tid claim) must equal -TenantId; otherwise the command
throws before it disconnects or connects anything.

## EXAMPLES

### EXAMPLE 1
```
Connect-IntuneHydration -Interactive -Environment USGov
```

Interactive sign-in for a government cloud tenant. The tenant ID is discovered after browser sign-in.

### EXAMPLE 2
```
Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive
```

### EXAMPLE 3
```
Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -ClientId "app-id" -ClientSecret $secret
```

### EXAMPLE 4
```
Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -Interactive -Environment USGov
```

### EXAMPLE 5
```
Connect-IntuneHydration -TenantId "00000000-0000-0000-0000-000000000000" -AccessToken $token
```

Connect with an access token (SecureString) minted outside the module.

## PARAMETERS

### -TenantId
The Azure AD tenant ID (GUID format). Optional for interactive authentication; required for client secret
and access token authentication.

```yaml
Type: String
Parameter Sets: Interactive, ClientSecret, AccessToken
Aliases:

Required: False for Interactive, True for ClientSecret and AccessToken
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ClientId
Application (client) ID for app registration auth

```yaml
Type: String
Parameter Sets: ClientSecret
Aliases:

Required: True
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ClientSecret
Client secret for authentication (use SecureString for production)

```yaml
Type: SecureString
Parameter Sets: ClientSecret
Aliases:

Required: True
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -AccessToken
Microsoft Graph access token (SecureString) for access token authentication. The token is not refreshed,
so it must stay valid for the whole run. App-only tokens (roles claim, no scp claim) skip delegated scope
validation in Test-IntunePrerequisites.

```yaml
Type: SecureString
Parameter Sets: AccessToken
Aliases:

Required: True
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -Interactive
Use interactive authentication

```yaml
Type: SwitchParameter
Parameter Sets: Interactive
Aliases:

Required: True
Position: Named
Default value: False
Accept pipeline input: False
Accept wildcard characters: False
```

### -Environment
Graph environment: Global, USGov, USGovDoD, Germany, China

```yaml
Type: String
Parameter Sets: (All)
Aliases:

Required: False
Position: Named
Default value: Global
Accept pipeline input: False
Accept wildcard characters: False
```

### -Scopes
Delegated Microsoft Graph scopes to request for interactive authentication.
Defaults to the full Intune Hydration Kit scope set when omitted.

```yaml
Type: String[]
Parameter Sets: Interactive
Aliases:

Required: False
Position: Named
Default value: None
Accept pipeline input: False
Accept wildcard characters: False
```

### -ForceConsent
Request the Microsoft identity consent prompt during interactive authentication.

```yaml
Type: SwitchParameter
Parameter Sets: Interactive
Aliases:

Required: False
Position: Named
Default value: False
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

## RELATED LINKS
