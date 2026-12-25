# Source map and invariants

| Source | Responsibility |
| --- | --- |
| `bin/aipwsh-init.ps1` | Installed native PowerShell startup, standard profile load, worker exclusion, compact footer launch |
| `bin/terminal-host.cjs` | experimental, off by default |
| `src/relay.ps1`, `src/terminal-*.cjs` | experimental, off by default |
| `src/process-lifetime.cs` | In-process Windows Job Object ownership; no watcher or window management |
| `AIAgents.psm1`, `AIAgents.psd1` | Module loading, explicit exports, quota-runspace disposal |
| `src/tab.ps1` | Shared process tree and quota layout; explicit app composition |
| `bin/footer-view.cjs`, `src/footer-viewport.cjs`, `bin/footer-feed.ps1` | Top-anchored footer viewport, wheel navigation, and hidden data feed |
| `src/agents.ps1`, `src/process-snapshot.ps1` | Process discovery, ancestry and PID-reuse checks, provider labels, separate Admin and normal caches |
| `src/usage.ps1` | Provider adapters, cached quotas, paged Codex thread catalog, probe cleanup |
| `bin/codex-launch.ps1` | Same-console account selection and owner-requested trust behavior |
| `src/hidden.ps1`, `bin/hidden-worker.pyw` | Hidden scheduled-worker creation, output receipts, kernel-owned descendant lifetime |
| `src/schedule.ps1`, `src/scheduler.ps1` | Saved schedules, launch accounting, scheduler lifecycle |
| `statusline/claude.ps1` | Claude-specific data adapter and optional native Claude footer |
| `install.ps1` | Reproducible profile configuration and ownership-aware uninstall |

## Interactive startup

1. Reject worker/redirected/noninteractive entry before loading profiles.
2. Attach the interactive process to its Job Object once.
3. Load the user's profile and the project's common launchers.
4. Import the module once and register the interactive tab.
5. Create one compact native Terminal pane for this owner PID. Legacy CLI launch hooks cannot create more panes.
6. The installer declares the Admin Terminal profile with `elevate: false`. Its command starts `bin/aipwsh-admin.ps1` in the non-elevated tab, so the initializer can be launched through inline Windows sudo without the profile elevating the entire window. This describes the intended source behavior; native acceptance remains pending.

The shell lifetime handle is non-inheritable and held in the shell process. Killing an unrelated process by executable name is never part of cleanup. Existing sessions created before this initialization cannot be retroactively assigned ownership safely by a module reload.

## Background work

The worker entry point is a GUI executable (`pythonw`), not a visible console executable that hides its window afterward. It starts PowerShell suspended with no console, assigns the child to a Job Object, then resumes it. The broker waits for the entire job to become empty, including descendants of wrappers that return early. Closing the broker's ownership handle ends that tree on broker failure.

This launcher is part of the app and runs only for requested scheduled work. Do not add a daemon that scans/hides windows. Do not replace a missing silent launcher with bare PowerShell or `Start-Process` fallback.

## Provider boundaries

Rendering and process ownership do not select an AI brand. Provider-specific work belongs only in data adapters and explicit CLI argument construction. An unknown executable still appears in the current tab's tree. A provider with no quota source must remain visibly unsupported rather than receiving made-up numbers.

Claude's status-line integration is not the common UI: other CLIs cannot necessarily run arbitrary footer commands. The native Terminal pane is the common rendering surface. Provider-specific telemetry may enrich rows but cannot determine whether an agent is visible.

## PID and session identity

The process tree ties an agent PID to its tab shell. A tab name is authoritative only when set in that shell's registry (`tabname`) or supplied by an exact hosted Claude PID sidecar. The shell's cwd leaf is a location label. Windows Terminal title order and the Codex thread catalog are advisory: neither contains a tab PID, and many Codex sessions share a cwd. Do not attach a thread title to a process by recency, cwd, or screen position.

To identify a Codex session behind a PID, check the live process creation time and query ownership of the exact `thread-writer-locks\<session-uuid>.lock` with Windows Restart Manager, then read that session's saved conversation. A thread-list name often records its initial prompt and is not a current task summary. Locks for child agents can also belong to the same process; inspect the session metadata and parent conversation before treating a child lock as the main task. The read-only lock-owner method is implemented in `bin/console-inject.py`.

## Dependency boundary

This repository contains the custom application layer, not the upstream PowerShell or Windows Terminal engine source. External executables retain control over their own process-creation API calls. Relevant Codex upstream fixes are [49164](https://github.com/openai/codex/pull/49164) and [49386](https://github.com/openai/codex/pull/49386), shipped in 0.160.0. Record installed and running versions separately.
