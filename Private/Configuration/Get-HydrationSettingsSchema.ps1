function Get-HydrationSettingsSchema {
    [CmdletBinding()]
    param()

    $moduleRoot = if (Get-Command -Name 'Get-HydrationModuleRoot' -ErrorAction SilentlyContinue) {
        Get-HydrationModuleRoot
    } elseif ($script:ModuleRoot -and (Test-Path -Path $script:ModuleRoot)) {
        $script:ModuleRoot
    } else {
        Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    }
    $schemaPath = Join-Path -Path $moduleRoot -ChildPath 'settings.schema.json'

    if (-not (Test-Path -Path $schemaPath)) {
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("Settings schema not found at '$schemaPath'."),
            'SettingsSchemaNotFound',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound,
            $schemaPath
        )
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $schemaContent = Get-Content -Path $schemaPath -Raw -Encoding utf8 -ErrorAction Stop
    return $schemaContent | ConvertFrom-Json -AsHashtable
}
