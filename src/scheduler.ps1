#requires -Version 7.0
# ============================================================================
# The scheduler process
# ============================================================================
# One hidden pwsh loop that ticks every 5 s and fires due jobs. Single-instance
# via a global mutex; a heartbeat file says it is alive. Started on demand when
# a job is created (GUI worker entry point, see _ai-spawn-detached), and exits after
# ~1 min (12 ticks) with no jobs. Optionally re-launched at logon by a
# scheduled task using the same GUI worker entry point. All
# diagnostics go to %LOCALAPPDATA%\AIAgents\scheduler.log via _ai-sched-log.
# ============================================================================

$script:AiSchedHeartbeat = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.beat'
$script:AiSchedLog       = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.log'
$script:AiSchedKeepalive = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.keepalive'
$script:AiSchedMutexName = 'Global\AIAgentsScheduler'

function Test-AiSchedulerRunning {
    [CmdletBinding()] param()
    # Alive if the heartbeat is fresh (written every tick, <= 40s old).
    if (-not (Test-Path -LiteralPath $script:AiSchedHeartbeat)) { return $false }
    try { return (((Get-Date) - (Get-Item -LiteralPath $script:AiSchedHeartbeat).LastWriteTime).TotalSeconds -lt 40) } catch { return $false }
}

# A shell that renders the panel or asks for usage touches this, saying "keep
# quota fresh". The loop stays alive (refreshing usage) while it is recent, then
# exits - so the daemon runs while you are using the terminal, not forever.
function Update-AiSchedulerKeepalive {
    [CmdletBinding()] param()
    try { [IO.File]::WriteAllText($script:AiSchedKeepalive, (Get-Date).ToString('o')) } catch { }
}
function _ai-scheduler-wanted {
    param([int]$KeepaliveSec = 600)
    if (-not (Test-Path -LiteralPath $script:AiSchedKeepalive)) { return $false }
    try { return (((Get-Date) - (Get-Item -LiteralPath $script:AiSchedKeepalive).LastWriteTime).TotalSeconds -lt $KeepaliveSec) } catch { return $false }
}
function _ai-sched-config {
    # MinFreeMB: a claude/codex job is skipped (and retried next tick) while free
    # physical memory is below this. Setting key: minFreeMB.
    $c = @{ UsageRefreshSec = 120; KeepaliveSec = 600; MinFreeMB = 0 }
    try {
        foreach ($key in @('usageRefreshSec', 'keepaliveSec', 'minFreeMB')) {
            $value = Get-AiSetting -Name $key -Default $null
            if ($null -eq $value) { continue }
            $parsed = 0
            $validInteger = [int]::TryParse([string]$value, [ref]$parsed)
            $validRange = if ($key -eq 'minFreeMB') { $parsed -ge 0 -and $parsed -le 1048576 } else { $parsed -ge 1 -and $parsed -le 86400 }
            if ($validInteger -and $validRange) {
                switch ($key) {
                    'usageRefreshSec' { $c.UsageRefreshSec = $parsed }
                    'keepaliveSec' { $c.KeepaliveSec = $parsed }
                    'minFreeMB' { $c.MinFreeMB = $parsed }
                }
            } else {
                _ai-sched-log "setting $key is invalid; keeping the default"
            }
        }
    } catch { _ai-sched-log "settings unreadable: $($_.Exception.Message)" }
    return $c
}

