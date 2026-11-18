#requires -Version 7.0
# AIAgents - cross-brand AI agent visibility for PowerShell.
# See README.md. Load with:  Import-Module <repo>\AIAgents.psd1 -Global

$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Order matters: agents.ps1 defines the state paths and process walking the
# others build on; schedule.ps1 defines the tick that scheduler.ps1 runs; cli.ps1
# dispatches to everything; extras.ps1 holds the general-purpose verbs (watch,
# top, tabs, clean, remind, transcript) that reuse the engine.
foreach ($f in 'hidden.ps1', 'process-snapshot.ps1', 'agents.ps1', 'accounts.ps1', 'usage.ps1', 'session-state.ps1', 'tab.ps1', 'schedule.ps1', 'relay.ps1', 'scheduler.ps1', 'cli.ps1', 'extras.ps1') {
    $p = Join-Path $here "src\$f"
    if (Test-Path -LiteralPath $p) { . $p }
    elseif ($f -ne 'extras.ps1') { Write-Warning "AIAgents: missing $p" }
}

# Import must be side-effect free for a silent caller (an AI's tool shell, the
# status line, a job shell, the usage runspace): those used to register a "tab"
# and rewrite protected.json on every import, which is where the state-dir
# litter and mutex contention came from. Only an interactive shell registers
# itself as a tab, protects its own chain, and wraps the launchers.
$interactive = $false
try { $interactive = -not $global:AiStatusWorker -and -not (Test-AiSilent) } catch { $interactive = $false }
if ($interactive) {
    try { Register-AiTab } catch { }
    try { Protect-AiSession } catch { }
    # The launch hook (wrapping claude/codex/account aliases such as `cw`... so each launch auto-splits
    # a panel) is intentionally NOT registered. It spawned a pwsh via `wt
    # split-pane` on every AI launch - across an orchestrating fleet that
    # ballooned into dozens of shells and froze the PC - and it violates the
    # silent-launch rule. The agent list and usage are visible read-only in the
    # status line and via the `agents`/`usage` commands; `aitab <name>` opens a
    # deliberate live panel when you actually want one.
}

Export-ModuleMember -Function * -Alias *
$ExecutionContext.SessionState.Module.OnRemove = {
    try { Disable-AiTimestampRelay } catch { }
    # A panel reload must not strand a quota runspace or its app-server child.
    if ($script:AiUsageAsync) {
        try { $script:AiUsageAsync.Shell.Stop() } catch { }
        try { $script:AiUsageAsync.Shell.EndInvoke($script:AiUsageAsync.Handle) | Out-Null } catch { }
        try { $script:AiUsageAsync.Shell.Dispose() } finally { $script:AiUsageAsync = $null }
    }
}
