# AIAgents

AIAgents is a free toolkit for Windows that shows and controls the AI command-line tools running on your PC (Claude Code, Codex, OpenCode and others): which ones are running and in which tab, how much quota each account has left, scheduled tasks, and cleanup of stray processes. It installs as a PowerShell module with a Windows Terminal profile called AI PowerShell. Open source, MIT license; see [LICENSE](LICENSE).

## AI PowerShell

AI PowerShell is the custom shell application in this repository. It uses native PowerShell 7 in Windows Terminal and adds process ownership, a compact agent/usage pane, account launchers, and scheduled work. The Terminal profile starts `bin/aipwsh-init.ps1`, which loads the standard PowerShell profiles before the AI module. The native working pane retains Windows Terminal's scrollbar and normal key handling.

## Quick start

You need Windows 10 or 11, PowerShell 7, Windows Terminal, Git and Python 3 with `pythonw.exe` on the PATH. Node.js is needed only for the footer pane.

```powershell
git clone https://git.summitflux.com/summitflux-engineering/aiagents.git aiagents
cd aiagents
.\install.ps1 -WhatIf    # shows what would change, changes nothing
.\install.ps1
```

Open a new PowerShell window and try:

```powershell
agents                   # every AI command-line tool running on this PC, grouped by tab
usage                    # quota for each account the toolkit can read
aiagents capabilities    # every command, its flags and an example, as JSON
```

**Which AI tools it works with.** The process view, tab names, scheduling and cleanup work with any command-line AI tool, because they look at processes and not at one vendor. Quota figures are read for Claude Code, Codex and OpenCode when those are installed and signed in; a tool with no quota source shows as "not reported", never as a made-up number. The short launcher names used further down (`cc`, `cj`, `cf`, `oc`) are optional shortcuts for those tools; you can ignore them and start your tools the way you always do.

**Settings.** None are required. To change one, copy `config/config.example.json` to `%LOCALAPPDATA%\AIAgents\config.json`, keep only the lines you want and edit them. Every setting is explained in [docs/SETTINGS.md](docs/SETTINGS.md).

**Remove it.** `.\install.ps1 -Uninstall` takes out everything the installer added: the profile block, the Claude status line, the Windows Terminal profile and the saved state. Each file it edits is backed up next to the original first.

## Open and use it

The **AI PowerShell** Start Menu/taskbar shortcut runs `bin/open-aipwsh.pyw`. It creates the working pane and footer together in one Windows Terminal command, with a unique token binding the footer to its shell. The launcher is invisible; the requested Terminal window is visible. You can also choose **AI PowerShell** or **AI PowerShell (Admin)** from Terminal's profile menu, or run `aipwsh` from an interactive terminal. Windows Terminal places elevated tabs in a separate elevated window.

The shortcut creates one 20% footer pane beneath the working pane. Its separate Terminal profile uses 10-point text while the working pane retains its normal font. The footer opens at the top of the complete current agent and usage list; its wheel, Page Up/Down, Home/End, and right-edge rail navigate that list independently of the command pane. Claude and Codex use the same renderer; unknown executables remain visible by executable name. Running an alias does not create another footer, tab, or window.

The left column contains agents and their process ancestry; the right column contains quotas at common terminal widths. Narrow windows stack the quota rows below the tree without dropping them. The footer stays compact and scrolls independently of the working pane. Tabs opened by the older experimental `terminal-host.cjs` keep its input and display behavior until those sessions end; the installed AI profiles do not use that host.

| Command | Purpose |
| --- | --- |
| `cj`, `cf` | Launch Codex in the current console using the selected quota home |
| `cc` | `cc` launches Claude on the primary account |
| `oc` | OpenCode Go Plus: model menu, then the OpenCode TUI (`oc kimi` / `oc 2` skips the menu); `oc-models`, `oc-usage`; AIs call `bin/oc-run.ps1` (`bin/opencode-launch.ps1`) |
| `agents` / `agents -Here` | Show the agent snapshot / current tab's work |
| `usage` | Show available provider quotas |
| `tabname "work"` | Name this tab and its process group |
| `aiagents capabilities` | Discover the command interface as JSON |
| `jobs` | Inspect saved scheduled work |
| `Stop-AiScheduler` | Cooperatively stop scheduled execution; keep saved jobs |

