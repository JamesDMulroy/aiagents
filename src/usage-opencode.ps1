function global:ConvertFrom-OcPlanUsage {
    [CmdletBinding()]
    param(
        [object]$Response
    )

    foreach ($usage in @($Response.windows)) {
        if ($null -ne $usage) {
            [pscustomobject]@{
                Provider = 'opencode'
                Pool = 'opencode'
                Window = "$($usage.Window)"
                UsedPct = [int]$usage.Percent
                ResetsAt = $usage.ResetsAt
                Note = "$($usage.Status)"
            }
        }
    }
}

function global:Get-AiOpenCodeUsage {
    [CmdletBinding()]
    param()

    try {
        $apiKey = $env:OPENCODE_API_KEY
        if (-not $apiKey) {
        # The key file is the opencodeKeyFile setting (or AIAGENTS_OPENCODE_KEY_FILE). There is no default.
        $keyFile = $env:AIAGENTS_OPENCODE_KEY_FILE
        if (-not $keyFile -and (Get-Command Get-AiSetting -ErrorAction SilentlyContinue)) {
            $keyFile = Get-AiSetting -Name 'opencodeKeyFile' -Default ''
        }
            if ($keyFile -and (Test-Path -LiteralPath $keyFile)) {
                $line = Get-Content -LiteralPath $keyFile -ErrorAction Stop |
                    Where-Object { $_ -match '^\s*OPENCODE_API_KEY\s*=' } |
                    Select-Object -First 1
                if ($line) { $apiKey = ($line -split '=', 2)[1].Trim() }
            }
        }
        if (-not $apiKey) { return @() }

        $response = Invoke-RestMethod -Uri 'https://opencode.ai/zen/v1/usage' -Headers @{ Authorization = "Bearer $apiKey" } -Method Get -ErrorAction Stop
        return @(ConvertFrom-OcPlanUsage -Response $response)
    }
    catch {
        return @()
    }
}
