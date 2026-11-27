# AIAgents

Run many AI coding agents of any brand as one team, from PowerShell on Windows.

AIAgents is a PowerShell 7 module plus a few small helpers. It lets you:

- **See every agent.** Claude Code, Codex, OpenCode, Gemini or any other CLI: which processes are running, which terminal tab started them, what they spawned, and which helpers were left behind when their agent exited.
- **Track quota.** One table of what each account and premium pool has left (Codex through its local app-server, Claude through its status-line payload, OpenCode Go through its usage API). A provider with no quota source is shown as "not reported", never guessed.
- **Route work to the cheapest capable model.** Accounts are plain data. You describe each CLI login once, and the routing guide in [docs/ROUTING.md](docs/ROUTING.md) shows how to choose a model by job type and fall back when a pool is used up.
- **Gate oversized work.** `bin/piece.ps1` hands one small, fully specified piece (at most 3 files, a short brief, a test command) to a worker AI. It enforces step, token and time caps, checks quota first, runs your check, flags edits outside the allowed files, and logs every piece.
- **Keep every worker slot busy.** `bin/queue.ps1` is a work queue: line up any number of pieces, start one loop per worker slot, and each slot takes the next piece the moment its current one ends. Passed pieces wait for your review; a rejected piece goes back in the queue with your note.
- **Clean up after agents.** Interactive shells own their children through a Windows Job Object, scheduled work runs in invisible, kernel-owned worker trees, and `aiagents reap` clears the toolkit's own strays. Nothing is ever killed by name.
- **Schedule follow-ups silently.** `aiagents timer` and `aiagents cron` run prompts or commands later, with no console window and no focus change.

It was built to run many agent sessions on one Windows machine, with orchestrating agents delegating work to cheaper workers, without losing track of what is running or burning a week's quota in an afternoon.

## Requirements

