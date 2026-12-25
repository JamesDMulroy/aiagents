# cc-api: run Claude Code billed to the Anthropic org's API credits instead of the subscription (owner 2026-11-22: "once it maxes that we use the credits to continue").
# Usage: cc-api --resume <session-id>   (same conversation, API billing). The token is fetched fresh every hour by apiKeyHelper.
Remove-Item Env:CLAUDE_CODE_OAUTH_TOKEN, Env:ANTHROPIC_API_KEY, Env:ANTHROPIC_AUTH_TOKEN -ErrorAction SilentlyContinue
$env:CLAUDE_CODE_API_KEY_HELPER_TTL_MS = '3600000'
$settingsFile = Join-Path $env:LOCALAPPDATA 'AIAgents\cc-api-settings.json'
New-Item -ItemType Directory -Force (Split-Path -Parent $settingsFile) | Out-Null
@{ apiKeyHelper = "pwsh -NoProfile -File `"$PSScriptRoot\cc-api-token.ps1`"" } | ConvertTo-Json | Set-Content -LiteralPath $settingsFile -Encoding utf8
& claude --settings $settingsFile @args