# The loop body. Runs in the WMI-detached pwsh (reap-proof). Fires due jobs and
# keeps usage fresh; exits only when asked, or when there are no jobs AND nobody
# has touched the keepalive for a while.
function Start-AiSchedulerLoop {
    [CmdletBinding()] param([int]$TickSeconds = 5)
    $mutex = $null
    try {
        $mutex = New-Object System.Threading.Mutex($false, $script:AiSchedMutexName)
        try {
            if (-not $mutex.WaitOne(0)) { return }   # another instance already owns it
        } catch [System.Threading.AbandonedMutexException] {
            # A previous scheduler was killed without releasing. That exception
            # means WE now own the mutex - carry on, do not exit.
        }
    } catch { _ai-sched-log "loop: mutex unavailable ($($_.Exception.Message)); not starting"; return }

    $loopStart = Get-Date
    # We own the loop now: mark this process do-not-kill so no agent's cleanup
    # ends it. Best effort (older Protect-AiSession may not take -ProcessId).
    try { Protect-AiSession -ProcessId $PID -Reason 'AIAgents scheduler' -ErrorAction Stop } catch {
        try { Protect-AiSession -ProcessId $PID -ErrorAction Stop } catch { _ai-sched-log "loop: Protect-AiSession skipped ($($_.Exception.Message))" }
    }
    _ai-sched-log "loop: started pid $PID"

    $stopFile = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.stop'
    $idleTicks = 0
    try {
        while ($true) {
            $now = Get-Date
            if (Test-Path -LiteralPath $stopFile) {
                # A stop file older than this loop was meant for a previous
                # instance (or left behind): ignore and remove it.
                $stale = $false
                try { $stale = ((Get-Item -LiteralPath $stopFile -ErrorAction Stop).LastWriteTime -lt $loopStart) } catch { }
                Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue
                if (-not $stale) { _ai-sched-log "loop: stop requested, exiting"; break }
                _ai-sched-log "loop: ignored stale stop file (older than this loop)"
            }
            try { Set-Content -LiteralPath $script:AiSchedHeartbeat -Value $now.ToString('o') -Encoding ascii } catch { _ai-sched-log "loop: heartbeat write failed: $($_.Exception.Message)" }
            try { Invoke-AiScheduleTick -Now $now } catch { _ai-sched-log "tick error: $($_.Exception.Message)" }
            # Runs ONLY while there are jobs to fire, then exits. It does NOT do
            # background usage refresh (that spawned/probed constantly and ate
            # resources); usage refreshes on demand or from an open panel instead.
            $jobCount = 0
            try { $jobCount = @(Get-AiJob).Count } catch { _ai-sched-log "loop: Get-AiJob failed: $($_.Exception.Message)" }
            if ($jobCount -eq 0) { $idleTicks++ } else { $idleTicks = 0 }
            if ($idleTicks -ge 12) { _ai-sched-log "loop: idle (no jobs for ~1 min), exiting"; break }      # ~1 min idle with no jobs -> exit
            Start-Sleep -Seconds $TickSeconds
        }
    } finally {
        try { Remove-Item -LiteralPath $script:AiSchedHeartbeat -Force -ErrorAction SilentlyContinue } catch { }
        if ($mutex) { try { $mutex.ReleaseMutex() } catch { }; $mutex.Dispose() }
    }
}

function Start-AiScheduler {
    <#.SYNOPSIS Ensure the reap-proof scheduler loop is running. No-op if it is.#>
    [CmdletBinding()] param()
    if (Test-AiSchedulerRunning) { return $true }
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    $manifest = Join-Path $moduleRoot 'AIAgents.psd1'
    # Explicitly scheduled work has its own kernel-owned worker tree and may
    # outlive the interactive tab that requested it.
    $spawned = _ai-spawn-detached -PwshCommand "Import-Module $(_ai-sq $manifest) -DisableNameChecking; Start-AiSchedulerLoop"
    if (-not $spawned) { _ai-sched-log 'Start-AiScheduler: spawn returned 0 (daemon not launched)' }
    for ($i = 0; $i -lt 30 -and -not (Test-AiSchedulerRunning); $i++) { Start-Sleep -Milliseconds 200 }
    $up = Test-AiSchedulerRunning
    if (-not $up) { _ai-sched-log "Start-AiScheduler: no heartbeat after launch (pid $spawned)" }
    return $up
}

function Confirm-AiScheduler {
    <#.SYNOPSIS Note that usage should stay fresh and make sure the daemon runs.#>
    [CmdletBinding()] param()
    Update-AiSchedulerKeepalive
    if (-not (Test-AiSchedulerRunning)) { Start-AiScheduler | Out-Null }
}

