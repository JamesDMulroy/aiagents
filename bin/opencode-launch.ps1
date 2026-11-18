# OpenCode launcher helpers. Dot-source from your profile, or let bin\piece.ps1 load it.
#   opencode-pick                 menu: pick a model, then the OpenCode TUI starts on it
#   opencode-pick <alias|n> [dir] skip the menu
#   opencode-models               the configured model table
#   opencode-usage [-Json]        subscription usage (OpenCode Go plans only; needs OPENCODE_API_KEY)
# Give it any short name you like in your profile, e.g.  Set-Alias ocg opencode-pick
#
# Configuration (first found wins):
#   $env:AIAGENTS_OPENCODE_MODELS              path to a JSON file
#   %LOCALAPPDATA%\AIAgents\opencode-models.json
#   <toolkit>\examples\opencode-models.json    (shipped example)
# File shape: { "provider": "opencode-go", "denyProviders": ["opencode"],
#               "models": [ { "key": "1", "alias": "coder", "id": "<model id>", "use": "..." } ] }
# "provider" prefixes bare model ids; "denyProviders" are hidden from OpenCode so a run
# can never fall back to a pay-as-you-go provider. piece.ps1 refuses models whose id ends
# in -free or -contributor: such tiers may train on prompts.

function Get-OcConfig {
    $paths = @($env:AIAGENTS_OPENCODE_MODELS,
        $(if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'AIAgents\opencode-models.json' }),
        (Join-Path $PSScriptRoot '..\examples\opencode-models.json')) | Where-Object { $_ }
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) {
            try { $c = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } catch { throw "opencode: cannot parse $p ($($_.Exception.Message))" }
            $provider = if ($c.provider) { "$($c.provider)" } else { 'opencode-go' }
            $deny = @($c.denyProviders | Where-Object { $_ } | ForEach-Object { "$_" })
            $models = @($c.models | Where-Object { $_.id } | ForEach-Object {
                [pscustomobject]@{ Key = "$($_.key)"; Alias = "$($_.alias)".ToLower(); Id = "$($_.id)"; Use = "$($_.use)" } })
            return [pscustomobject]@{ Path = $p; Provider = $provider; Deny = $deny; Models = $models }
        }
    }
    return [pscustomobject]@{ Path = $null; Provider = 'opencode-go'; Deny = @('opencode'); Models = @() }
}

# Finds opencode.exe; $env:AIAGENTS_OPENCODE_DIR may name a folder that holds it.
# The API key is read only from the environment (OPENCODE_API_KEY). Keep it in your user
# environment or a secret manager, never in this folder.
function Initialize-OcEnvironment {
    if (-not (Get-Command opencode -ErrorAction SilentlyContinue) -and $env:AIAGENTS_OPENCODE_DIR) {
        if (Test-Path -LiteralPath (Join-Path $env:AIAGENTS_OPENCODE_DIR 'opencode.exe')) { $env:PATH = "$env:AIAGENTS_OPENCODE_DIR;$env:PATH" }
    }
    if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { throw 'opencode: opencode.exe not found (install OpenCode, or set AIAGENTS_OPENCODE_DIR).' }
}

function Resolve-OcModel {
    param([string]$Name)
    $cfg = Get-OcConfig
    if (-not $Name) {
        if ($cfg.Models) { $Name = $cfg.Models[0].Alias } else { throw 'opencode: no model given and no models configured.' }
    }
    $n = $Name.Trim().ToLower()
    $prefix = $cfg.Provider.ToLower() + '/'
    if ($n.StartsWith($prefix)) { $n = $n.Substring($prefix.Length) }
    foreach ($d in $cfg.Deny) { if ($n -like "$($d.ToLower())/*") { throw "opencode: '$Name' belongs to denied provider '$d'." } }
    $hit = $cfg.Models | Where-Object { $_.Key -eq $n -or $_.Alias -eq $n -or $_.Id.ToLower() -eq $n } | Select-Object -First 1
    if ($hit) { return "$($cfg.Provider)/$($hit.Id)" }
    if ($n -match '^[a-z0-9][a-z0-9.\-]{0,80}$') { return "$($cfg.Provider)/$n" }
    throw "opencode: unknown model '$Name' (opencode-models lists them)."
}

function opencode-models {
    $cfg = Get-OcConfig
    $src = if ($cfg.Path) { $cfg.Path } else { 'none configured' }
    Write-Host "`n  OpenCode models ($src)" -ForegroundColor Cyan
    foreach ($m in $cfg.Models) {
        Write-Host ('   [{0,2}] {1,-12}' -f $m.Key, $m.Alias) -ForegroundColor Green -NoNewline
        Write-Host (' {0,-24} {1}' -f $m.Id, $m.Use) -ForegroundColor DarkGray
    }
    Write-Host ''
}

