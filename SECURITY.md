# Security policy

## Reporting a vulnerability

Please email **hello@jamesmulroy.com**, or use private vulnerability reporting on GitHub, with a description, the affected file and version, and steps to reproduce. Do not open a public issue for a security problem. You should get a reply within a week. Please allow time for a fix before disclosing publicly.

## Trust model

AIAgents runs with your user rights and treats these as trusted, because only you (or code already running as you) can write them:

- `%LOCALAPPDATA%\AIAgents\` (accounts, job files, caches, rules). A job file's command is run as written, so anyone who can write that folder can run code as you. The scheduler only runs job files owned by the current user and refuses to run from an elevated shell.
- The toolkit's own install folder. If you use the elevated "AI PowerShell (Admin)" profile, install the toolkit where only you or administrators can write.

Design rules the code follows:

- **No kill by name or pattern.** Processes are stopped only by exact PID plus creation time, only when owned by the current user, and only when the toolkit can show ownership (its own Job Objects, launches it recorded, or `aiagents reap -helpers` for orphaned helpers you own). An elevated shell never reaps helpers and ignores user-writable caches for kill decisions.
- **No generated code from data.** Values from files, process command lines and arguments are passed as arguments, closures or base64, never spliced into PowerShell source. Where a command line must be built, strings are escaped with PowerShell's own `CodeGeneration.EscapeSingleQuotedStringContent`.
- **Safe defaults.** Claude and Codex keep their own permission prompts and sandbox. Bypass flags are added only for an account marked `"unsafe": true` or a job created with `-unsafe`. The installer never marks folders as trusted for Codex.
- **No credentials handled.** The toolkit never reads OAuth tokens. It reads the account email from Claude's config to label quota rows. `OPENCODE_API_KEY` is read from the environment only and sent only to the OpenCode usage endpoint.
- **Untrusted text is sanitized** of terminal control characters before it is printed.
- **Silent.** Nothing it launches opens a console window or takes focus, except a job created with `-Full`, which deliberately opens a visible Terminal tab.

## What is stored on disk

Under `%LOCALAPPDATA%\AIAgents`:

- `agents.json` stores process command lines. Secret-looking values are masked on a best-effort basis; do not pass secrets as command-line arguments.
- `jobs\logs` and `workers\<id>\stdout.log` / `stderr.log` store full job output. These logs remain until you delete them or run `aiagents clean`.
- `scheduler.log` records scheduler activity.
- `pieces.jsonl` and `piece-guard.log` record piece-gate activity.
- Transcripts are stored only when you opt in with `AIAGENTS_TRANSCRIPT=1`.

Review logs before attaching them to an issue.

The piece gate, `piece_guard.py` and the PATH shims are guard rails for cooperative agents. `PIECE_GATE` can be set by any process, so they are not a security boundary.
