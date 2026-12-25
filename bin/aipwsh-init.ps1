#requires -Version 7.0
[CmdletBinding()]
param([switch]$Admin, [switch]$NoPanel, [string]$Launch, [string]$LaunchB64, [double]$PanelSize = 0, [string]$TabToken,
      [string]$WtSession, [string]$WtProfileId, [switch]$SkipProfile)
if ($LaunchB64) {
    try { $Launch = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($LaunchB64)) }
    catch { throw "-LaunchB64 must be Base64 of UTF-8 text: $($_.Exception.Message)" }
}
# The Admin tab's elevated shell starts through sudo with a fresh environment;
# restore the tab's Windows Terminal identity so both tabs behave the same.
$wtId = '^\{?[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}?$'
if (-not $env:WT_SESSION -and $WtSession -match $wtId) { $env:WT_SESSION = $WtSession }
if (-not $env:WT_PROFILE_ID -and $WtProfileId -match $wtId) { $env:WT_PROFILE_ID = $WtProfileId }
if ($Admin) { throw 'Open the AI PowerShell (Admin) Windows Terminal profile for elevation.' }
# ============================================================================
# AI PowerShell - the fork's per-session init
# ============================================================================
# -Launch/-LaunchB64 run as PowerShell in this shell; they come from your own Terminal profile and are trusted input.
# This is what makes an "AI PowerShell" shell distinct from a normal one. It is
# NOT loaded by your normal tabs - it runs only when you open the fork (the
# "AI PowerShell" Windows Terminal profile, or `aipwsh`). It layers the AIAgents
# toolkit on top of your usual PowerShell:
#
#   1. loads your normal profile, so your account aliases and everything else still work
#   2. marks this shell as the AI shell ($env:AIAGENTS_TAB)
#   3. imports the AIAgents module ONCE for the shared provider-neutral view;
#      aliases and module import do not open tabs or register launch hooks
#   4. shows the banner so it is unmistakable which shell you are in
#
# Load order matters for cost: the module import is the expensive step, so it
# happens exactly once, after the profile, and only if the profile did not
# already load it (install.ps1's optional profile block imports the same path,
# which PowerShell treats as the same module - a different path, such as the
# PSModulePath junction, would be a second instance).
#
# A normal PowerShell tab does none of this - it is your plain shell again.
# ============================================================================

# The fork's UI belongs to this explicitly opened shell, never to a worker
# that inherited its environment or dot-sourced its startup file.
$aiStartupArgs = [Environment]::GetCommandLineArgs()
if ($env:AIAGENTS_SILENT -or $env:CLAUDECODE -or $env:CODEX_SANDBOX -or
    ($aiStartupArgs | Where-Object { $_ -match '^-(NonI|noni)' }) -or
    [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return }
if ($global:AiShellInitializedPid -eq $PID) { return }
$global:AiShellInitializedPid = $PID
$env:AIAGENTS_OWNER_PID = [string]$PID
$env:AIAGENTS_TAB  = '1'
# A footer opened together with this tab finds it by this token (aipanel too).
if ($TabToken) { $env:AIAGENTS_TAB_TOKEN = $TabToken }
$env:AIAGENTS_HOME = Split-Path -Parent $PSScriptRoot   # ...\AIAgents

# The desktop app assigns its suspended shell to a per-tab Job Object before
# startup. A second kill-on-close job here would destroy its shared and kept
# processes when the shell exits. Standalone shells still own their job.
$aiDesktopOwnsTree = $NoPanel -and $env:AIPWSH -eq '1' -and $env:AIPWSH_TAB_ID -and
    $TabToken -and $TabToken -ceq ($env:AIPWSH_TAB_ID -replace '-', '')
if (-not $aiDesktopOwnsTree) {
    if (-not ('AIAgents.ShellLifetime' -as [type])) {
        Add-Type -Path (Join-Path $env:AIAGENTS_HOME 'src\process-lifetime.cs') -ErrorAction Stop
    }
    [AIAgents.ShellLifetime]::Attach()
}
Remove-Variable aiDesktopOwnsTree

# 1. your usual PowerShell (aliases, prompt, launchers) - the fork's "upstream".
#    -SkipProfile or AIAGENTS_SKIP_PROFILE=1 (the app's "fresh start") skips only
#    this step. Dot-sourced so the profiles still run in this shell's scope.
. (Join-Path $env:AIAGENTS_HOME 'bin\aipwsh-profiles.ps1') -AiSkipProfile:$SkipProfile
Remove-Variable -Name AiSkipProfile -ErrorAction SilentlyContinue

# 2 + 3. the AI layer, once
. (Join-Path $env:AIAGENTS_HOME 'bin\codex-launch.ps1')
$manifest = Join-Path $env:AIAGENTS_HOME 'AIAgents.psd1'
if (-not (Get-Module -Name AIAgents) -and (Test-Path -LiteralPath $manifest)) {
    Import-Module $manifest -DisableNameChecking -Global -ErrorAction Stop
}

# Say who this tab's shell is, for a footer that cannot read it directly (this
# shell may be elevated while the footer is not). Best effort.
if ($TabToken -and $TabToken -match '^[0-9a-f]{32}$' -and (Get-Command Write-AiTabTokenFile -ErrorAction SilentlyContinue)) {
    try { Write-AiTabTokenFile -Token $TabToken } catch { }
}

# Timestamps are a function of this app: AI CLIs launched from this tab run in
# bin/terminal-host.cjs --relay (see src/relay.ps1). This installs only a command
# lookup hook; nothing is wrapped until a CLI is invoked, and silent contexts,
# print/exec modes and AIAGENTS_NO_TIMESTAMPS=1 run the CLI directly.
# OFF unless AIAGENTS_TIMESTAMPS=1: the relay sits between Terminal and the CLI
# and breaks native input (Backspace/Ctrl+Backspace swapped by its inner ConPTY,
# wheel events dropped, mouse always captured so text cannot be selected).
if ($env:AIAGENTS_TIMESTAMPS -eq '1' -and (Get-Command Enable-AiTimestampRelay -ErrorAction SilentlyContinue)) { try { Enable-AiTimestampRelay } catch { } }

# The standard PowerShell profiles own prompt and PSReadLine behavior.
# Keep their key handlers, prompt markers, and user customizations intact.

# ----------------------------------------------------------------------------
# Silent reminders (aiagents remind ...) surface at the next prompt, never as a
# window or toast. Opt-in per shell; the function exists once extras.ps1 loads.
if (Get-Command Enable-AiPromptNotes -ErrorAction SilentlyContinue) { try { Enable-AiPromptNotes } catch { } }

# 4. say clearly where you are (one line; the hint lines only on first run)
if (Get-Command Show-AiAgentsBanner -ErrorAction SilentlyContinue) { Show-AiAgentsBanner -Full }
# The app owns one compact native Terminal footer. CLI aliases do not duplicate it.
if (-not $NoPanel) { Initialize-AiShellPanel -PanelSize $PanelSize }
if ($Launch) { & ([scriptblock]::Create($Launch)) }
