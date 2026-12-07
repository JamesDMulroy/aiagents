# OpenCode Go launcher
# Dot-sourced by the PowerShell profile; oc-run.ps1 wraps it for AIs without the profile.
#   oc                     menu: pick a model, then the OpenCode TUI starts on it
#   oc <alias|n> [dir]     skip the menu (oc kimi, oc 2, oc glm <project folder>)
#   oc-run -Model kimi -Prompt "..." [-Dir path] [-Session id] [-Json]
#                          headless agent run for orchestrators (auto-approve, archived)
#   oc-models              the table below, with each model's Go Plus monthly allowance
#   oc-usage               local token/cost stats + the console usage link
# Only opencode-go/* models are allowed: they come out of the subscription. The
# opencode/* (Zen) models are pay-as-you-go and are refused here.
# Limits: https://opencode.ai/docs/console/go/#usage-limits
# Live usage: https://opencode.ai/console/go

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')

$script:OcModels = @(
    [pscustomobject]@{ Key='1';  Alias='kimi';      Id='kimi-k2.7-code';    Limit=180; Use='Default coder: functions, fixes, tests (fast, big allowance)' }
    [pscustomobject]@{ Key='2';  Alias='glm';       Id='glm-5.3';           Limit=180; Use='Coder, second default; good at parsing/string code' }
    [pscustomobject]@{ Key='3';  Alias='minimax';   Id='minimax-m3';        Limit=180; Use='Coder, third default; multi-step agent work' }
    [pscustomobject]@{ Key='4';  Alias='qwen';      Id='qwen3.7-plus';      Limit=180; Use='Coder/general, big allowance' }
    [pscustomobject]@{ Key='5';  Alias='glm-flash'; Id='glm-5.3-flash';     Limit=180; Use='Fast + cheap: boilerplate, docs, quick answers' }
    [pscustomobject]@{ Key='6';  Alias='hy4';       Id='hy4';               Limit=240; Use='Largest allowance; bulk work' }
    [pscustomobject]@{ Key='7';  Alias='longcat';   Id='longcat-2.0';       Limit=240; Use='Largest allowance; bulk work' }
    [pscustomobject]@{ Key='8';  Alias='kimi-pro';  Id='kimi-k3.1-pro';     Limit=60;  Use='Strongest open model here: hard logic, design' }
    [pscustomobject]@{ Key='9';  Alias='glm53';     Id='glm-5.3';           Limit=120; Use='Strong reasoning coder' }
    [pscustomobject]@{ Key='10'; Alias='qwen-max';  Id='qwen3.8-max';       Limit=60;  Use='Strong reasoning' }
    [pscustomobject]@{ Key='11'; Alias='gemini';    Id='gemini-4-argon';    Limit=120; Use='Gemini: long context, review' }
    [pscustomobject]@{ Key='12'; Alias='grok';      Id='grok-4.7';          Limit=60;  Use='Grok: second opinion' }
    [pscustomobject]@{ Key='13'; Alias='luna';      Id='gpt-6-luna';        Limit=60;  Use='GPT-6 Luna (same as Codex cf/cj luna)' }
    [pscustomobject]@{ Key='14'; Alias='haiku';     Id='claude-haiku-5-5';  Limit=60;  Use='Claude Haiku 5.5: cheap validator' }
    [pscustomobject]@{ Key='15'; Alias='mimo';      Id='mimo-v2.6-pro';     Limit=60;  Use='MiMo Pro' }
)

# Same command on every PC: find opencode.exe even when it is not on PATH (~\tools\opencode
# or the folders in the opencodeExtraDirs setting), and take the API key from the file in
# the opencodeKeyFile setting when the caller has none set. Both only for the current process.
function Initialize-OcEnvironment {
    if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) {
        $extraDirs = @(Get-AiSetting -Name 'opencodeExtraDirs' -Default @()) | Where-Object { $_ }
        foreach ($d in @((Join-Path $env:USERPROFILE 'tools\opencode')) + @($extraDirs)) {
            if (Test-Path -LiteralPath (Join-Path $d 'opencode.exe')) { $env:PATH = "$d;$env:PATH"; break }
        }
    }
    if (-not $env:OPENCODE_API_KEY) {
        $keyFile = Get-AiSetting -Name 'opencodeKeyFile' -Default ''
        if ($keyFile -and (Test-Path -LiteralPath $keyFile)) {
            $line = Get-Content -LiteralPath $keyFile | Where-Object { $_ -match '^\s*OPENCODE_API_KEY\s*=' } | Select-Object -First 1
            if ($line) { $env:OPENCODE_API_KEY = ($line -split '=', 2)[1].Trim() }
        }
    }
    if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { throw 'oc: opencode.exe not found (npm i -g @opencode/cli, or put it in ~\tools\opencode).' }
}