function Stop-AiVerifiedProcess($Row) {
    $live = Get-Process -Id $Row.Pid -ErrorAction Stop
    try {
        # Pin the handle before comparing CIM microseconds with native ticks.
        $null = $live.Handle
        if (-not $Row.Started -or [math]::Abs(($live.StartTime - $Row.Started).Ticks) -ge 10) {
            throw "Refusing changed identity for PID $($Row.Pid)"
        }
        $live.Kill()
        if (-not $live.WaitForExit(5000)) { throw "PID $($Row.Pid) still running" }
    } finally { $live.Dispose() }
}

function _ai-orphan-helpers {
    <#.SYNOPSIS Running brand helpers whose owning agent has exited; the reap candidates.#>
    $protect = Get-AiProtectedPid
    $rows = @(Get-AiAgent -All)
    # Reported, never silently skipped: a stuck process cannot be stopped by
    # anyone (see Get-AiAgent), so reap says so instead of claiming clean.
    $script:AiReapStuck = @($rows | Where-Object Stuck | ForEach-Object { "$($_.Pid) $($_.Name)" })
    foreach ($r in $rows) {
        if ($r.Kind -ne 'helper' -or -not $r.Orphan -or -not $r.OrphanOf) { continue }
        if ($r.IsSelfChain -or $r.TabPid -or $r.Origin -eq 'tty' -or "$($r.CommandLine)" -match 'keepalive|reap-protect') { continue }
        if (Test-AiProtected -ProcessId $r.Pid -ProtectList $protect) { continue }
        $live = Get-Process -Id $r.Pid -ErrorAction SilentlyContinue
        if (-not $live) { continue }
        # same process, not a recycled pid
        if (-not $r.Started -or [math]::Abs(($live.StartTime - $r.Started).Ticks) -ge 10) { continue }
        $r
    }
}

function Invoke-AiReap {
    <#.SYNOPSIS Ask only verified abandoned AIAgents panels to exit. Never kill by name or age.#>
    [CmdletBinding(SupportsShouldProcess)] param()
    $script:AiReapBlocked = @()
    $script:AiReapUnverifiedPanels = @()
    $script:AiReapStuck = @()
    $procs = @(Get-CimInstance Win32_Process)
    $byId = @{}; foreach ($p in $procs) { $byId[[int]$p.ProcessId] = $p }
    $ended = @()
    foreach ($p in $procs) {
        if ($p.Name -ne 'pwsh.exe' -or "$($p.CommandLine)" -notmatch 'AIAgents\\panes\\tab-(\d+)-panel\.ps1') { continue }
        $tabId = [int]$Matches[1]
        $owner = $byId[$tabId]
        if ($owner -and $owner.CreationDate -le $p.CreationDate) { continue }
        # Existing panes and their children are user work. A dead owner is not
        # authority to kill a child; use this toolkit's cooperative stop protocol.
        $regFile = Join-Path $env:LOCALAPPDATA "AIAgents\panels\$tabId.json"
        $reg = _ai-json-read $regFile
        $panelStart = try {
            $live = Get-Process -Id $p.ProcessId -ErrorAction Stop
            [string]$live.StartTime.ToFileTimeUtc()
        } catch { $null }
        if (-not $panelStart -or [string]$reg.PanelStartFileTimeUtc -cne $panelStart -or
            [string]$reg.PanelPid -ne [string]$p.ProcessId -or [string]$reg.TabPid -ne [string]$tabId) {
            $script:AiReapUnverifiedPanels += [int]$p.ProcessId
            continue
        }
        if ($PSCmdlet.ShouldProcess("AIAgents panel $($p.ProcessId)", 'Request graceful exit')) {
            $stop = Join-Path $env:LOCALAPPDATA "AIAgents\panels\$tabId.$($p.ProcessId).$panelStart.stop"
            Set-Content -LiteralPath $stop -Value stop -Encoding ascii
            _ai-sched-log "reap: requested exit of registered panel $($p.ProcessId); owner $tabId no longer exists"
            if (-not (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue)) { $ended += [int]$p.ProcessId }
        }
    }
    # Abandoned agent tools: a brand helper (a tool an agent ran, such as Codex's
    # bundled rg.exe or a node_repl) whose launcher is gone AND whose owning agent
    # is known to have exited (OrphanOf). Its only purpose died with that agent.
    # Exact PID with a start-time match, never by name; protected, keepalive and
    # reap-protect processes are spared, and so is anything whose owner is unknown.
    foreach ($r in @(_ai-orphan-helpers)) {
        $target = "$($r.Brand) helper $($r.Pid) ($($r.Name)); owner $($r.OrphanOf) is gone"
        if (-not $PSCmdlet.ShouldProcess($target, 'Stop')) { continue }
        try {
            Stop-AiVerifiedProcess $r
            _ai-sched-log "reap: stopped orphan $target"
            $ended += [int]$r.Pid
        } catch {
            _ai-sched-log "reap: could not stop orphan ${target}: $($_.Exception.Message)"
            $script:AiReapBlocked += [int]$r.Pid
        }
    }
    # A scheduler with active jobs is wanted; no global WMI/conhost sweeps.
    if (@(Get-AiJob).Count -eq 0 -and (Test-AiSchedulerRunning)) {
        if ($PSCmdlet.ShouldProcess('AIAgents scheduler', 'Request graceful exit with no jobs')) { Stop-AiScheduler }
    }
    return $ended
}

