#requires -Version 7.0
[CmdletBinding()]
param([string]$LaunchB64, [double]$PanelSize = 0)
# Commandline of the "AI PowerShell (Admin)" Windows Terminal profile. Runs
# NON-elevated in the new tab; the elevated shell is started by Start-AiAdminShell
# through sudo inline mode so it shares this (non-elevated) window.
$env:AIAGENTS_SILENT = '1'   # importing the module here must not register this launcher as a tab
try { Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'AIAgents.psd1') -DisableNameChecking -ErrorAction Stop }
finally { Remove-Item Env:\AIAGENTS_SILENT -ErrorAction SilentlyContinue }
exit (Start-AiAdminShell -LaunchB64 $LaunchB64 -PanelSize $PanelSize)
