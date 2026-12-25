# Settings

This page explains how the toolkit reads local settings. Nothing here is private: every path, address, and name below is a placeholder such as `<your key file>`.

## The local file

Settings live in one JSON file: `%LOCALAPPDATA%\AIAgents\config.json`.

- To use a different file, set the environment variable `AIAGENTS_CONFIG` to its path.
- To start, copy `config/config.example.json` to that place and edit the values.
- A key that is present is used exactly as written, an empty string included. Delete any line you do not want to set.
- `claudeExe` and `claudeAltConfigDir` fall back to built-in defaults only when the key is absent.
- A missing or unreadable file counts as an empty file.

## Environment override

Every key can also be set by an environment variable. The name is `AIAGENTS_` plus the key in UPPER_SNAKE: an underscore goes before each capital letter, then everything is upper case.

- `claudeAltConfigDir` becomes `AIAGENTS_CLAUDE_ALT_CONFIG_DIR`.
- `usageRefreshSec` becomes `AIAGENTS_USAGE_REFRESH_SEC`.
- A value that starts with `{` or `[` is read as JSON, so lists and objects work too.

## Lookup order

1. The environment variable.
2. The key in the local file.
3. The default the script passes in.

The first one found wins. An environment variable that is set to an empty string still wins over the file.

## Reading a setting in code

- PowerShell: `Get-AiSetting -Name key -Default value`, from `src/settings.ps1`.
- Python: `get_setting(name, default)`, from `bin/aia_settings.py`.

Both follow the same lookup order and the same environment naming, so one change to the file or the environment reaches every script.

## Two older files that stay separate

These were here before the single settings file and are not part of it:

- `accounts.json` (in the same AIAgents folder) lists the AI accounts. See `src/accounts.ps1`.
- `routing.json` (same folder) is your own copy of the routing table and wins over the shipped one. The shipped table is `config/routing.default.json`.

## Keys

Defaults are the neutral values in `config/config.example.json`. An empty string, empty list, or empty object means "nothing chosen". Where the last column says no script reads a key, it is still a documented place to keep that value; see `docs/AI-ROUTING.md`.

| Key | What it controls | Default | Read by |
| --- | --- | --- | --- |
| `usageRefreshSec` | Seconds between usage refreshes | `120` | `src/scheduler.ps1` |
| `keepaliveSec` | Seconds between scheduler keep-alive runs | `600` | `src/scheduler.ps1` |
| `minFreeMB` | Free physical memory (MB) below which a scheduled job is skipped until the next tick | `0` | `src/scheduler.ps1` |
| `panelSize` | Share of the window used by the side panel | `0.2` | `src/tab.ps1` |
| `claudeAltKeyFile` | File that holds the key for the second Claude account | `""` (`<your key file>`) | `bin/claude-alt-only.ps1` |
| `claudeAltConfigDir` | Config folder used for the second Claude account | `""` (`<your config folder>`) | `bin/claude-alt-only.ps1` |
| `claudeAltAddDirs` | Extra folders the second Claude account may open | `[]` | `bin/claude-alt-only.ps1` |
| `claudeExe` | Path of the Claude program | `""` (`<your claude program>`) | `bin/claude-alt-only.ps1` |
| `claudeAccountLabels` | Display names for Claude accounts | `{}` | `src/usage.ps1` |
| `pieceProviders` | Provider chosen for each piece worker name | `{}` | `bin/piece.ps1` |
| `opencodeKeyFile` | File that holds the opencode key | `""` (`<your key file>`) | `bin/opencode-launch.ps1` |
| `opencodeExtraDirs` | Extra folders opencode may open | `[]` | `bin/opencode-launch.ps1` |
| `opencodeUserAgent` | User-agent text sent by opencode usage calls | `aiagents-oc-usage` | `bin/opencode-launch.ps1` |
| `workspaceRoot` | Folder that holds your repositories | `""` (`<your workspace folder>`) | `tools/repo_home_audit.py` |
| `codexExe` | Path of the Codex program; if empty, `codex` on PATH is used | `""` (`<your codex program>`) | `tests/hooks-engine.integration.py` |
| `jimmyDispatcher` | Path of the free-model dispatcher script | `""` | No script reads it; see `docs/AI-ROUTING.md` |
| `jimmyKeyFile` | File that holds the key for the free-model service | `""` (`<your key file>`) | No script reads it; see `docs/AI-ROUTING.md` |
| `gitHost` | URL of the shared Git host | `""` (`<your git host>`) | No script reads it; see `docs/AI-ROUTING.md` |
| `gitHelper` | Path of the push and clone helper script | `""` | No script reads it; see `docs/AI-ROUTING.md` |
| `gitCredentialsFile` | File that holds Git credentials (never print it) | `""` (`<your credentials file>`) | `bin/sf-git.py`, `bin/leadpc-runner-keepalive.ps1` |
| `gitProxyCommand` | Command SSH uses to reach the host, if it needs one | `""` | No script reads it; see `docs/AI-ROUTING.md` |
| `buildWorkers` | Build workers (runners) available for CI | `[]` | No script reads it; see `docs/AI-ROUTING.md` |
| `remoteHost` | Address of a second PC used as a remote worker | `""` (`<your remote host>`) | No script reads it; see `docs/AI-ROUTING.md` |
| `remoteHostLink` | Link used to reach that second PC | `""` (`<your remote link>`) | `bin/remote-tunnel-keepalive.ps1` |
| `claudeCreditKeyFile` | File holding the API credit key (never print it) | `""` (`<your key file>`) | `bin/cc-credit.ps1` |
| `tunnelServer` | SSH alias of the server the keepalive scripts connect to | `""` (`<your server alias>`) | `bin/remote-tunnel-keepalive.ps1`, `bin/leadpc-runner-keepalive.ps1` |
| `runnerSpoolDir` | Server directory that holds runner jobs | `""` (`<your runner spool directory>`) | `bin/leadpc-runner-keepalive.ps1` |
| `runnerSpoolOwner` | User:group that owns files in that directory | `""` (`<your user:group>`) | `bin/leadpc-runner-keepalive.ps1` |
| `runnerWorkDir` | Local folder for runner job checkouts and its log | `""` (uses `%LOCALAPPDATA%\AIAgents\runner`) | `bin/leadpc-runner-keepalive.ps1` |
| `gitHostUrl` | Base web address of the Git host | `""` (`https://<your git host>`) | `bin/sf-git.py` |
| `gitSshUrlTemplate` | SSH clone address with `%s` where `org/repo` goes | `""` (`ssh://git@<your git ssh host>/%s.git`) | `bin/sf-git.py` |
| `runnerCloneBase` | Web address under which runner job repositories are cloned | `""` (`https://<your git host>/<org>`) | `bin/leadpc-runner-keepalive.ps1` |
| `runnerDefaultRepo` | Repository a runner job uses when it names none | `""` | `bin/leadpc-runner-keepalive.ps1` |
| `gitSshProxyHost` | Address the git ssh proxy connects to | `""` (`<your git ssh address>`) | `bin/sf-git.py` |

## Keeping it private

Never paste real keys, paths, or addresses into a document or a commit. Put them in your local `config.json`, which stays on your machine, and write `<your key file>`-style placeholders everywhere else.
