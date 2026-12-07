# Changelog

## Unreleased - 2026-10-14

- Claude status line drops agent rows whose pid has exited or been recycled (pid + start time),
  so a snapshot left from before a reboot no longer lists dead sessions. The disabled
  render-time refresh (`agents.refresh.lock` + hidden worker) is removed: a render never starts a
  process, and the AI PowerShell footer feeds keep `agents.json` live on their 15 s tick.
- A top-level agent with no tab shell in its parent chain is placed by the console that hosts it
  (`_ai-console-host`, NtQueryInformationProcess class 49): a Windows Terminal OpenConsole makes it
  `tty` in that tab (`TabKind = wt-console`) instead of `detached` / orphan "parent gone". Fixes Claude
  in a **PowerShell (Admin)** tab, where `sudo --inline` leaves the elevated shell with a dead parent.
- AI PowerShell tab colours are fixed per profile: **AI PowerShell (Admin)** is light red (`#E57373`),
  **AI PowerShell** stays teal, and the colour no longer flips with focus. The Admin profile is now
  `elevate: false` and runs `bin/aipwsh-admin.ps1`, which opens the footer from the non-elevated side and
  runs the elevated shell through `sudo --inline`, so admin and normal tabs share one window. The footer
  colour/profile is chosen from `WT_PROFILE_ID` (`_ai-footer-style`), not from elevation. `aipwsh-init.ps1`
  writes `%LOCALAPPDATA%\AIAgents\tabs\token-<token>.json` for an elevated owner; `footer-feed.ps1` resolves
  tokens from it, tracks the owner by PID + CIM start time and exits after 90 s without an owner.
- AI PowerShell now stamps every AI message bullet (`●`/`⏺` Claude, `•` Codex)
  with its first-seen local time, `● 01:52:13 message...`, for any AI CLI. The
  stamping engine is `src/terminal-timestamps.cjs` in `bin/terminal-host.cjs`; the
  stamp is dim gray, kept per line across repaints and in scrollback, and the
  PTY is 9 columns narrower so no text is truncated. The raw `.vtlog` is
  unchanged. Set `AIAGENTS_NO_TIMESTAMPS=1` to disable.
- Timestamps reach a normal AI PowerShell tab through relay mode, `terminal-host.cjs
  --relay-b64 <base64 JSON [exe,args...]>` (also `--relay-env`, `--relay <exe> ...`):
  the CLI runs directly in the host ConPTY at full height with no shell and no footer
  rows, input/resize/paste/mouse pass through, Ctrl+C reaches the CLI, and on exit the
  console is restored, the host's normal-screen history (stamped) goes to Windows
  Terminal scrollback, and the CLI's exit code is returned. Claude Code and Codex draw
  on the alternate screen, so their conversation leaves the screen on exit, as it
  does without the relay. Verified with the real claude and codex in a hidden pseudo-console. `Enable-AiTimestampRelay` (`src/relay.ps1`, called by
  `bin/aipwsh-init.ps1`) installs a command-lookup hook only, so claude, codex, any
  brand-rule CLI and the cc/cbo/cb/cj/cf aliases relay at invocation time. Silent
  contexts, workers, tool shells, redirected or piped use, `-p`/`exec`/`--version`
  style invocations and `AIAGENTS_NO_TIMESTAMPS=1` run the CLI directly. Tabs already
  open keep the old behavior until restarted.
- Tools Codex bundles beside itself (`codex-path\rg.exe`, `codex-command-runner.exe`,
  `codex-windows-sandbox-setup.exe`) are now classified as Codex helpers, not
  agents. Their executable path contains `@openai\codex`, so a hung one that
  outlived its Codex session showed in footers as a phantom Codex agent in a
  dead tab (seen: an Oct 5 `rg.exe`, running under the Codex sandbox account,
  listed as "codex gpt-6-astra, pwsh 29128"). It now shows only under
  `agents -All`, flagged as an orphan. Footers that were already open got the same fix
  from a user rule in `%LOCALAPPDATA%\AIAgents\rules.json`, which they re-read live.
- Processes stuck exiting are shown and flagged UNKILLABLE, never hidden. Their
  termination has begun (an exit code is set), but their threads are blocked in
  the kernel, so no one can end them, admin included; only a reboot clears them.
  That `rg.exe` (exit code 1, threads stuck in kernel waits, handles held only
  by System and csrss) is one. Such processes appear in the default agent view
  with an `UNKILLABLE` note in the footer, and `aiagents reap` reports them under
  `unkillable` instead of claiming clean. An earlier change today dropped them
  from the list, which misreported the machine; it is reverted.
- `aiagents reap` now also stops orphaned agent helpers: a brand helper (e.g. a
  Codex `rg.exe`, a `node_repl`) whose launcher has exited and whose owning agent
  is known to be gone. The exact PID must still be running with the same start
  time, and the process must not be protected or tagged keepalive/reap-protect.
  Helpers whose owner is unknown are left alone. It never kills by name.

## 0.2.0 - 2026-09-30

Silence, safety and speed campaign. Nothing the toolkit starts may ever show on
screen; the shell is meant for ordinary work as much as for agents.

