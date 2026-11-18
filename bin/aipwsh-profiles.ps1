# Step 1 of bin\aipwsh-init.ps1: load the user's own PowerShell profiles (the
# fork's "upstream": aliases, prompt, launchers). Dot-sourced by the init, so
# every profile runs in the shell's own scope exactly as before.
#
# Fresh start: -AiSkipProfile, or AIAGENTS_SKIP_PROFILE=1, skips ONLY this step;
# the rest of the init (lifetime, launchers, module, banner) still runs.
param([switch]$AiSkipProfile)
if ($AiSkipProfile -or $env:AIAGENTS_SKIP_PROFILE -eq '1') { return }
foreach ($prof in @($PROFILE.AllUsersAllHosts, $PROFILE.AllUsersCurrentHost, $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost)) {
    if ($prof -and (Test-Path -LiteralPath $prof)) {
        try { . $prof } catch { Write-Warning "AI PowerShell profile failed ($prof): $($_.Exception.Message)" }
    }
}
