# Contributing

Thanks for helping. Issues and pull requests are welcome.

## Before you change anything

Read [README.md](README.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). The invariants there matter more than any feature:

- **Silent.** Nothing the toolkit launches may show a window or take focus. Use `CREATE_NO_WINDOW`, `-WindowStyle Hidden`, or the hidden worker in `src/hidden.ps1`. Do not fix a flashing window by hiding it after it appears.
- **Ownership before cleanup.** Never stop a process by name, pattern, age or missing parent alone. Check exact PID, creation time and owner, and prefer kernel ownership (Job Objects).
- **Data, not code.** Never build PowerShell source from data. Pass values as arguments or closures. If you must build a command string, use `_ai-sq` (single-quote escaping via `CodeGeneration`).
- **Provider-neutral.** Rendering and process tracking never depend on an AI brand. Provider-specific code belongs in data adapters (`src/usage.ps1`, `statusline/`).
- **Nothing personal in code.** Accounts, aliases, paths and model lists come from configuration files or environment variables.
- **Public interface.** `AIAgents.psd1` has explicit exports. Update it when you add a public function.

## Development

```powershell
npm ci
Invoke-Pester .\tests
node --test tests\*.test.cjs
```

Tests use scratch state (`LOCALAPPDATA` is redirected) and must never open UI, start the real scheduler, or stop a process they did not start. Add a test with every fix.

## Pull requests

- Keep each change small and focused, with a test.
- Describe what you verified automatically and what still needs a live check (for example, behaviour inside a real Windows Terminal tab).
- By contributing you agree your work is licensed under the MIT license in [LICENSE](LICENSE).