function Stop-AiScheduler {
    <#.SYNOPSIS Ask the scheduler loop to exit (it finishes the current tick first).#>
    [CmdletBinding()] param()
    $stopFile = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.stop'
    if (Test-AiSchedulerRunning) {
        Set-Content -LiteralPath $stopFile -Value 'stop' -Encoding ascii
        if (-not (Test-AiSilent)) { Write-Host 'asked scheduler to stop.' -ForegroundColor DarkGray }
    } else {
        # Nothing to stop. A leftover stop file would kill the NEXT scheduler on
        # its first tick, so clear it.
        if (Test-Path -LiteralPath $stopFile) { Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue }
        if (-not (Test-AiSilent)) { Write-Host 'scheduler is not running.' -ForegroundColor DarkGray }
    }
}

function Register-AiSchedulerAtLogon {
    <#
    .SYNOPSIS
      OPTIONAL: survive a full reboot. The reap-proof WMI daemon needs nothing -
      it is started on demand and cannot be killed by an AI shell. A process
      cannot outlive a reboot on its own, though, so persisting across one needs
      a logon hook. This registers a minimal one that runs pwsh under
      `conhost.exe --headless` (no console is ever created, so nothing can
      flash), with a hidden task setting and an interactive-logon principal (the
      task only runs while you are logged on, which is what at-logon means).
      No VBS, no third-party script. The command line carries the 'keepalive'
      working directory so the global reaper spares the daemon. Skip it if you
      do not need reboot persistence.
    #>
    [CmdletBinding()] param()
    $moduleRoot = Split-Path -Parent $PSScriptRoot
    $manifest = Join-Path $moduleRoot 'AIAgents.psd1'
    $pwsh = Get-AiPwsh
    $pythonw = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\pythonw.exe'
    if (-not (Test-Path -LiteralPath $pythonw)) { throw 'Invisible scheduler startup requires pythonw.exe.' }
    $broker = Join-Path $moduleRoot 'bin\hidden-worker.pyw'
    $keep = _ai-keepalive-dir
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("Import-Module $(_ai-sq $manifest) -DisableNameChecking; Start-AiSchedulerLoop"))
    $taskName = 'AIAgents Scheduler'
    $taskArgs = '-I ' + (_ai-worker-args -Broker $broker -Pwsh $pwsh -Encoded $enc -WorkingDirectory $keep)
    $action = New-ScheduledTaskAction -Execute $pythonw -Argument $taskArgs -WorkingDirectory $keep
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $settings = New-ScheduledTaskSettingsSet -Hidden -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero)
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -ErrorAction Stop | Out-Null
        if (-not (Test-AiSilent)) { Write-Host "installed logon task '$taskName' (scheduler survives reboot)." -ForegroundColor DarkGray }
        return $true
    } catch {
        _ai-sched-log "Register-AiSchedulerAtLogon failed: $($_.Exception.Message)"
        if (-not (Test-AiSilent)) { Write-Host "could not register logon task: $($_.Exception.Message)" -ForegroundColor Yellow }
        return $false
    }
}

