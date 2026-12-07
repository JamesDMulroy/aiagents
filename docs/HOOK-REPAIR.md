# Hook repair: 2026-10-02

Both quota homes now point to the lifecycle scripts folder set in the quota homes' settings. The earlier path correction left the saved trust hashes stale. Codex reported all five handlers in each home as `modified`; those saved hashes now match Codex's own `hooks/list` results. Hooks remain enabled. Backups are beside each account's config as `config.toml.before-hook-trust-repair`.

Validation now exercises the real hook engine, not just the underlying Node commands. The validation captures the full app-server events for each account: five trusted handlers and five successful completions per account (SessionStart twice, UserPromptSubmit twice, Stop once), a completed turn, and empty stderr. The loopback server supplies a fixed response without asking a model to perform work. Both the temporary server and owned app-server process are stopped by the test.

The current conversation's rollout records CLI 0.157.0 at session creation. A fresh 0.157.0 diagnostic also passed with the corrected configuration. That rules out a universal version-specific hook failure, but does not prove an already-open session has reloaded its commands/environment. Its displayed exit-code-1 failure has not been captured with stderr. Do not claim this open session recovered merely because fresh sessions pass. Relaunching/resuming loads current configuration and the installed 0.160.0 runtime; never kill the owner's session to force it.

## Footer comparison

Claude's native `statusline/claude.ps1` outputs a variable number of rows, one per agent, nested by parent and grouped by tab. Its host reserves space for the emitted lines. It also has a configured `statusRows` truncation policy. The shared `src/tab.ps1` footer instead occupies a Windows Terminal pane with a fixed initial split ratio; there is no agent-driven pane resizing. These are not equivalent behaviors. Dynamic shared-footer growth and its absence in existing tabs remain unresolved; hook success is not footer acceptance evidence.
