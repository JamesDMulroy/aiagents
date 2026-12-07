# Working on AI PowerShell

This repository is the custom AI PowerShell application. Read `README.md`, `docs/ARCHITECTURE.md`, and `docs/VERIFICATION.md` before changing startup or process handling.

## Scope and source

- Windows Terminal starts native PowerShell with `bin/aipwsh-init.ps1` in an explicitly opened AI profile. The initializer loads the standard PowerShell profiles and opens one compact native Terminal footer pane. `bin/terminal-host.cjs` is experimental source and is not the installed entry point; it previously broke editing and scroll behavior.
- Process ownership is implemented in `src/process-lifetime.cs`; scheduled workers use `src/hidden.ps1` and `bin/hidden-worker.pyw`.
- `src/tab.ps1` renders one provider-neutral footer owned by the app. Do not place common UI behavior inside a Claude adapter or CLI alias.
- `src/usage.ps1` owns data adapters. Process visibility must continue when a provider has no quota integration.
- `install.ps1` is the source of both normal and red Admin AI profiles. Admin uses Terminal's native elevation in a separate elevated window so its editing behavior matches the normal shell. Fix installation as well as live settings.
- `AIAgents.psd1` has explicit public exports. Update them when changing the public interface.

## Launch rules

Owner instructions in the current session take precedence. All automation, including the outer host and every child, must be invisible and noninteractive. Follow the machine's verified hidden-runner instructions. No visible shell, browser, test window, or focus change without explicit user intent.

Do not fix flashing windows by adding a watcher to hide them or by moving them into extra tabs. Fix process creation at its source. `CREATE_NO_WINDOW` on one child does not prove every ancestor/helper is hidden.

Interactive UI composition occurs once at explicit app startup. CLI aliases, module imports, hooks, and model switches must not create more panes. Worker processes must not inherit the interactive app identity. Keep legacy automatic pane-hook entry points inert. Preserve normal PowerShell profiles, PSReadLine editing, Terminal selection, and scroll history in the working pane.

Use kernel ownership for descendants. Do not kill by process name, age, or absence of a parent alone. Existing interactive sessions and managed services can have unusual ancestry. Validate identity, purpose, and PID start time before cleanup. `Invoke-AiReap` requests closure only for verified abandoned toolkit panels; it is not a generic machine reaper.

Scheduled jobs may intentionally outlive a tab. Preserve saved work across launcher failure and scheduler restart. Record the scheduler's PID, lifecycle owner, and stop command when it remains running.

For a live Codex console that needs timed continuation, use `aiagents cron "*/5 * * * *" -Codex "<follow-up>" -pid <exact-Codex-PID> -submit auto -sessionid "<exact-session-uuid>" -codexhome "<Codex home>" -name "<task>"`. Auto mode checks the session writer lock and latest task event, then sends text with a separate Enter when idle or Tab to queue while working. The built-in injector records the PID creation time and refuses a reused PID without changing focus. Verify the target's identity and task first, then verify the reminder actually appears in that same conversation. For a saved Codex CLI session with no active writer, use `-resume "<exact-session-uuid>" -codexhome "<Codex home>"` instead. An active session cannot be resumed by a second CLI writer. Remove either job by ID after functional and visual acceptance. Agents with their own reliable scheduling mechanism may use it instead. See `aiagents capabilities` for flags.

## Verification

Use isolated scratch state for tests. Keep source tests for alias transparency, worker startup exclusion, one footer per owner, unknown-provider visibility, installer idempotence, and native descendant cleanup. Never run tests that open real UI in an automation session. A mocked Terminal split is not proof that the pane appeared in a live tab.

Installed source, loaded source, installed CLI version, and running CLI version are distinct facts. Do not terminate the owner's live sessions to make them match. State which changes require a new tab/session.

Report source changes, automated evidence, and unverified interactive behavior separately. Passing unit tests is not proof of popup-free operation or successful tab dragging.