Which AI to use for a job (cc, cf, cj, jimmy, oc), how to call each one headless, and where to check its quota: [docs/AI-ROUTING.md](docs/AI-ROUTING.md).

Codex launchers preserve the working directory and restore the previous `CODEX_HOME` on exit. Both accounts receive the same owner-requested trust/approval bypass flags. Account choice changes credentials and quota, not shell behavior.

## Process ownership and silent execution

The interactive shell attaches itself to a Windows Job Object **before loading profiles**. Windows propagates membership to its child processes, independent of AI brand. When that shell exits, Windows ends the descendants in its job. No process-name sweep or background cleanup watcher implements this behavior.

The footer is an intentional application component: a Node viewport and hidden PowerShell data feed in the same tab, tied to the owning shell's PID and start time. The taskbar launcher gives both panes the same random token. Its own process group contains quota probes. It closes when its owner exits. It is not created by model switches, command execution, or CLI aliases. The working AI profiles request an always visible scrollbar and Windows Terminal's supported maximum of 32,767 scrollback lines.

Scheduled work has a separate lifetime because the user may need it after closing the interactive tab. `src/hidden.ps1` launches the GUI-subsystem worker entry point, which creates PowerShell with `CREATE_NO_WINDOW`, redirects streams, and owns the complete worker tree through a Windows Job Object. It waits on kernel completion events. It neither polls for windows nor hides existing windows. Worker receipts and output are under `%LOCALAPPDATA%\AIAgents\workers`.

Workers use `-NoProfile -NonInteractive`, set `AIAGENTS_SILENT`, and discard inherited terminal/UI identity. Importing the module in a worker cannot initialize the interactive app. Legacy automatic pane hooks are inert.

`aiagents reap` asks abandoned toolkit panels to exit, stops a scheduler that has no jobs, and stops orphaned agent helpers. An orphaned helper is a tool an agent ran, such as Codex's bundled `rg.exe` or a `node_repl`, whose launcher has exited and whose owning agent is known to be gone. Each one is matched by exact PID and start time. Protected, `keepalive` and `reap-protect` processes are spared, and so is any helper whose owner is unknown. A process stuck exiting (its threads blocked in the kernel, so no one can end it until a reboot) is shown, flagged `UNKILLABLE` in the footer, and listed by reap under `unkillable`; it is never hidden.

**Limits of this guarantee:** a Job Object controls process lifetime; it does not rewrite an arbitrary executable's `CreateProcess` calls. A CLI can have its own console-launch bug. Codex 0.160.0 contains relevant upstream Windows fixes. Updating a file or dependency does not replace code already loaded by an open session. A child-only hidden-console test does not prove the entire machine is popup-free.

## Shared display and provider data

`src/tab.ps1` owns layout and rendering. `src/agents.ps1` discovers descendants and labels known providers; an unrecognized executable is not excluded from its tab's tree. `src/usage.ps1` supplies a common quota schema.

