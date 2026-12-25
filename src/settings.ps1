function Get-AiSettingsPath {
    $override = [Environment]::GetEnvironmentVariable('AIAGENTS_CONFIG')
    if (-not [string]::IsNullOrEmpty($override)) { return $override }
    $local = [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
    if ([string]::IsNullOrEmpty($local)) {
        $local = Join-Path ([Environment]::GetEnvironmentVariable('USERPROFILE')) 'AppData\Local'
    }
    return (Join-Path $local 'AIAgents\config.json')
}

function ConvertTo-AiSettingEnvName {
    param([Parameter(Mandatory = $true)][string]$Name)
    return ('AIAGENTS_' + ($Name -creplace '([a-z0-9])([A-Z])', '$1_$2').ToUpperInvariant())
}

function Expand-AiSettingValue {
    param($Value)
    if ($Value -isnot [string]) { return $Value }
    if ($Value -eq '~' -or $Value.StartsWith('~/') -or $Value.StartsWith('~\')) {
        $Value = [Environment]::GetEnvironmentVariable('USERPROFILE') + $Value.Substring(1)
    }
    return [Environment]::ExpandEnvironmentVariables($Value)
}

function Get-AiSetting {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [object]$Default = $null
    )
    $raw = [Environment]::GetEnvironmentVariable((ConvertTo-AiSettingEnvName -Name $Name))
    if ($null -ne $raw) {
        if ($raw.StartsWith('{') -or $raw.StartsWith('[')) {
            try {
                $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
                if ($parsed -is [array]) { return , $parsed }
                return $parsed
            } catch {
            }
        }
        return (Expand-AiSettingValue -Value $raw)
    }
    try {
        $path = Get-AiSettingsPath
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $data = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($data -is [System.Management.Automation.PSCustomObject]) {
                $prop = $data.PSObject.Properties[$Name]
                if ($null -ne $prop) {
                    $value = $prop.Value
                    if ($value -is [array]) { return , $value }
                    return (Expand-AiSettingValue -Value $value)
                }
            }
        }
    } catch {
    }
    return $Default
}