function Resolve-OcModel {
    param([string]$Name)
    if (-not $Name) { return $null }
    $n = $Name.Trim().ToLower() -replace '^opencode-go/', ''
    if ($n -like 'opencode/*') { throw "oc: '$Name' is a pay-as-you-go Zen model; use an opencode-go model (oc-models)." }
    $hit = $script:OcModels | Where-Object { $_.Key -eq $n -or $_.Alias -eq $n -or $_.Id -eq $n } | Select-Object -First 1
    if ($hit) { return "opencode-go/$($hit.Id)" }
    if ($n -match '^[a-z0-9][a-z0-9.\-]+$') { return "opencode-go/$n" }   # any other Go model id
    throw "oc: unknown model '$Name' (oc-models lists them)."
}

function oc-models {
    Write-Host "`n  OpenCode Go Plus models ($ = what the ONE shared pool buys on that model alone; 20%/5h, 50%/week caps; oc-usage)" -ForegroundColor Cyan
    foreach ($m in $script:OcModels) {
        Write-Host ('   [{0,2}] {1,-10}' -f $m.Key, $m.Alias) -ForegroundColor Green -NoNewline
        Write-Host (' {0,-18} ${1,-4} {2}' -f $m.Id, $m.Limit, $m.Use) -ForegroundColor DarkGray
    }
    Write-Host "   Limits: https://opencode.ai/docs/console/go/#usage-limits   Usage: https://opencode.ai/console/go" -ForegroundColor DarkGray
    Write-Host "   Not usable (privacy region = EU+US): deepseek-*. Never for client code: *-contributor, *-free (they train on prompts).`n" -ForegroundColor DarkGray
}

# The Go plan's live allowance. One pool for the whole plan (every model returns the
# same numbers): rolling 5h, weekly and monthly percent used, each with its reset time.
# Needs a key with the Usage=Read scope (set OPENCODE_API_KEY or the opencodeKeyFile setting).
function Get-OcPlanUsage {
    Initialize-OcEnvironment
    if (-not $env:OPENCODE_API_KEY) { throw 'oc: OPENCODE_API_KEY not set (set the OPENCODE_API_KEY environment variable or the opencodeKeyFile setting).' }
    $h = @{ Authorization = "Bearer $env:OPENCODE_API_KEY"; 'User-Agent' = (Get-AiSetting -Name 'opencodeUserAgent' -Default 'aiagents-oc-usage') }
    $r = Invoke-RestMethod -Uri 'https://opencode.ai/inference/go/v1/usage' -Headers $h -TimeoutSec 20
    foreach ($w in 'rolling', 'weekly', 'monthly') {
        $u = $r.usage.$w
        [pscustomobject]@{ Window = $w; Percent = [int]$u.percent; Status = $u.status; ResetsAt = ([datetime]$u.resetsAt).ToLocalTime() }
    }
}

function oc-usage {
    param([switch]$Json, [switch]$Tokens)
    $plan = @(Get-OcPlanUsage)
    if ($Json) { return ($plan | Select-Object Window, Percent, Status, @{ n = 'ResetsAt'; e = { $_.ResetsAt.ToString('o') } } | ConvertTo-Json -Compress) }
    Write-Host "`n  OpenCode Go plan usage (one pool for all models)" -ForegroundColor Cyan
    foreach ($p in $plan) {
        $col = if ($p.Status -ne 'ok' -or $p.Percent -ge 95) { 'Red' } elseif ($p.Percent -ge 75) { 'Yellow' } else { 'Green' }
        $name = @{ rolling = '5 hours'; weekly = 'weekly'; monthly = 'monthly' }[$p.Window]
        Write-Host ('   {0,-8} {1,3}%  {2,-12} resets {3:ddd MMM d h:mm tt}' -f $name, $p.Percent, $p.Status, $p.ResetsAt) -ForegroundColor $col
    }
    Write-Host "   Console: https://opencode.ai/console/go   Limits: https://opencode.ai/docs/console/go/#usage-limits`n" -ForegroundColor DarkGray
    # -Tokens: also the local per-model token counts (this PC only).
    if ($Tokens) { opencode stats --standalone --days 7 --models --cost }   # standalone: no service daemon left behind
}