### Silent by construction
- Scheduler daemon and job shells are created through WMI with `ShowWindow=0`;
  a failed startup object or non-zero return now falls back to a hidden
  `Start-Process` instead of an unhidden launch. Every launch carries a
  `keepalive` working directory so the Stop-hook reaper spares it.
- `-Full` jobs warn that they open a NEW terminal window on every fire and are
  refused for cron / `-Repeat` unless `-MaxRuns` is given.
- `Start-AiTab`, `Start-AiPanelEverywhere`, `Start-AiShell` refuse to run from
  a silent context (an AI's tool shell). `Test-AiSilent` also recognises
  `CLAUDECODE`, `CLAUDE_CODE_CHILD_SESSION`, `CODEX_SANDBOX`, `AIAGENTS_AGENT`
  and an AI agent anywhere in the ancestry.
- The logon task uses `conhost.exe --headless` and a hidden task setting.
- `install.ps1` writes the Claude status line with `-WindowStyle Hidden` and
  keeps the existing refresh interval (default 3600 s).

### No per-launch spawn (the shell explosion)
- The launch hook is **no longer registered at module load**. It wrapped the
  launcher functions (`cc`, `cj`, `codex`, …) so every AI launch called
  `Start-AiPanelHere` → `wt split-pane`, spawning a `pwsh` each time; across an
  orchestrating fleet this ballooned into dozens of shells and froze the PC.
- `Start-AiPanelHere` is now gated behind `$env:AIAGENTS_AUTOPANEL` (default
  unset), so even a shell still holding an old proxy never auto-splits. A live
  panel is opt-in: `aitab` / `panels` (a deliberate, allowed window).
- The scheduler loop runs only while jobs exist and exits ~1 min after the last
  one; it no longer keeps a permanent background usage-refresh daemon alive.
- The status line never imports the module or walks the process table on the
  render path: it reads a shared snapshot, and exactly one session (lock-guarded)
  spawns one hidden, `keepalive`-tagged refresh at most every 30 s.
- New `aiagents reap` / `Invoke-AiReap`: kills only the toolkit's own strays
  (leftover panes, a jobless daemon), never a session shell, an interactive tab,
  a shell hosting a live AI, or a `keepalive`/`reap-protect`-tagged helper.
- The fork gets a modern, featherweight prompt (`◆ ai › path ❯`, status-coloured)
  and a teal PSReadLine theme — pure ANSI, no subprocess per prompt.

### Correctness
- `Protect-AiSession` / `Unprotect-AiSession`: the parameter was `$Pid`, which
  shadowed the automatic variable and made the protect layer a silent no-op.
  Now `-ProcessId` (alias `-Pid`).
- Job prompts are embedded single-quoted: `$`, `$(...)` and quotes reach the
  CLI literally instead of being expanded or executed.
- `Get-AiAgent -Orphans | Stop-AiAgent` binds (alias `Pid`, decision in `end{}`).
- Cron follows Vixie semantics (dom/dow AND unless both restricted, `5/15`,
  month/day names). Timers accept `-At "17:30"` / `-At "tomorrow 09:00"`.
- Tick loop: advance-before-fire, per-job fault isolation, concurrency 1 per
  job (pid + start time), `-MaxRuns`, memory floor before spawning an AI,
  log rotation (20 per job), stale stop file ignored.
- State writes retry the atomic rename and remove their tmp file on failure;
  stale tmp files are swept. Lineage memo and model sidecars are never pruned
  on a partial process snapshot.
- Hidden job shells (WMI / `-EncodedCommand`) no longer count as terminal
  tabs, so agents they spawn are stoppable and can be flagged as orphans. A
  live session whose launcher exited is no longer labelled ORPHAN.
- Launch-hook proxies forward piped stdin and skip the panel for
  `--version` / `--help`; a normal (non AI) tab stays clean (`AIAGENTS_TAB`).

### Performance
- Import is side-effect free; only an interactive shell registers its tab,
  protects its chain and wraps launchers (once, in the module loader).
- Shared snapshot `agents.json`: `Get-AiAgent` writes it (throttled), panels
  and the Claude status line read it (`Get-AiAgent -Cached`). The status line
  never imports the module; one lock-guarded hidden refresh serves all sessions.
- Terminal titles via `MainWindowHandle` + a 30 s file cache: ~1 s C# compile
  per fresh process is gone. Rules, sidecars and process start times are read
  once per call. Cold `Get-AiAgent` 2.4 s -> 1.6 s, cached 0.15 s, titles 40 ms.
- Launcher PATH resolution cached (`launchers.json`); panel frames sort once.

### For humans, not only agents
- `aiagents help [command]`, tab completion, `-json` always an array, exit 1 on
  unknown commands, `silent on` is per-shell (`-persist` for the old behaviour).
- New verbs: `watch` (repeat a command, print on change), `top` (CPU/RAM by
  tab), `tabs`, `transcript on|off`, `clean` (state hygiene), `remind` / `notes`
  (silent reminders shown at the next prompt).
- One-line banner; `install.ps1 -Uninstall`; `tests\` (Pester).
