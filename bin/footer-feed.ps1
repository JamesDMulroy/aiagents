#requires -Version 7.0
param([int]$TabPid, [string]$TabToken, [int]$GiveUpSeconds = 90, [switch]$All)
$ErrorActionPreference = 'Stop'
if (-not $TabPid -and -not $TabToken) { throw 'TabPid or TabToken is required.' }
$global:AiStatusWorker = $true
$env:AIAGENTS_SILENT = '1'
Import-Module (Join-Path $PSScriptRoot '..\AIAgents.psd1') -DisableNameChecking
$module = Get-Module AIAgents
# The owner is identified by PID + CIM CreationDate, which any integrity level
# can read (Get-Process StartTime is denied for an elevated owner). A token that
# no shell claims within $GiveUpSeconds ends the footer, so its pane closes.
if ($TabToken) {
    $owner = Resolve-AiTabOwner -Token $TabToken -TimeoutSec $GiveUpSeconds
    if (-not $owner) { Remove-Module AIAgents; exit 0 }
    $TabPid = [int]$owner.Pid; $tabStart = $owner.Start
} else {
    $tabStart = & $module { param($p) _ai-process-created $p } $TabPid
    if (-not $tabStart) { throw "Process $TabPid not found." }
}
# -All: TabPid is only the owner (the app passes its own pid) whose lifetime
# the feed follows. Frames then carry Left (the owner's descendants, grouped by
# tab shell), Right (usage) and All (every AI session on the machine).
$state = @{Target=$TabPid; Mode='Live'; Once=$false; NoOthers=$false; NoUsage=$false; Known=@{}; First=$true; Capture=$true; Width=100; All=[bool]$All}
try {
    while ($null -ne ($line = [Console]::ReadLine())) {
        try {
            if ((& $module { param($p) _ai-process-created $p } $TabPid) -ne $tabStart) { break }
            $request = $line | ConvertFrom-Json
            if ([int]$request.Width -gt 0) { $state.Width = [int]$request.Width }
            $frame = & $module { param($s) _ai-panel-frame -State $s } $state
            [Console]::WriteLine(($frame | ConvertTo-Json -Depth 20 -Compress))
        } catch { [Console]::WriteLine((@{Error=$_.Exception.Message} | ConvertTo-Json -Compress)) }
    }
} finally { Remove-Module AIAgents }