| Need | For |
| --- | --- |
| Windows 10 or 11 | Everything (process ownership uses Win32 Job Objects and CIM) |
| [PowerShell 7.2+](https://aka.ms/powershell) | The module (7.3+ recommended) |
| [Python 3](https://www.python.org/downloads/windows/) (python.org installer) | Optional: invisible scheduled workers, the Claude status-line adapter, the live-console injector, the gate shims |
| [Node.js 18+](https://nodejs.org/) | Optional: the footer viewer and the timestamp relay (`npm ci` installs `node-pty` and `@xterm/headless`) |
| [Windows Terminal](https://aka.ms/terminal) | Optional: the "AI PowerShell" profiles and footer pane |
| At least one AI CLI | `claude`, `codex`, `opencode`, or any other; unknown CLIs are still listed |

## Install

```powershell
git clone <this repository> $HOME\src\aiagents
cd $HOME\src\aiagents
npm ci            # optional: footer viewer and relay
```

Importing the module writes only its own state under `%LOCALAPPDATA%\AIAgents` (set `AIAGENTS_SILENT=1` to skip even that). Your profile, Terminal and Claude settings change only when you run `install.ps1`. Preview it first:

```powershell
.\install.ps1 -WhatIf
.\install.ps1 -NoProfileBlock -SkipStatusLine     # Windows Terminal profiles only
```

`install.ps1` backs up every file before editing it, only touches profiles and settings it created, leaves an existing Claude status line alone unless you pass `-ReplaceStatusLine`. `.\install.ps1 -Uninstall` removes only what it recorded.

## Experimental

The terminal host and relay are experimental, off by default, and not installed by `install.ps1`.

## Quick start (fresh machine, PowerShell 7)

```powershell
Import-Module $HOME\src\aiagents\AIAgents.psd1 -DisableNameChecking
aiagents capabilities          # every command, its flags and an example, as JSON
aiagents agents                # every running AI agent, grouped by tab
aiagents usage                 # quota per account and premium pool
tabname "api refactor"         # name this tab in the agent list
aiagents timer 30m -Command "Write-Output 'check the build'"   # silent one-shot job
aiagents jobs                  # scheduled jobs
aiagents reap                  # clear the toolkit's own strays
```

`Get-Help <command> -Full` and `aiagents capabilities` list every command and flag.

Without any configuration, the default logins in `~/.claude` and `~/.codex` are discovered automatically. Add an accounts file (below) when you have more than one login per CLI.

To load it in every shell, add the `Import-Module` line to your profile, or run `.\install.ps1` without `-NoProfileBlock`.

## Configuration

All configuration is data under `%LOCALAPPDATA%\AIAgents\` (or the paths named by environment variables). Nothing personal lives in the code.

### Accounts: `%LOCALAPPDATA%\AIAgents\accounts.json`

One entry per CLI login. Copy [examples/accounts.json](examples/accounts.json) and edit it. Override the path with `$env:AIAGENTS_ACCOUNTS`.

```json
{
  "accounts": [
    { "alias": "work",     "name": "Work",     "command": "claude", "configDir": "~\\.claude-work",
      "match": ["@example.com"], "workerModel": "sonnet", "fallback": "personal" },
    { "alias": "personal", "name": "Personal", "command": "codex",  "configDir": "~\\.codex-personal",
      "workerModel": "gpt-5-codex", "fallback": "opencode" }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `alias` | The short name you type. For codex accounts, `codex-<alias>` and `<alias>` launch Codex with that login. An alias never shadows an existing command. |
| `command` | The CLI executable (`claude`, `codex`, `gemini`, ...). Its name decides the provider. |
| `configDir` | That login's config folder (`%VARS%` and `~` are expanded). Omit it to use the CLI's default. |
| `envVar` | The variable that selects the folder (defaults: `CLAUDE_CONFIG_DIR`, `CODEX_HOME`). |
| `name`, `label`, `id` | How the usage table names the account. |
| `match` | Email fragments or status-line tags that identify a Claude account. |
| `pools` | Premium pools to keep visible as "not reported" when the provider omits them. |
| `args` | Extra arguments always passed to the CLI. |
| `workerModel` | The default model when `piece.ps1 -To <alias>` hands this account a piece. |
| `fallback` | What `piece.ps1` suggests when this account's quota is used up. |
| `unsafe` | `true` adds Codex's own `--dangerously-bypass-approvals-and-sandbox` to interactive launches. Default `false`; leave it off unless you understand the risk. |

### OpenCode models: `%LOCALAPPDATA%\AIAgents\opencode-models.json`

A table of model aliases for `opencode-pick` and `piece.ps1 -To opencode`. See [examples/opencode-models.json](examples/opencode-models.json). `denyProviders` hides pay-as-you-go providers so a run can never fall back to one. Plan usage needs `OPENCODE_API_KEY` in your environment. Never put the key in a file inside this folder.

### Environment variables

| Variable | Effect |
| --- | --- |
| `AIAGENTS_ACCOUNTS` | Path of the accounts file |
| `AIAGENTS_OPENCODE_MODELS` | Path of the OpenCode model table |
| `AIAGENTS_OPENCODE_DIR` | Folder that holds `opencode.exe`, if it is not on PATH |
| `AIAGENTS_PYTHONW` | Full path of `pythonw.exe` for invisible workers (otherwise the newest python.org install) |
| `AIAGENTS_PWSH` | Full path of `pwsh.exe` for background workers |
| `AIAGENTS_SILENT=1` | Import without registering a tab (for scripts and AI tool shells) |
| `AIAGENTS_NO_TIMESTAMPS=1` | Turn off the timestamp relay |
| `AIAGENTS_TRANSCRIPT=1` | Let the experimental terminal host keep on-disk transcripts (off by default; transcripts can capture secrets shown on screen) |

## The piece gate

```powershell
pwsh -NoProfile -File .\bin\piece.ps1 -To opencode -Model coder `
     -Dir C:\src\myrepo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" `
     -BriefFile C:\src\myrepo\.tmp\slug-brief.md
```

`-To` is `opencode` or an account alias. `-Effort minimal|low|medium|high|xhigh` sets a Codex worker's reasoning effort. Exit codes: 0 passed, 1 check failed (or the worker changed none of `-Files`: result `no-change`), 2 refused (too big, no quota, bad input), 3 stopped at a cap (split the piece), 4 worker error. Continue a failing piece with `-Session <id>`.

To stop agents from bypassing the gate, two optional guards are included:

- `bin/piece_guard.py`: a PreToolUse hook for Claude Code or Codex that blocks direct `codex exec`, `claude -p` and `opencode run`, and subagent briefs without a `Files:` and a `Done when:` line.
- `shims/`: put this folder first on PATH and a headless CLI run started by an AI (but not by you in a terminal) is refused unless it came through the gate.

Both are guard rails for cooperative agents, not a security boundary.

## The work queue

A slot should never wait for the orchestrator to hand it the next piece. Line the pieces up first, then start one loop per slot:

```powershell
$q = 'C:\src\myrepo\.tmp\queue'
pwsh -NoProfile -File .\bin\queue.ps1 add -Queue $q -Id slug-1 -To opencode -Model coder `
     -Dir C:\src\myrepo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" `
     -BriefFile C:\src\myrepo\.tmp\slug-brief.md -Lock myrepo -Escalate opencode:coder-large
pwsh -NoProfile -File .\bin\queue.ps1 import -Queue $q -From pieces.jsonl   # one JSON object per line, same field names

pwsh -NoProfile -File .\bin\queue.ps1 work -Queue $q -Slot a -Wait          # one of these per slot
pwsh -NoProfile -File .\bin\queue.ps1 status -Queue $q
pwsh -NoProfile -File .\bin\queue.ps1 events -Queue $q -Follow              # one JSON line per start, pass, fail
pwsh -NoProfile -File .\bin\queue.ps1 review -Queue $q
pwsh -NoProfile -File .\bin\queue.ps1 accept -Queue $q -Id slug-1
pwsh -NoProfile -File .\bin\queue.ps1 reject -Queue $q -Id slug-1 -Note "passes, but empty input is wrong"
```

- A slot takes the next piece only when its current one has ended. The number of slots is whatever you start, on any machine that can reach the queue folder.
- A piece goes through the gate (`-To`, `-Dir`, `-Files`, `-Check`, `-BriefFile`), or is a plain command (`-Run`, exit 0 = pass).
- `-After a,b` waits for other pieces. `-Lock name` keeps two pieces off the same working tree. `-Tag name` limits a piece to slots started with `-Tags name`. `-Priority` (lower first) orders the rest.
- A failed check is retried, on the next `-Escalate` step if there is one, up to `-MaxAttempts`; then the piece is `failed`. A stop at a cap fails at once: split the piece. A piece the gate refuses for quota moves to the next step or is `held` until you `release` it.
- `-OnPass` runs a command after a pass, for example a commit. If it fails, the attempt fails.
- A pass is not the end: the piece waits in `done` until you `accept` it. `reject -Note` puts it back in the queue and adds your note to the brief of the next attempt.
- The queue folder holds commands that the slots run. Keep it writable only by you, as you would a scripts folder.
- `status` says `QUEUE EMPTY`, `NOTHING READY` or `IDLE SLOT` when a slot has nothing it can take, and why each waiting piece waits. `stop -Slot a` ends a loop after its current piece; nothing is killed.

## Scheduled work

```powershell
aiagents timer 1h -Claude "Summarise yesterday's failing tests in notes.md"
aiagents cron "0 9 * * 1-5" -Codex "Run the test suite and report" -name morning-tests
aiagents jobs ; aiagents log <id> ; aiagents remove <id>
```

Jobs run in a hidden PowerShell under a kernel-owned job tree; their output is under `%LOCALAPPDATA%\AIAgents\workers`. Headless Claude and Codex jobs keep their normal permission prompts and sandbox, which usually means they can only read. Add `-unsafe` to a job only when it must edit files without approval. The scheduler refuses to run jobs from an elevated shell, and only runs job files owned by you.

`-full` runs the job in a visible Terminal tab instead.

A job can also deliver a follow-up into a live Codex console you own (`-pid <codex PID> -submit auto -sessionid <uuid> -codexhome <path>`). The target is pinned by PID and creation time and checked again just before writing. Verify the target before scheduling.

## Windows Terminal app ("AI PowerShell")

`install.ps1` adds "AI PowerShell" and "AI PowerShell (Admin)" Terminal profiles. Each tab gets a compact footer pane showing agents and quota. The Admin profile uses Windows `sudo` inline. Note that an elevated tab runs this toolkit's scripts from your user-writable install folder; install it somewhere only you can write to if you use the Admin profile.

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser
Invoke-Pester .\tests                  # Pester 5
node --test tests\*.test.cjs           # after npm ci
```

Integration tests (`tests\*.integration.*`) start real hidden processes and need Python, Node or Codex installed. They clean up after themselves.

## Troubleshooting

- **pwsh not found:** set `AIAGENTS_PWSH` to the full path of `pwsh.exe`.
- **pythonw not found:** install Python from python.org or set `AIAGENTS_PYTHONW` to the full path of `pythonw.exe`.
- **No AI PowerShell profile in Terminal:** pass `-TerminalSettingsPath` to `install.ps1` with the path to your Terminal settings file.
- **Scheduled job did not run:** check `%LOCALAPPDATA%\AIAgents\scheduler.log` and `jobs\logs`. Jobs never run from an elevated shell.
- **State location and reset:** state lives under `%LOCALAPPDATA%\AIAgents`; use `aiagents clean` to clear state and `install.ps1 -Uninstall` to remove installation changes.


## Aliases

| Alias | Command and purpose |
| --- | --- |
| `agents` | `Show-AiAgent`: list running agents. |
| `agentsw` | `Watch-AiAgent`: watch running agents. |
| `tabname` | `Set-AiTabName`: name the current tab. |
| `aitab` | `Start-AiTab`: open an AI tab. |
| `aipanel` | `Start-AiPanelHere`: open an AI panel here. |
| `panels` | `Start-AiPanelEverywhere`: open panels in all tabs. |
| `usage` | `Show-AiUsage`: show account quota. |
| `aitimer` | `New-AiTimer`: schedule a one-shot task. |
| `aicron` | `New-AiCron`: schedule recurring work. |
| `jobs` | `Show-AiJob`: list scheduled jobs. |
| `scheduler` | `Show-AiJob`: list scheduled jobs. |
| `aiagents` | `Invoke-AIAgents`: access module commands. |
| `aipwsh` | `Start-AiShell`: start AI PowerShell. |
| `watch` | `Watch-AiCommand`: watch a command. |
| `top` | `Show-AiTop`: show top agent activity. |
| `tabs` | `Show-AiTab`: show terminal tabs. |
| `remind` | `Add-AiReminder`: schedule a reminder. |
| `notes` | `Get-AiNote`: get notes. |

These short names can clash with other modules; the full command names always work.
## Documentation

- [docs/ROUTING.md](docs/ROUTING.md): choosing a model and worker per job, quota-aware fallback, briefing workers
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): source map and process-ownership invariants
- [SECURITY.md](SECURITY.md): reporting vulnerabilities and the trust model
- [CONTRIBUTING.md](CONTRIBUTING.md)

## License

MIT. See [LICENSE](LICENSE).
