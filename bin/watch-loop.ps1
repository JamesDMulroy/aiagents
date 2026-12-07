#requires -Version 7.0
# Keeps the queue watch running. When the watch ends on an event it records the event,
# runs the optional checks and starts the watch again. It never adds work to a queue.
# No model in the loop.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$WatchScript,
    [Parameter(Mandatory)][string]$Queue,
    [string]$Also = '',
    [Parameter(Mandatory)][string]$LogFile,
    [Parameter(Mandatory)][string]$EventFile,
    [string]$StopFile = "$LogFile.stop",
    [int]$PauseSeconds = 120,
    [string]$HarnessCheckScript = '',
    [string]$HarnessCheckConfig = '',
    [string]$SlotReportScript = '',
    [string]$SlotReportConfig = '',
    [string]$SlotsFile = '',
    [string]$SlotsDir = '',
    [string]$BrowserBoardScript = '',
    [string]$BrowserBoardArgs = '',
    [string]$CleanupScript = '',
    [string]$CleanupSettings = '',
    [string]$CleanupLedger = '',
    [string]$CleanupCheckpoint = '',
    [string]$CleanupReport = '',
    [int]$MaxCycles = 0
)
$ErrorActionPreference = 'Continue'
$cycleCount = 0
while (-not (Test-Path -LiteralPath $StopFile)) {
    $watchArgs = @('-NoProfile','-File',$WatchScript,'watch','-Queue',$Queue)
    if ($Also) { $watchArgs += @('-Also',$Also) }
    $watchArgs += @('-Ignore','review,failed')
    & pwsh @watchArgs *> $LogFile
    $code = $LASTEXITCODE
    $stamp = [DateTime]::UtcNow.ToString('o')
    $last = Get-Content -LiteralPath $LogFile -Tail 1 -ErrorAction SilentlyContinue
    $queueDir = $null
    try { $queueDir = [string]($last | ConvertFrom-Json).queue } catch { }
    Add-Content -LiteralPath $EventFile -Value "$stamp exit=$code queue=$queueDir"
    if ($HarnessCheckScript) {
        try {
            $harnessInvocation = @('-NoProfile','-File',$HarnessCheckScript)
            if ($HarnessCheckConfig) { $harnessInvocation += @('-ConfigPath',$HarnessCheckConfig) }
            $harnessOutput = @(& pwsh @harnessInvocation 2>&1)
            $harnessCode = $LASTEXITCODE
            $harnessLast = if ($harnessOutput.Count) { [string]$harnessOutput[-1] } else { '' }
            Add-Content -LiteralPath $EventFile -Value "$stamp harness-use exit=$harnessCode : $harnessLast"
        } catch {
            Add-Content -LiteralPath $EventFile -Value "$stamp harness-use failed : $($_.Exception.Message)"
        }
    }
    if ($SlotReportScript) {
        try {
            $slotInvocation = @('-NoProfile','-File',$SlotReportScript)
            if ($SlotReportConfig) { $slotInvocation += @('-ConfigPath',$SlotReportConfig) }
            if ($SlotsFile) { $slotInvocation += @('-SlotsFile',$SlotsFile) }
            if ($SlotsDir) { $slotInvocation += @('-SlotsDir',$SlotsDir) }
            $slotOutput = @(& pwsh @slotInvocation 2>&1)
            $slotCode = $LASTEXITCODE
            $slotLast = if ($slotOutput.Count) { [string]$slotOutput[-1] } else { '' }
            Add-Content -LiteralPath $EventFile -Value "$stamp slot-fill exit=$slotCode : $slotLast"
        } catch {
            Add-Content -LiteralPath $EventFile -Value "$stamp slot-fill failed : $($_.Exception.Message)"
        }
    }
    if ($BrowserBoardScript) {
        try {
            if (Test-Path -LiteralPath $BrowserBoardScript) {
                $browserBoardOutput = @(& pwsh -NoProfile -File $BrowserBoardScript $BrowserBoardArgs 2>&1)
                $browserBoardLast = if ($browserBoardOutput.Count) { [string]$browserBoardOutput[-1] } else { '' }
                Add-Content -LiteralPath $EventFile -Value "$stamp browser-board: $browserBoardLast"
            }
        } catch {
            Add-Content -LiteralPath $EventFile -Value "$stamp browser-board: failed : $($_.Exception.Message)"
        }
    }
    if ($CleanupScript -and $CleanupSettings) {
        $cleanupOutputPath = [IO.Path]::GetTempFileName()
        $cleanupErrorPath = [IO.Path]::GetTempFileName()
        $cleanupProcess = $null
        try {
            $cleanupInvocation = @('-NoProfile','-File',$CleanupScript,'--settings',$CleanupSettings,
                '--ledger',$CleanupLedger,'--checkpoint',$CleanupCheckpoint,'--report',$CleanupReport)
            $cleanupStart = @{
                FilePath = 'pwsh'
                ArgumentList = $cleanupInvocation
                WindowStyle = 'Hidden'
                RedirectStandardOutput = $cleanupOutputPath
                RedirectStandardError = $cleanupErrorPath
                PassThru = $true
            }
            $cleanupProcess = Start-Process @cleanupStart
            Wait-Process -InputObject $cleanupProcess -Timeout $PauseSeconds -ErrorAction SilentlyContinue | Out-Null
            if ($cleanupProcess.HasExited) {
                $cleanupLines = @(Get-Content -LiteralPath $cleanupOutputPath -ErrorAction SilentlyContinue) +
                    @(Get-Content -LiteralPath $cleanupErrorPath -ErrorAction SilentlyContinue)
                $cleanupLast = if ($cleanupLines.Count) { [string]($cleanupLines | Select-Object -Last 1) } else { '' }
                Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: $cleanupLast (exit=$($cleanupProcess.ExitCode))"
            } else {
                Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: timed out after $PauseSeconds seconds"
            }
        } catch {
            Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: failed : $($_.Exception.Message)"
        } finally {
            if ($cleanupProcess -and $cleanupProcess.HasExited) {
                Remove-Item -LiteralPath $cleanupOutputPath,$cleanupErrorPath -Force -ErrorAction SilentlyContinue
            }
        }
    }
    $cycleCount++
    if ($MaxCycles -gt 0 -and $cycleCount -ge $MaxCycles) { break }
    Start-Sleep -Seconds $PauseSeconds
}