# OpenCode Go plan usage: one pool for the whole plan; rolling 5h, weekly and monthly
# percent used, each with its reset time. Needs OPENCODE_API_KEY with usage-read scope.
function Get-OcPlanUsage {
    if (-not $env:OPENCODE_API_KEY) { throw 'opencode: OPENCODE_API_KEY is not set.' }
    $h = @{ Authorization = "Bearer $env:OPENCODE_API_KEY"; 'User-Agent' = 'aiagents-opencode-usage' }
    $r = Invoke-RestMethod -Uri 'https://opencode.ai/inference/go/v1/usage' -Headers $h -TimeoutSec 20
    foreach ($w in 'rolling', 'weekly', 'monthly') {
        $u = $r.usage.$w
        if (-not $u) { continue }
        [pscustomobject]@{ Window = $w; Percent = [int]$u.percent; Status = "$($u.status)"; ResetsAt = ([datetime]$u.resetsAt).ToLocalTime() }
    }
}

function opencode-usage {
    param([switch]$Json)
    $plan = @(Get-OcPlanUsage)
    if ($Json) { return ($plan | Select-Object Window, Percent, Status, @{ n = 'ResetsAt'; e = { $_.ResetsAt.ToString('o') } } | ConvertTo-Json -Compress) }
    Write-Host "`n  OpenCode plan usage (one pool for all models)" -ForegroundColor Cyan
    foreach ($p in $plan) {
        $col = if ($p.Status -ne 'ok' -or $p.Percent -ge 95) { 'Red' } elseif ($p.Percent -ge 75) { 'Yellow' } else { 'Green' }
        $name = @{ rolling = '5 hours'; weekly = 'weekly'; monthly = 'monthly' }[$p.Window]
        Write-Host ('   {0,-8} {1,3}%  {2,-12} resets {3:ddd MMM d h:mm tt}' -f $name, $p.Percent, $p.Status, $p.ResetsAt) -ForegroundColor $col
    }
    Write-Host ''
}

# The JSON OpenCode reads from OPENCODE_CONFIG_CONTENT: denied providers hidden, tool
# output kept small, early compaction. piece.ps1 adds a step cap.
function New-OcConfigContent {
    param([string]$Model, [int]$MaxSteps)
    $cfg = Get-OcConfig
    $c = [ordered]@{
        disabled_providers = @($cfg.Deny)
        tool_output        = @{ max_lines = 300; max_bytes = 16000 }
        compaction         = @{ auto = $true; buffer = '70%'; keep = @{ tokens = 12000 } }
    }
    if ($Model) { $c.model = $Model }
    if ($MaxSteps -gt 0) { $c.agents = @{ build = @{ steps = $MaxSteps } } }
    $c | ConvertTo-Json -Depth 5 -Compress
}

function opencode-pick {
    $rest = @($args)
    $model = $null
    $cfg = Get-OcConfig
    if ($rest.Count -gt 0) {
        # Only a menu key, a known alias/id or provider/<id> picks the model; anything
        # else (a folder, a flag) is passed through to opencode.
        $first = ([string]$rest[0]).Trim().ToLower()
        $known = $cfg.Models | Where-Object { $_.Key -eq $first -or $_.Alias -eq $first -or $_.Id.ToLower() -eq $first }
        if ($known -or $first -like "$($cfg.Provider.ToLower())/*") { $model = Resolve-OcModel $first; $rest = @($rest | Select-Object -Skip 1) }
    }
    if (-not $model) {
        opencode-models
        $pick = Read-Host '  Model (key or alias, Enter = first)'
        $model = Resolve-OcModel $pick
    }
    Initialize-OcEnvironment
    Write-Host "[opencode] $model" -ForegroundColor Cyan
    $saved = $env:OPENCODE_CONFIG_CONTENT
    $savedPwd = $env:PWD
    try {
        # opencode trusts $env:PWD over the process cwd: point it at the folder argument if
        # one was given, else at the current location.
        $folder = $rest | Where-Object { $_ -notmatch '^-' -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -First 1
        $env:PWD = if ($folder) { (Resolve-Path -LiteralPath $folder).ProviderPath } else { (Get-Location).ProviderPath }
        $env:OPENCODE_CONFIG_CONTENT = New-OcConfigContent -Model $model
        # --standalone: a private server per launch that exits with the TUI.
        & opencode --standalone @rest
    } finally {
        if ($null -eq $saved) { Remove-Item Env:\OPENCODE_CONFIG_CONTENT -ErrorAction SilentlyContinue } else { $env:OPENCODE_CONFIG_CONTENT = $saved }
        if ($null -eq $savedPwd) { Remove-Item Env:\PWD -ErrorAction SilentlyContinue } else { $env:PWD = $savedPwd }
    }
}
