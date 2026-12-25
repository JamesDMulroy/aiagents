# Using a prepaid API credit without touching the subscription login

Some plans add a monthly API credit to a Console organisation. Only API calls made with a Console key from that
organisation spend it. `bin\cc-credit.ps1` runs such calls in a way that cannot disturb a subscription sign-in.

## Setting
Put the key in a file of your own as `ANTHROPIC_API_KEY=...` and point the setting `claudeCreditKeyFile` at it
(see `docs/SETTINGS.md`). Never print the key.

## The isolated way
Mixing an API key and the subscription login in one configuration breaks the login. So:
1. The key goes into one child process only: never the user or machine environment, a profile or the normal
   Claude settings file.
2. That process gets its own empty `CLAUDE_CONFIG_DIR` (`%USERPROFILE%\.claude-credit`).
3. In that process `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL` and the Bedrock and
   Vertex switches are cleared, so the key is the only credential.
4. On a server do the same: an env file (mode 600) loaded only by that unit, plus its own `CLAUDE_CONFIG_DIR`.

`bin\cc-credit.ps1` does steps 1 to 3:

    pwsh -NoProfile -File bin\cc-credit.ps1 -Check

Free: lists models, prints whether the key is valid and the organisation id.

    pwsh -NoProfile -File bin\cc-credit.ps1 -Ping

One 5-token call: says whether the balance is usable.

    pwsh -NoProfile -File bin\cc-credit.ps1 -Prompt "..." -Model <model id>

One headless call billed to the credit.

## Notes
- Probes spend credit too: use `-Check` first and `-Ping` at most once per check.
- Keep auto-reload off in the Console if you do not want paid overage.