`agents` groups processes by their actual tab shell PID. A displayed `tabname` or Claude status-line name is tied to that tab; a fallback directory label such as `Work` only identifies the shell location. Codex thread-list names and terminal tab positions are not used to guess which session a PID owns. For an exact Codex session, check its writer-lock owner and saved conversation (see [architecture](docs/ARCHITECTURE.md#pid-and-session-identity)).

- Codex quota comes from its local app-server protocol, separately for each account home.
- Claude quota comes from the payload its status-line API supplies. The Claude adapter records that data for the shared renderer; it is not the shell's UI implementation.
- Each Claude account needs that silent status-line command in its own `settings.json`. A missing account cache or missing pool in Claude's payload remains `not reported` until that account's session supplies a measurement.
- Other CLIs receive the same process view. Exact model/quota data requires a supported provider source; missing data must not be invented.

The account rows are labeled `cc`, `codex cj`, and `codex cf`. The `gpt-reserve` and Fable pool rows remain visible when their providers omit a measurement, with a dash and `not reported`. A missing session window also shows a dash. Process ancestry shows independently running workers; in-process subagents require session telemetry from the provider.

## Message timestamps

Every AI message bullet in the conversation gets its first-seen local time right after the bullet, for any AI CLI: `● 01:52:13 Reap and zombie changes are in...` (Claude `●`/`⏺`, Codex `•`). This is a function of the app, not a script or outside tool.

How it works: when an interactive AI PowerShell tab starts, `bin/aipwsh-init.ps1` calls `Enable-AiTimestampRelay` (`src/relay.ps1`). That installs one PowerShell command-lookup hook and wraps nothing. When any command resolves to an AI CLI executable (the brand rules in `agents`, including your `rules.json`), whether typed as `claude`/`codex` or reached through an alias such as `cc`, `cb`, `cj`, `cf`, the executable runs inside `bin/terminal-host.cjs --relay`. The host owns the ConPTY, mirrors it into an in-memory terminal, stamps bullet rows in dim gray, and draws the result full height. The CLI sees a terminal 9 columns narrower than the window so a stamp never truncates its text. Arguments pass through exactly (spaces, quotes, empty strings) and the CLI's exit code becomes `$LASTEXITCODE`. When the CLI exits, the real console is restored and the host writes its normal-screen history, stamps included, to Windows Terminal's scrollback. Current Claude Code and Codex draw their conversation on the alternate screen, which is not part of that history: as in a tab without the relay, the conversation leaves the screen when the CLI exits (Claude prints its `--resume` line). Verified 2026-10-14 in a hidden pseudo-console with the real `claude` (a stamped reply, exit 0) and `codex` (typed input reached it, `/exit`, exit 0).

The CLI runs directly and unchanged (no host, no stamps) when:

- `AIAGENTS_NO_TIMESTAMPS=1` is set (the opt-out), or the CLI is already inside a relay;
- the context is silent: `AIAGENTS_SILENT`, workers, AI tool shells, redirected stdin/stdout, a non-Windows-Terminal console, or a shell that is not an AI PowerShell tab;
- the command is in a pipeline or has piped input;
- the invocation is non-interactive: `-p`/`--print`, `--output-format`, `--version`/`--help`, or a subcommand such as `exec`, `review`, `login`, `mcp`, `update`, `doctor` (the list is `$script:AiRelayDirectTokens` in `src/relay.ps1`);
- node, `bin/terminal-host.cjs` or its `node_modules` cannot be found.

Limits: a shell-launched CLI is relayed only when PowerShell itself starts it (a CLI started by another program, or `cmd /c claude`, is not). While a relayed CLI runs, the host draws the screen and keeps its own history: use the mouse wheel or Shift+PageUp/PageDown (Ctrl+Alt+Home/End jump) to scroll, and note that Windows Terminal's native scrollback and selection do not see the live view (hold Shift to select with the mouse). When the CLI turns on mouse tracking the wheel goes to the CLI instead. A time is the first moment the host saw that text, so a bullet from before a resume shows the resume time. A bullet pasted into a prompt is also stamped.

## Admin tabs and moving tabs

Admin and normal AI PowerShell tabs sit side by side in one Windows Terminal window, and a tab's colour never depends on focus or selection.

- **Normal** tab: the **AI PowerShell** profile, teal `#00A899`, not elevated.
- **Admin** tab: the **AI PowerShell (Admin)** profile, light red `#E57373`. The profile is `elevate: false` and runs `bin\aipwsh-admin.ps1` in the (non-elevated) tab. That script asks for the tab's footer from the non-elevated side, then starts the elevated shell with Windows `sudo --inline` (the same mechanism as the `PowerShell (Admin)` profile), so the elevated shell lives inside the normal window. If sudo is missing or denied the tab shows one line and exits non-zero.

The footer pane is coloured from the profile that launched the tab (`WT_PROFILE_ID`, looked up in Terminal's `settings.json`), never from elevation, so the tab title stays one colour whichever pane has focus. An unknown profile passes no `--tabColor`, and the footer profile's own colour applies; if `settings.json` cannot be read the shell's elevation decides. The elevated shell cannot be found by command line or `Get-Process` from the non-elevated footer, so `aipwsh-init.ps1` writes `%LOCALAPPDATA%\AIAgents\tabs\token-<token>.json` (PID, CIM start time, elevation) and the footer follows that process by PID plus CIM start time; with no owner after 90 s the footer exits and its pane closes.

Open the Admin profile from the `+` menu, the command palette's **New AI PowerShell (Admin) tab**, or `aitab -Admin`. A window that is itself elevated (shield icon) makes every tab in it admin, and Terminal colours those by profile, so open AI PowerShell in a non-elevated window and use the Admin profile for elevation. Existing tabs and windows are not changed by installation; open a new tab to see the change. Normal tab dragging and moving still need a live acceptance check.

## Install and update

From an existing interactive PowerShell:

```powershell
.\install.ps1 -NoProfileBlock -SkipStatusLine
```

This configures both AI profiles without changing the default profile. `-WhatIf` previews changes. Normal PowerShell remains a normal shell. The existing Claude adapter can be installed separately by omitting `-SkipStatusLine`.

Open a new AI tab to load changed application source. Open AI sessions remain untouched and retain their loaded functions/runtime. Saved scheduler jobs remain on disk during a cooperative scheduler restart.

## Timed Codex continuation

For a live Codex console, the app can deliver a prompt and a separate submit key to its exact PID without changing focus:

```powershell
aiagents cron '*/5 * * * *' -Codex 'Continue the task. Remove this job when done.' -pid <codex-pid> -submit auto -sessionid '<session-uuid>' -codexhome '<codex-home>' -name 'task-keepalive'
aiagents jobs -json
aiagents log <job-id>
aiagents remove <job-id>
```

`-submit auto` verifies that the PID owns the exact session writer lock, then reads the latest task state: Enter when idle, Tab to queue while working. Explicit `-submit enter` and `-submit tab` are also available. The job records the target's process creation time and refuses to write if Windows reuses its PID. The injector and its JSON log are part of this application (`bin/console-inject.py`); the scheduler launches it silently. Identify the intended Codex console before scheduling. Verify delivery in the same conversation; a successful console write alone is not proof that Codex accepted the prompt.

To send a scheduled follow-up to a **saved Codex CLI session** after its writer closes, use an exact session UUID:

```powershell
aiagents cron '*/5 * * * *' -Codex 'Continue the task. Remove this job after verified completion.' -resume '<session-uuid>' -codexhome '<codex-home>' -name 'task-keepalive'
aiagents jobs -json
aiagents log <job-id>
aiagents remove <job-id>
```

The resume form submits through `codex exec resume`. The target home must contain that session, and Codex refuses a second writer while it is active. Remove either cron when the task is fully verified. `aiagents capabilities` documents both forms for AI callers. AIs with their own suitable scheduler can use it.

See [architecture](docs/ARCHITECTURE.md) and [verification](docs/VERIFICATION.md) before claiming a behavior is verified.

---

## AI PowerShell desktop app (new version — supersedes the WT skin)

The standalone **AI PowerShell desktop application** (Tauri 2) lives in a separate repository (path of your choice, called `<app folder>` below). It is the new-version GUI and **supersedes the old
Windows Terminal skin** (the `open-aipwsh.pyw` launcher + the "AI PowerShell"
Windows Terminal profiles + `bin/footer-view.cjs`). The skin still works and is
left in place, but new work goes to the desktop app.

- The desktop app **reuses this toolkit**: it runs `bin/aipwsh-init.ps1 -NoPanel`
  (and `bin/aipwsh-admin.ps1` for Admin tabs) and streams `bin/footer-feed.ps1`.
- Run it: `cd <app folder>\app && npx tauri dev`, or the built binary.
- Its canonical spec + docs: `…\AIPowerShell\APP-SPEC.md`, `README.md`, paired `brain-graph/`.
