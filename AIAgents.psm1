#requires -Version 7.2
# AIAgents - cross-brand AI agent visibility for PowerShell.
# Load with:  Import-Module <path-to-clone>\AIAgents.psd1 -DisableNameChecking

$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Order matters: agents.ps1 defines the state paths and process walking the
# others build on; schedule.ps1 defines the tick that scheduler.ps1 runs; cli.ps1
# dispatches to everything; extras.ps1 holds the general-purpose verbs (watch,
# top, tabs, clean, remind, transcript) that reuse the engine.
foreach ($f in 'settings.ps1', 'hidden.ps1', 'process-snapshot.ps1', 'agents.ps1', 'accounts.ps1', 'usage.ps1', 'usage-opencode.ps1', 'session-state.ps1', 'tab.ps1', 'schedule.ps1', 'relay.ps1', 'scheduler.ps1', 'cli.ps1', 'extras.ps1') {
    $p = Join-Path $here "src\$f"
    if (Test-Path -LiteralPath $p) { . $p }
    elseif ($f -ne 'extras.ps1') { Write-Warning "AIAgents: missing $p" }
}

# Import is side-effect free for silent callers; only an interactive shell registers itself as a tab and protects its own process chain.
$interactive = $false
try { $interactive = -not $global:AiStatusWorker -and -not (Test-AiSilent) } catch { $interactive = $false }
if ($interactive) {
    try { Register-AiTab } catch { }
    try { Protect-AiSession } catch { }
    # A per-launch hook that splits a panel is intentionally not registered: it would open a pane on every AI launch. Use `aitab <name>` for a live panel.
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