function oc {
    $rest = @($args)
    $model = $null
    if ($rest.Count -gt 0) {
        # Only a menu key, a known alias/id or an explicit opencode-go/<id> picks the model;
        # anything else (a folder, a flag) is passed through to opencode.
        $first = ([string]$rest[0]).Trim().ToLower()
        $known = $script:OcModels | Where-Object { $_.Key -eq $first -or $_.Alias -eq $first -or $_.Id -eq $first }
        if ($known -or $first -like 'opencode-go/*') {
            $model = Resolve-OcModel $first
            $rest = @($rest | Select-Object -Skip 1)
        }
    }
    if (-not $model) {
        oc-models
        $pick = Read-Host '  Model [1-15 or alias, Enter = kimi]'
        if (-not $pick) { $pick = 'kimi' }
        $model = Resolve-OcModel $pick
    }
    Initialize-OcEnvironment
    Write-Host "[oc] $model" -ForegroundColor Cyan
    $saved = $env:OPENCODE_CONFIG_CONTENT
    $savedPwd = $env:PWD
    try {
        # opencode trusts $env:PWD over the process cwd: point it at the folder argument if
        # one was given (oc glm C:\repo), else at the current location.
        $folder = $rest | Where-Object { $_ -notmatch '^-' -and (Test-Path -LiteralPath $_ -PathType Container) } | Select-Object -First 1
        $env:PWD = if ($folder) { (Resolve-Path -LiteralPath $folder).ProviderPath } else { (Get-Location).ProviderPath }
        # disabled_providers: hide the pay-as-you-go Zen provider ("opencode") so the TUI
        # can never fall back to, or be switched onto, a billed model.
        # tool_output/compaction: keep tool results small and summarize early, since every
        # step re-reads the whole context (same settings as piece.ps1, minus the step cap).
        $env:OPENCODE_CONFIG_CONTENT = (@{ model = $model; disabled_providers = @('opencode')
            tool_output = @{ max_lines = 300; max_bytes = 16000 }
            compaction  = @{ auto = $true; buffer = '70%'; keep = @{ tokens = 12000 } } } | ConvertTo-Json -Depth 4 -Compress)
        # --standalone: a private server per launch, so the chosen model applies and
        # parallel oc tabs never share state. It exits with the TUI.
         $tabStatus = $null
         try {
             if (-not [Console]::IsOutputRedirected -and $env:AIAGENTS_TAB_STATUS -cne '0') {
                 if (-not (Get-Command Start-AiTabStatus -ErrorAction SilentlyContinue)) {
                     . (Join-Path $PSScriptRoot '..\src\tab-status.ps1')
                 }
                 try {
                     $tabStatus = Start-AiTabStatus -Brand opencode -ConfigDir (Join-Path $env:USERPROFILE '.local\share\opencode') -Cwd (Get-Location).ProviderPath
                 } catch { }
             }
             & opencode --standalone @rest
         } finally {
             if ($tabStatus) { Stop-AiTabStatus $tabStatus }
         }
    } finally {
        if ($null -eq $saved) { Remove-Item Env:\OPENCODE_CONFIG_CONTENT -ErrorAction SilentlyContinue }
        else { $env:OPENCODE_CONFIG_CONTENT = $saved }
        if ($null -eq $savedPwd) { Remove-Item Env:\PWD -ErrorAction SilentlyContinue } else { $env:PWD = $savedPwd }
    }
}

function oc-run {
    param(
        [Parameter(Mandatory)][string]$Model,
        [Parameter(Mandatory)][string]$Prompt,
        [string]$Dir,
        [string]$Session,
        [string]$Title,
        [switch]$Json
    )
    $m = Resolve-OcModel $Model
    Initialize-OcEnvironment
    # --standalone: a private server that exits with the run, so headless calls never
    # leave the shared `opencode serve --service` daemon behind (~5 s slower start).
    $a = @('run', '--standalone', '--archived', '--auto', '-m', $m)
    if ($Session) { $a += @('--session', $Session) }
    if ($Title)   { $a += @('--title', $Title) }
    if ($Json)    { $a += @('--format', 'json') }
    $a += $Prompt
    $saved = $env:OPENCODE_CONFIG_CONTENT
    # opencode takes its project directory from $env:PWD when that is set (Git Bash and
    # Codex shells set it), not from the process cwd. Pin both, or the worker writes into
    # the caller's directory instead of -Dir.
    $savedCwd = [Environment]::CurrentDirectory
    $savedPwd = $env:PWD
    $full = if ($Dir) { (Resolve-Path -LiteralPath $Dir -ErrorAction Stop).ProviderPath } else { (Get-Location).ProviderPath }
    Push-Location -LiteralPath $full
    [Environment]::CurrentDirectory = $full
    $env:PWD = $full
    try {
        $env:OPENCODE_CONFIG_CONTENT = (@{ disabled_providers = @('opencode') } | ConvertTo-Json -Compress)
        $null | & opencode @a; $code = $LASTEXITCODE
    } finally {
        Pop-Location
        [Environment]::CurrentDirectory = $savedCwd
        if ($null -eq $savedPwd) { Remove-Item Env:\PWD -ErrorAction SilentlyContinue } else { $env:PWD = $savedPwd }
        if ($null -eq $saved) { Remove-Item Env:\OPENCODE_CONFIG_CONTENT -ErrorAction SilentlyContinue }
        else { $env:OPENCODE_CONFIG_CONTENT = $saved }
    }
    $global:LASTEXITCODE = $code
}
