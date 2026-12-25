# cc-api-token: prints a fresh Anthropic API access token from the ant sign-in. Used only as Claude Code's apiKeyHelper; never log its output.
$c = & (Join-Path (Split-Path -Parent $PSScriptRoot) 'toolsntnt.exe') auth print-credentials --format json | ConvertFrom-Json
[Console]::Out.Write($c.access_token)