function Unregister-AiSchedulerAtLogon {
    [CmdletBinding()] param()
    try { Unregister-ScheduledTask -TaskName 'AIAgents Scheduler' -Confirm:$false -ErrorAction Stop; if (-not (Test-AiSilent)) { Write-Host 'removed logon task.' -ForegroundColor DarkGray } } catch { _ai-sched-log "Unregister-AiSchedulerAtLogon: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
# Display
# ---------------------------------------------------------------------------
function _ai-when-str {
    param($Job)
    switch ($Job.Type) {
        'cron'  { return "cron $($Job.Cron)" }
        'every' {
            $n = if ($Job.NextRun) { [Math]::Max(0, ([datetime]$Job.NextRun - (Get-Date)).TotalSeconds) } else { 0 }
            return "every $(_ai-dur $Job.Interval), next in $(_ai-dur ([int]$n))"
        }
        'once'  {
            $n = if ($Job.NextRun) { ([datetime]$Job.NextRun - (Get-Date)).TotalSeconds } else { 0 }
            if ($n -le 0) { return 'due' } else { return "in $(_ai-dur ([int]$n))" }
        }
    }
}
function _ai-dur { param([int]$s) if ($s -ge 86400) { "$([int]($s/86400))d" } elseif ($s -ge 3600) { "$([int]($s/3600))h" } elseif ($s -ge 60) { "$([int]($s/60))m" } else { "${s}s" } }

function Show-AiJob {
    <#.SYNOPSIS List scheduled timers and cron jobs.#>
    [CmdletBinding()] param([switch]$All)
    $jobs = @(Get-AiJob -IncludeDone:$All)
    $running = Test-AiSchedulerRunning
    Write-Host ''
    Write-Host ('  scheduler: ' + $(if ($running) { 'running' } else { 'idle (starts when a job is due)' })) -ForegroundColor $(if ($running) { 'Green' } else { 'DarkGray' })
    if (-not $jobs) { Write-Host '  no jobs scheduled.' -ForegroundColor DarkGray; Write-Host ''; return }
    Write-Host ''
    foreach ($j in $jobs) {
        $modeColor = if ($j.Mode -eq 'full') { 'Cyan' } else { 'DarkGray' }
        Write-Host ('  {0}  ' -f $j.Id) -ForegroundColor Gray -NoNewline
        Write-Host ('{0,-24}' -f $j.Name) -ForegroundColor White -NoNewline
        Write-Host ('{0,-8}' -f $j.CmdKind) -ForegroundColor DarkCyan -NoNewline
        Write-Host ('{0,-8}' -f $j.Mode) -ForegroundColor $modeColor -NoNewline
        Write-Host (_ai-when-str $j) -ForegroundColor DarkGray -NoNewline
        if ([int]$j.Runs -gt 0) { Write-Host ("  ({0} run{1})" -f $j.Runs, $(if ([int]$j.Runs -ne 1) { 's' } else { '' })) -ForegroundColor DarkGray -NoNewline }
        if ($j.State -eq 'done') { Write-Host '  done' -ForegroundColor DarkGreen -NoNewline }
        Write-Host ''
        Write-Host ('      ' + $j.Command) -ForegroundColor DarkGray
    }
    Write-Host ''
}

Set-Alias -Name scheduler -Value Show-AiJob -Scope Global -Force
