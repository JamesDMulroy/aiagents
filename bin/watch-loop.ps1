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
        $outputPath, $errorPath, $output, $errors, $process = $null, $null, $null, $null, $null
        try {
            $exe = if ($IsWindows) { Join-Path $PSHOME 'pwsh.exe' } else { Join-Path $PSHOME 'pwsh' }
            $info = [Diagnostics.ProcessStartInfo]::new($exe)
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $info.RedirectStandardOutput = $info.RedirectStandardError = $info.RedirectStandardInput = $true
            foreach ($argument in @('-NoProfile','-NonInteractive','-File',$CleanupScript,
                    '--settings',$CleanupSettings,'--ledger',$CleanupLedger,
                    '--checkpoint',$CleanupCheckpoint,'--report',$CleanupReport)) {
                $info.ArgumentList.Add($argument)
            }
            . (Join-Path $PSScriptRoot 'owned-command.ps1')
            Protect-AiCommand $info

            $outputPath = [IO.Path]::GetTempFileName()
            $errorPath = [IO.Path]::GetTempFileName()
            $output = [IO.File]::OpenWrite($outputPath)
            $errors = [IO.File]::OpenWrite($errorPath)
            $process = [Diagnostics.Process]::Start($info)
            $process.StandardInput.Close()
            $copies = [Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@(
                $process.StandardOutput.BaseStream.CopyToAsync($output),
                $process.StandardError.BaseStream.CopyToAsync($errors)
            ))
            $waitMs = [int][Math]::Clamp(1000L * $PauseSeconds, 0L, [int]::MaxValue)
            $timedOut = -not $process.WaitForExit($waitMs)
            if ($timedOut -and -not $process.HasExited) {
                # Windows closes the launch-owned Job Object when its broker exits.
                if ($IsWindows) { $process.Kill() } else { $process.Kill($true) }
                if (-not $process.WaitForExit(10000)) { throw 'Cleanup process did not exit after cancellation.' }
            }
            if (-not $copies.Wait(10000)) { throw 'Cleanup streams did not close.' }
            $output.Dispose(); $output = $null
            $errors.Dispose(); $errors = $null
            if ($timedOut) {
                Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: timed out after $PauseSeconds seconds"
            } else {
                $cleanupLast = Get-Content -LiteralPath $errorPath -Tail 1
                if ($null -eq $cleanupLast) { $cleanupLast = Get-Content -LiteralPath $outputPath -Tail 1 }
                Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: $cleanupLast (exit=$($process.ExitCode))"
            }
        } catch {
            Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: failed : $($_.Exception.Message)"
        } finally {
            if ($process) {
                try {
                    if (-not $process.HasExited) {
                        if ($IsWindows) { $process.Kill() } else { $process.Kill($true) }
                        if (-not $process.WaitForExit(10000)) { throw 'Cleanup process did not exit.' }
                    }
                } catch {
                    Add-Content -LiteralPath $EventFile -Value "$stamp cleanup: reap failed : $($_.Exception.Message)"
                } finally { $process.Dispose() }
            }
            if ($output) { $output.Dispose() }
            if ($errors) { $errors.Dispose() }
            foreach ($path in @($outputPath, $errorPath)) {
                if ($path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
            }
        }
    }
    $cycleCount++
    if ($MaxCycles -gt 0 -and $cycleCount -ge $MaxCycles) { break }
    Start-Sleep -Seconds $PauseSeconds
}
