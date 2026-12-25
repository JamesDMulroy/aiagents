# reset-check.ps1: may a reset credit be spent on this account right now?
# Owner rule 2026-11-20: without the owner's explicit permission, never spend a reset credit
#   * on any account (cc, cf, cj, oc) whose automatic reset is under 24 hours away;
#   * on cj unless its automatic reset is at least 60 hours away.
# The older conditions still apply: gpt-reserve used up first, and the WEEKLY limit confirmed
# (a 5-hour or daily limit never justifies a credit).
# This script never spends a credit; it only answers. Exit 0 = allowed by the time rule, 1 = not allowed.
param([Parameter(Mandatory)][ValidateSet('cc', 'cf', 'cj', 'oc')][string]$To)
$min = if ($To -eq 'cj') { 60 } else { 24 }
$hours = $null
if ($To -eq 'oc') {
    . (Join-Path $PSScriptRoot 'opencode-launch.ps1')
    $w = @(Get-OcPlanUsage) | Where-Object { $_.Window -eq 'weekly' } | Select-Object -First 1
    if ($w) { $hours = ([datetime]$w.ResetsAt - (Get-Date)).TotalHours }
} else {
    $prov = @{ cj = 'codex cj'; cf = 'codex cf'; cc = 'claude sf' }[$To]
    $env:AIAGENTS_SILENT = '1'
    Import-Module (Join-Path (Split-Path $PSScriptRoot) 'AIAgents.psd1') -DisableNameChecking
    $r = @(aiagents usage -json | ConvertFrom-Json | Where-Object { $_.Provider -eq $prov -and $_.What -eq 'weekly' }) | Select-Object -First 1
    # Left is a floor ('2d' = 48 to 72 hours), so this errs towards "not allowed"
    if ($r -and "$($r.Left)" -match '^(\d+)([mhd])$') { $hours = [double]$Matches[1] * @{ m = 1 / 60; h = 1; d = 24 }[$Matches[2]] }
    elseif ($r -and $r.Left -eq 'now') { $hours = 0 }
}
if ($null -eq $hours) { "reset-check: ${To}: reset time unknown. NOT ALLOWED without the owner's permission."; exit 1 }
if ($hours -lt $min) { "reset-check: ${To} resets by itself in about $([int]$hours) h (rule: at least $min h). NOT ALLOWED without the owner's permission."; exit 1 }
"reset-check: ${To} resets in at least $([int]$hours) h (rule: at least $min h). Time rule met; also needs gpt-reserve used up and the weekly limit confirmed."; exit 0
