#requires -Version 7.0
param([switch]$Admin,[string]$Launch,[double]$PanelSize=0)
if (-not $env:WT_SESSION -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or $env:AIAGENTS_SILENT) {
    throw 'AI PowerShell must be opened from an interactive Windows Terminal tab.'
}
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'AIAgents.psd1') -DisableNameChecking -ErrorAction Stop
if ($PSBoundParameters.ContainsKey('Admin')) { Start-AiShell -Admin:$Admin -Launch $Launch -PanelSize $PanelSize }
else { Start-AiShell -Launch $Launch -PanelSize $PanelSize }
