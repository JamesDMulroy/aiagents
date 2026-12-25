# cc-credit: one headless Claude call billed to the monthly "API credit (Ultra)".
# The key and a separate empty CLAUDE_CONFIG_DIR are set ONLY in this process; the subscription login
# (~/.claude, CLAUDE_CODE_OAUTH_TOKEN, user/machine env) is never read or changed. Procedure: ..\docs\API-CREDIT.md
# Run it as its own process:  pwsh -NoProfile -File <install dir>\bin\cc-credit.ps1 -Prompt "..."
#   -Check  free probe (GET /v1/models): key valid + organisation id, spends nothing
#   -Ping   one tiny Messages API call (max 5 tokens) to see whether the balance is usable
param(
    [string]$Prompt,
    [string]$Model = 'claude-haiku-4-5',
    [switch]$Check,
    [switch]$Ping,
    [string]$KeyFile = '',
    [string]$ConfigDir = (Join-Path $env:USERPROFILE '.claude-credit')
)
$ErrorActionPreference = 'Stop'
if (-not $KeyFile) {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')
    $KeyFile = Get-AiSetting -Name 'claudeCreditKeyFile'
}
if (-not $KeyFile) { [Console]::Error.WriteLine('claudeCreditKeyFile is not set; see docs/SETTINGS.md'); exit 2 }
if (-not (Test-Path $KeyFile)) { throw "key file missing: $KeyFile" }
$key = ((Get-Content $KeyFile | Where-Object { $_ -match '^ANTHROPIC_API_KEY=' } | Select-Object -First 1) -replace '^ANTHROPIC_API_KEY=', '').Trim()
if (-not $key) { throw "no ANTHROPIC_API_KEY= line in $KeyFile" }
$h = @{ 'x-api-key' = $key; 'anthropic-version' = '2023-06-01' }

if ($Check) {
    $r = Invoke-WebRequest -Uri 'https://api.anthropic.com/v1/models?limit=1' -Headers $h -UseBasicParsing
    "key ok: HTTP $($r.StatusCode), organisation $($r.Headers['anthropic-organization-id'])"
    return
}
if ($Ping) {
    $b = @{ model = $Model; max_tokens = 5; messages = @(@{ role = 'user'; content = 'Say ok' }) } | ConvertTo-Json -Depth 4 -Compress
    try {
        $r = Invoke-WebRequest -Uri 'https://api.anthropic.com/v1/messages' -Method Post -Headers $h -ContentType 'application/json' -Body $b -UseBasicParsing
        "credit usable: HTTP $($r.StatusCode), organisation $($r.Headers['anthropic-organization-id'])"
    } catch {
        $m = try { ($_.ErrorDetails.Message | ConvertFrom-Json).error.message } catch { $_.Exception.Message }
        "credit NOT usable: $m"; exit 2
    }
    return
}
if (-not $Prompt) { throw 'give -Prompt, -Check or -Ping' }

# Isolated Claude Code config: its own folder, never ~/.claude, must hold no subscription credentials.
if ((Resolve-Path -LiteralPath (Split-Path $ConfigDir -Parent)).Path -eq $env:USERPROFILE -and (Split-Path $ConfigDir -Leaf) -eq '.claude') { throw 'ConfigDir must not be ~/.claude' }
New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null
if (Test-Path (Join-Path $ConfigDir '.credentials.json')) { throw "$ConfigDir holds a subscription login (.credentials.json); refusing to mix logins" }

$names = 'ANTHROPIC_API_KEY', 'CLAUDE_CONFIG_DIR', 'CLAUDE_CODE_OAUTH_TOKEN', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX'
$saved = @{}; foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
try {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
    [Environment]::SetEnvironmentVariable('ANTHROPIC_API_KEY', $key, 'Process')
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $ConfigDir, 'Process')
    & claude -p $Prompt --model $Model --output-format text
    exit $LASTEXITCODE
} finally {
    # Restore in case the script was dot-sourced; process scope only, never User/Machine.
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
}
