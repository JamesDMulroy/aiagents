#requires -Version 7.0
# ============================================================================
# Extras - general-purpose shell tools on the AIAgents engine
# ============================================================================
# Built for the AI shell, useful in any shell. Everything here is silent by
# construction: no window, no tab, no pane, no toast, no dialog, no focus
# change. The heavy lifting (tab identity, process attribution, the job
# engine) is reused from agents.ps1 / schedule.ps1; nothing is duplicated.
#
#   watch { git status --short } -Every 5s -Diff   re-run, print only on change
#   Get-AiTop / aiagents top                       busiest processes, by tab
#   Show-AiTab / aiagents tabs                     which tabs are open
#   Start-AiTranscript / aiagents transcript on    log this tab to a file
#   Clear-AiState / aiagents clean                 drop stale toolkit state
#   Add-AiReminder / aiagents remind               silent reminder -> a note
#   Get-AiNote / aiagents notes                    pending notes (prints, clears)
#   Enable-AiPromptNotes                           opt-in: notes at the prompt
# ============================================================================

$script:AiTranscriptDir  = Join-Path $env:LOCALAPPDATA 'AIAgents\transcripts'
$script:AiTranscriptFile = Join-Path $env:LOCALAPPDATA 'AIAgents\transcripts.json'
$script:AiNotesFile      = Join-Path $env:LOCALAPPDATA 'AIAgents\notes.json'
# Per-user, session-local: another user cannot squat on or hold this mutex.
$script:AiNotesMutexName = "Local\AIAgentsNotes-$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)"
$script:AiTranscriptActive = $null       # path of the transcript THIS shell started

# Seconds from "2s", "30s", "5m", "2h", "1d", a bare number, or a TimeSpan.
function _ai-extras-secs {
    param($Text)
    if ($Text -is [TimeSpan]) { return [double]$Text.TotalSeconds }
    if (Get-Command _ai-parse-interval -ErrorAction SilentlyContinue) { return [double](_ai-parse-interval "$Text") }
    if ("$Text" -match '^(\d+(?:\.\d+)?)\s*([smhd]?)$') {
        $n = [double]$Matches[1]
        switch ($Matches[2]) { 's' { return $n } 'm' { return $n * 60 } 'h' { return $n * 3600 } 'd' { return $n * 86400 } default { return $n } }
    }
    throw "bad interval '$Text' (use 2s, 30s, 5m, 2h, 1d, or seconds)"
}

# This shell's tab pid and registry name, cheaply. Falls back to $PID.
function _ai-extras-mytab {
    $tabPid = $PID
    try { if (Get-Command _ai-my-tab-pid -ErrorAction SilentlyContinue) { $tabPid = _ai-my-tab-pid } } catch { }
    $name = $null
    try { $t = @(Get-AiTab | Where-Object Pid -eq $tabPid | Select-Object -First 1); if ($t) { $name = $t[0].Name } } catch { }
    return @{ Pid = $tabPid; Name = $name }
}

# ---------------------------------------------------------------------------
# watch
# ---------------------------------------------------------------------------
function Watch-AiCommand {
    <#
    .SYNOPSIS
      Re-run a script block in this pane every interval, printing a timestamped
      block each time - or, with -Diff, only when the output changed. In-process,
      no files, no scheduler; Ctrl+C stops it.
    .EXAMPLE
      watch { git status --short } -Every 5s -Diff
    .EXAMPLE
      Watch-AiCommand -Every 30s { Get-AiAgent -Here | Format-Table Pid, Brand, Task }
    .PARAMETER Every
      Interval: 2s (default), 30s, 5m, 2h, or seconds.
    .PARAMETER Diff
      Print only when the output differs from the previous run.
    .PARAMETER Iterations
      Stop after this many runs (0 = until Ctrl+C). For scripts and tests.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][scriptblock]$ScriptBlock,
        [Alias('n', 'Interval')][string]$Every = '2s',
        [switch]$Diff,
        [int]$Iterations = 0
    )
    $secs = _ai-extras-secs $Every
    if ($secs -le 0) { throw '-Every must be positive' }
    $n = 0; $last = $null
    while ($true) {
        $n++
        $out = try { (& $ScriptBlock 2>&1 | Out-String) } catch { "error: $($_.Exception.Message)" }
        $out = "$out".TrimEnd()
        if (-not $Diff -or $out -ne $last) {
            $tag = if ($Diff -and $null -ne $last) { '  (changed)' } else { '' }
            Write-Host ("--- {0}  #{1}  every {2}{3}" -f (Get-Date).ToString('HH:mm:ss'), $n, $Every, $tag) -ForegroundColor DarkGray
            if ($out) { Write-Host $out }
            $last = $out
        }
        if ($Iterations -gt 0 -and $n -ge $Iterations) { break }
        Start-Sleep -Milliseconds ([int]($secs * 1000))
    }
}

# ---------------------------------------------------------------------------
# top
# ---------------------------------------------------------------------------
function Get-AiTop {
    <#
    .SYNOPSIS
      The busiest processes right now: two snapshots one second apart give a
      CPU% (of all cores) per process, plus working-set RAM; top N by CPU then
      RAM, each attributed to the terminal tab that owns it when that is cheap.
      Any process, not only AI agents.
    .PARAMETER Count
      How many rows (default 15).
    .PARAMETER NoGroup
      Skip tab attribution (no process-tree snapshot at all).
    .PARAMETER Json
      Print a JSON array instead of returning objects.
    .PARAMETER SampleSec
      Number of seconds between CPU snapshots (default 1).
    #>
    [CmdletBinding()]
    param([int]$Count = 15, [switch]$NoGroup, [switch]$Json, [double]$SampleSec = 1.0)
    $cores = [Math]::Max(1, [Environment]::ProcessorCount)
    $t1 = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { try { $t1[$p.Id] = $p.TotalProcessorTime.Ticks } catch { } }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds ([int]($SampleSec * 1000))
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        $ticks2 = $null; try { $ticks2 = $p.TotalProcessorTime.Ticks } catch { }
        $cpu = 0.0
        if ($null -ne $ticks2 -and $t1.ContainsKey($p.Id)) { $cpu = ($ticks2 - $t1[$p.Id]) / 1e7 / $sw.Elapsed.TotalSeconds / $cores * 100 }
        if ($cpu -lt 0) { $cpu = 0 }
        $rows.Add([pscustomobject]@{
            Pid = $p.Id; Name = $p.ProcessName
            Cpu = [Math]::Round($cpu, 1)
            MemMB = [Math]::Round($p.WorkingSet64 / 1MB, 0)
            Tab = $null; TabPid = $null
        })
    }
    $top = @($rows | Sort-Object -Property @{ e = 'Cpu'; Descending = $true }, @{ e = 'MemMB'; Descending = $true } | Select-Object -First $Count)

    # Attribution: walk each row's ancestry in ONE process-tree snapshot (the
    # one Get-AiAgent just took, if fresh) and stop at the first pid that is a
    # registered tab; failing that, the outermost terminal-owning shell.
    if (-not $NoGroup -and $top.Count) {
        try {
            $tabName = @{}
            foreach ($t in @(Get-AiTab)) { $tabName[[int]$t.Pid] = if ($t.Name) { $t.Name } else { "pwsh $($t.Pid)" } }
            $procs = if ($script:AiLastProcs -and $script:AiLastProcsAt -and ((Get-Date) - $script:AiLastProcsAt).TotalSeconds -lt 4) { $script:AiLastProcs }
                     else { Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction Stop }
            $map = @{}; $kids = @{}
            foreach ($p in $procs) {
                $id = [int]$p.ProcessId; $map[$id] = $p
                $up = [int]$p.ParentProcessId
                if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
                $kids[$up].Add($p)
            }
            foreach ($r in $top) {
                if (-not $map.ContainsKey($r.Pid)) { continue }
                $anc = _ai-ancestors -Map $map -ProcessId $r.Pid
                $chain = @($map[$r.Pid]) + @($anc)
                $hit = $chain | Where-Object { $tabName.ContainsKey([int]$_.ProcessId) } | Select-Object -First 1
                if ($hit) { $r.TabPid = [int]$hit.ProcessId; $r.Tab = $tabName[[int]$hit.ProcessId]; continue }
                $root = _ai-tab-root -Map $map -Kids $kids -Ancestors $anc -Self $map[$r.Pid]
                if ($root) { $r.TabPid = [int]$root.Pid; $r.Tab = "tab $($root.Pid)" }
            }
        } catch { }   # attribution is a nicety; the list still stands ungrouped
    }
    if ($Json) { return (ConvertTo-Json -InputObject @($top) -AsArray -Depth 3) }
    return $top
}

function Show-AiTop {
    <#.SYNOPSIS Get-AiTop as a grouped table (by tab, busiest first).#>
    [CmdletBinding()] param([int]$Count = 15, [switch]$NoGroup)
    $rows = @(Get-AiTop -Count $Count -NoGroup:$NoGroup)
    if (-not $rows) { Write-Host '  nothing to show.' -ForegroundColor DarkGray; return }
    Write-Host ''
    Write-Host ('  {0,7} {1,-26} {2,6} {3,8}' -f 'pid', 'name', 'cpu%', 'mem') -ForegroundColor DarkGray
    $groups = if ($NoGroup) { @(@{ Name = ''; Group = $rows }) } else { @($rows | Group-Object -Property Tab | Sort-Object { ($_.Group | Measure-Object Cpu -Sum).Sum } -Descending) }
    foreach ($g in $groups) {
        if (-not $NoGroup) {
            $title = if ($g.Name) { $g.Name } else { '(no tab)' }
            Write-Host ("  {0}" -f $title) -ForegroundColor Cyan
        }
        foreach ($r in ($g.Group | Sort-Object Cpu, MemMB -Descending)) {
            $c = if ($r.Cpu -ge 25) { 'Red' } elseif ($r.Cpu -ge 5) { 'Yellow' } else { 'Gray' }
            Write-Host ('  {0,7} {1,-26} ' -f $r.Pid, $r.Name) -ForegroundColor Gray -NoNewline
            Write-Host ('{0,6:N1}' -f $r.Cpu) -ForegroundColor $c -NoNewline
            Write-Host ('{0,6}MB' -f $r.MemMB) -ForegroundColor DarkGray
        }
    }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# tabs
# ---------------------------------------------------------------------------
function Get-AiTranscript {
    <#.SYNOPSIS Transcripts currently being logged (live shells only), from the registry.#>
    [CmdletBinding()] param()
    $reg = _ai-json-read $script:AiTranscriptFile
    foreach ($k in @($reg.Keys)) {
        $e = $reg[$k]
        $p = Get-Process -Id ([int]$e.Pid) -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        if ($e.Start -and ("$($e.Start)" -ne "$($p.StartTime.Ticks)")) { continue }
        [pscustomobject]@{ TabPid = [int]$k; Tab = $e.Tab; Pid = [int]$e.Pid; Path = $e.Path; Since = $e.Since; IsMine = ([int]$e.Pid -eq $PID) }
    }
}

function Get-AiTabInfo {
    <#
    .SYNOPSIS
      The open terminal tabs (tab registry, live pids only): name, cwd, open
      since when, and whether a transcript is being logged there.
    #>
    [CmdletBinding()] param()
    $tr = @{}
    foreach ($t in @(Get-AiTranscript)) { $tr[[int]$t.TabPid] = $t.Path }
    $now = Get-Date
    foreach ($t in @(Get-AiTab | Sort-Object Pid)) {
        $p = Get-Process -Id $t.Pid -ErrorAction SilentlyContinue
        $since = if ($p) { $p.StartTime } else { $null }
        [pscustomobject]@{
            Pid = $t.Pid
            Name = $t.Name
            Cwd = $t.Cwd
            Host = $t.Host
            AiShell = $t.AiShell
            Since = $since
            AgeSec = if ($since) { [int]($now - $since).TotalSeconds } else { $null }
            Transcript = $(if ($tr.ContainsKey($t.Pid)) { $tr[$t.Pid] } else { $null })
            IsMine = $t.IsMine
        }
    }
}

function Show-AiTab {
    <#.SYNOPSIS Which tabs are open: name, cwd, since when, transcript.#>
    [CmdletBinding()] param()
    $tabs = @(Get-AiTabInfo)
    if (-not $tabs) { Write-Host '  no registered tabs.' -ForegroundColor DarkGray; return }
    Write-Host ''
    foreach ($t in $tabs) {
        $age = if ($null -ne $t.AgeSec) { $s = $t.AgeSec; if ($s -ge 86400) { "$([int]($s/86400))d" } elseif ($s -ge 3600) { "$([int]($s/3600))h" } elseif ($s -ge 60) { "$([int]($s/60))m" } else { "${s}s" } } else { '?' }
        $name = if ($t.Name) { $t.Name } else { "(unnamed)" }
        Write-Host ('  {0,7} ' -f $t.Pid) -ForegroundColor Gray -NoNewline
        Write-Host ('{0,-28}' -f $name) -ForegroundColor $(if ($t.IsMine) { 'Cyan' } else { 'White' }) -NoNewline
        Write-Host ('{0,5}  ' -f $age) -ForegroundColor DarkGray -NoNewline
        Write-Host ('{0}' -f $t.Cwd) -ForegroundColor DarkGray -NoNewline
        if ($t.IsMine) { Write-Host '  <- you' -ForegroundColor Cyan -NoNewline }
        if ($t.AiShell) { Write-Host '  ai-shell' -ForegroundColor DarkCyan -NoNewline }
        if ($t.Transcript) { Write-Host ("  logging -> {0}" -f $t.Transcript) -ForegroundColor DarkYellow -NoNewline }
        Write-Host ''
    }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# transcript
# ---------------------------------------------------------------------------
function Start-AiTranscript {
    <#
    .SYNOPSIS
      Log everything in this tab to %LOCALAPPDATA%\AIAgents\transcripts\
      <tabname-or-pid>-<yyyyMMdd-HHmm>.txt (Start-Transcript -Append), and
      record it so `tabs` shows the tab as logging.
    #>
    [CmdletBinding()] param([string]$Path, [switch]$PassThru)
    if ($script:AiTranscriptActive) {
        if (-not $PassThru) { Write-Host "already logging to $($script:AiTranscriptActive)" -ForegroundColor DarkGray }
        if ($PassThru) { return [pscustomobject]@{ ok = $true; already = $true; Path = $script:AiTranscriptActive } }
        return
    }
    $tab = _ai-extras-mytab
    if (-not $Path) {
        $safe = "$($tab.Name)" -replace '[^\w\-. ]', '_' -replace '\s+', '-'
        $safe = $safe.Trim('-', '.', ' ')
        if (-not $safe) { $safe = "pwsh-$($tab.Pid)" }
        $Path = Join-Path $script:AiTranscriptDir ("{0}-{1}.txt" -f $safe, (Get-Date).ToString('yyyyMMdd-HHmm'))
    }
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir -ErrorAction SilentlyContinue | Out-Null }
    Start-Transcript -LiteralPath $Path -Append | Out-Null
    $script:AiTranscriptActive = $Path
    try {
        $me = Get-Process -Id $PID
        $reg = _ai-json-read $script:AiTranscriptFile
        $reg["$($tab.Pid)"] = [pscustomobject]@{ Path = $Path; Tab = $tab.Name; Pid = $PID; Start = "$($me.StartTime.Ticks)"; Since = (Get-Date).ToString('o') }
        _ai-json-write $script:AiTranscriptFile $reg
    } catch { }
    if ($PassThru) { return [pscustomobject]@{ ok = $true; already = $false; tab = $tab.Name; tabPid = $tab.Pid; Path = $Path } }
    Write-Host "transcript on: $Path" -ForegroundColor DarkGray
}

function Stop-AiTranscript {
    <#.SYNOPSIS Stop the transcript this shell started and clear its registry entry.#>
    [CmdletBinding()] param([switch]$PassThru)
    $path = $script:AiTranscriptActive
    if (-not $path) {
        if (-not $PassThru) { Write-Host 'no transcript running in this shell' -ForegroundColor DarkGray }
        return
    }
    try { Stop-Transcript | Out-Null } catch { }
    $script:AiTranscriptActive = $null
    try {
        $reg = _ai-json-read $script:AiTranscriptFile
        foreach ($k in @($reg.Keys)) { if ([int]$reg[$k].Pid -eq $PID) { $reg.Remove($k) } }
        _ai-json-write $script:AiTranscriptFile $reg
    } catch { }
    if ($PassThru) { return [pscustomobject]@{ ok = $true; Path = $path } }
    Write-Host "transcript off: $path" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------------------
# clean
# ---------------------------------------------------------------------------
function Clear-AiState {
    <#
    .SYNOPSIS
      Remove stale toolkit state under %LOCALAPPDATA%\AIAgents: ident-*.json and
      panels\*.json whose pid is dead, *.tmp older than an hour, job logs older
      than 14 days, panes\tab-<pid>-panel.ps1 whose tab is dead, finished jobs
      older than 7 days, workers\* directories untouched for 14 days, and
      transcript entries of dead shells. Never touches a
      live entry. Prints a one-line summary; -WhatIf shows what it would do.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([switch]$PassThru, [switch]$Quiet)
    $state = Join-Path $env:LOCALAPPDATA 'AIAgents'
    $now = Get-Date
    $alive = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { $alive[[int]$p.Id] = $true }
    $counts = [ordered]@{ ident = 0; panels = 0; tmp = 0; logs = 0; panes = 0; jobs = 0; workers = 0; transcripts = 0 }
    $whatIf = $WhatIfPreference
    $rm = {
        param($File, $Bucket)
        if ($PSCmdlet.ShouldProcess($File, 'remove')) { Remove-Item -LiteralPath $File -Force -ErrorAction SilentlyContinue }
        $counts[$Bucket]++
    }
    if (Test-Path -LiteralPath $state) {
        # ident-<session>.json: the Claude status line's cache of {ClaudePid, TabPid}
        foreach ($f in @(Get-ChildItem -LiteralPath $state -Filter 'ident-*.json' -File -ErrorAction SilentlyContinue)) {
            $o = $null; try { $o = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { }
            $pidN = if ($o -and $o.ClaudePid) { [int]$o.ClaudePid } else { 0 }
            if (($pidN -gt 0 -and -not $alive.ContainsKey($pidN)) -or (-not $o -and $f.LastWriteTime -lt $now.AddDays(-1))) { & $rm $f.FullName 'ident' }
        }
        # panels\<tabpid>.json: {PanelPid, TabPid}
        $panelDir = Join-Path $state 'panels'
        foreach ($f in @(Get-ChildItem -LiteralPath $panelDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            $o = $null; try { $o = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { }
            $pidN = if ($o -and $o.PanelPid) { [int]$o.PanelPid } else { 0 }
            if (($pidN -gt 0 -and -not $alive.ContainsKey($pidN)) -or (-not $o -and $f.LastWriteTime -lt $now.AddDays(-1))) { & $rm $f.FullName 'panels' }
        }
        # *.tmp from an interrupted atomic write, anywhere under the state dir
        foreach ($f in @(Get-ChildItem -LiteralPath $state -Filter '*.tmp' -File -Recurse -ErrorAction SilentlyContinue)) {
            if ($f.LastWriteTime -lt $now.AddHours(-1)) { & $rm $f.FullName 'tmp' }
        }
        # jobs\logs older than 14 days
        $logDir = Join-Path $state 'jobs\logs'
        foreach ($f in @(Get-ChildItem -LiteralPath $logDir -File -ErrorAction SilentlyContinue)) {
            if ($f.LastWriteTime -lt $now.AddDays(-14)) { & $rm $f.FullName 'logs' }
        }
        # panes\tab-<pid>-panel.ps1 whose tab is gone
        $paneDir = Join-Path $state 'panes'
        foreach ($f in @(Get-ChildItem -LiteralPath $paneDir -Filter 'tab-*-panel.ps1' -File -ErrorAction SilentlyContinue)) {
            if ($f.Name -match '^tab-(\d+)-panel\.ps1$' -and -not $alive.ContainsKey([int]$Matches[1])) { & $rm $f.FullName 'panes' }
        }
        # finished jobs older than 7 days
        $jobDir = Join-Path $state 'jobs'
        foreach ($f in @(Get-ChildItem -LiteralPath $jobDir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            $o = $null; try { $o = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { }
            if (-not $o -or $o.State -ne 'done') { continue }
            $when = $null
            foreach ($cand in $o.LastRun, $o.Created) { if ($cand) { try { $when = [datetime]$cand; break } catch { } } }
            if (-not $when) { $when = $f.LastWriteTime }
            if ($when -lt $now.AddDays(-7)) { & $rm $f.FullName 'jobs' }
        }
        # workers\<dir> untouched for 14 days. Only real directories under that
        # folder: the folder itself, the worker dir and anything inside it must
        # not be a reparse point (junction/symlink), so nothing outside is reached.
        $workDir = Join-Path $state 'workers'
        $wdItem = Get-Item -LiteralPath $workDir -Force -ErrorAction SilentlyContinue
        if ($wdItem -and $wdItem.PSIsContainer -and -not ($wdItem.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            foreach ($d in @(Get-ChildItem -LiteralPath $workDir -Directory -Force -ErrorAction SilentlyContinue)) {
                if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                $inner = @(Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue)
                if (@($inner | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count) { continue }
                $newest = $d.LastWriteTime
                foreach ($i in $inner) { if ($i.LastWriteTime -gt $newest) { $newest = $i.LastWriteTime } }
                if ($newest -lt $now.AddDays(-14)) {
                    if ($PSCmdlet.ShouldProcess($d.FullName, 'remove worker dir')) { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue }
                    $counts['workers']++
                }
            }
        }
        # transcripts.json entries whose shell is gone
        try {
            $reg = _ai-json-read $script:AiTranscriptFile
            $dead = @($reg.Keys | Where-Object { -not $alive.ContainsKey([int]$reg[$_].Pid) })
            if ($dead.Count) {
                if ($PSCmdlet.ShouldProcess("transcripts.json: $($dead -join ', ')", 'drop dead entries')) {
                    foreach ($k in $dead) { $reg.Remove($k) }
                    _ai-json-write $script:AiTranscriptFile $reg
                }
                $counts.transcripts = $dead.Count
            }
        } catch { }
    }
    $verb = if ($whatIf) { 'would remove' } else { 'removed' }
    $parts = @($counts.GetEnumerator() | ForEach-Object { "$($_.Value) $($_.Key)" })
    $total = ($counts.Values | Measure-Object -Sum).Sum
    if (-not $Quiet) { Write-Host ("clean: {0} {1} item{2} ({3})" -f $verb, $total, $(if ($total -ne 1) { 's' } else { '' }), ($parts -join ', ')) -ForegroundColor DarkGray }
    if ($PassThru) {
        $o = [ordered]@{ whatIf = [bool]$whatIf; total = [int]$total }
        foreach ($k in $counts.Keys) { $o[$k] = [int]$counts[$k] }
        return [pscustomobject]$o
    }
}

# ---------------------------------------------------------------------------
# remind / notes
# ---------------------------------------------------------------------------
# A reminder is a silent -Command timer whose command appends {at, text} to
# notes.json. Nothing is shown when it fires; the note waits until `notes` (or
# the opt-in prompt hook) reads it. No toast, no window, ever.

function Add-AiNote {
    <#.SYNOPSIS Queue a note now (what a reminder's job does when it fires).#>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Text, [datetime]$At = (Get-Date))
    $m = $null
    $owned = $false
    try {
        $m = New-Object System.Threading.Mutex($false, $script:AiNotesMutexName)
        try { $owned = $m.WaitOne(3000) }
        catch [System.Threading.AbandonedMutexException] { $owned = $true }   # previous owner died; we hold it now
        if (-not $owned) { Write-Warning 'Add-AiNote: notes are busy; note not queued.'; return }
        $dir = Split-Path -Parent $script:AiNotesFile
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir -ErrorAction SilentlyContinue | Out-Null }
        $l = @()
        if (Test-Path -LiteralPath $script:AiNotesFile) { try { $l = @(Get-Content -LiteralPath $script:AiNotesFile -Raw | ConvertFrom-Json) } catch { } }
        $l += [pscustomobject]@{ at = $At.ToString('o'); text = $Text }
        ConvertTo-Json -InputObject @($l) -AsArray -Depth 3 | Set-Content -LiteralPath $script:AiNotesFile -Encoding utf8
    } finally { if ($m) { if ($owned) { try { $m.ReleaseMutex() } catch { } }; $m.Dispose() } }
}

# The self-contained one-liner a reminder job runs: no module import, the text
# travels base64 so no quoting can break it. Mirrors Add-AiNote.
function _ai-note-append-command {
    param([string]$Text)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text))
    return ('& { $f = Join-Path $env:LOCALAPPDATA ''AIAgents\notes.json''; $t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(''' + $b64 + ''')); ' +
            '$m = New-Object System.Threading.Mutex($false, "Local\AIAgentsNotes-$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)"); ' +
            '$o = $false; try { $o = $m.WaitOne(3000) } catch [Threading.AbandonedMutexException] { $o = $true }; ' +
            'if (-not $o) { $m.Dispose(); return ''note not queued (notes busy)'' }; ' +
            'try { $l = @(); if (Test-Path -LiteralPath $f) { try { $l = @(Get-Content -LiteralPath $f -Raw | ConvertFrom-Json) } catch { } }; ' +
            '$l += [pscustomobject]@{ at = (Get-Date).ToString(''o''); text = $t }; ' +
            'ConvertTo-Json -InputObject @($l) -AsArray -Depth 3 | Set-Content -LiteralPath $f -Encoding utf8 } ' +
            'finally { try { $m.ReleaseMutex() } catch { }; $m.Dispose() }; ''note queued'' }')
}

# "5m" / "90" / "2h" -> interval; "09:30" / "tomorrow 07:00" / a datetime -> time.
function _ai-remind-kind {
    param([string]$When)
    $w = "$When".Trim()
    if ($w -match '^\d+\s*[smhd]?$') { return 'in' }
    if ($w -match '^(tomorrow\s+)?\d{1,2}:\d{2}(:\d{2})?$') { return 'at' }
    $dt = [datetime]::MinValue
    if ([datetime]::TryParse($w, [Globalization.CultureInfo]::CurrentCulture, [Globalization.DateTimeStyles]::None, [ref]$dt)) { return 'at' }
    throw "remind: '$When' is neither a delay (5m, 2h) nor a time (09:30, ""tomorrow 07:00"")"
}

function Add-AiReminder {
    <#
    .SYNOPSIS
      A silent reminder: after the delay (5m, 2h) or at the time (09:30,
      "tomorrow 07:00") the text is queued as a note. `aiagents notes` prints
      pending notes; Enable-AiPromptNotes shows them at the prompt. Nothing pops.
    .EXAMPLE
      Add-AiReminder 20m "stand up"
    .EXAMPLE
      aiagents remind "tomorrow 07:00" "check the nightly build"
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$When,
        [Parameter(Mandatory, Position = 1, ValueFromRemainingArguments)][string[]]$Text,
        [string]$Name
    )
    $txt = ($Text -join ' ').Trim()
    if (-not $txt) { throw 'remind: give a text' }
    $kind = _ai-remind-kind $When
    $short = if ($txt.Length -gt 24) { $txt.Substring(0, 21) + '...' } else { $txt }
    $tp = @{ Command = (_ai-note-append-command $txt); Name = $(if ($Name) { $Name } else { "remind: $short" }) }
    if ($kind -eq 'at') {
        if ((Get-Command New-AiTimer).Parameters.ContainsKey('At')) { $tp.At = $When }
        else {
            # older New-AiTimer: turn the clock time into a delay from now
            $w = "$When".Trim(); $tom = $false
            if ($w -match '^tomorrow\s+(.+)$') { $tom = $true; $w = $Matches[1] }
            $target = [datetime]::Parse($w)
            if ($tom) { $target = $target.AddDays(1) } elseif ($target -le (Get-Date)) { $target = $target.AddDays(1) }
            $tp.In = "$([int][Math]::Max(1, ($target - (Get-Date)).TotalSeconds))s"
        }
    } else { $tp.In = $When }
    $id = New-AiTimer @tp
    $job = _ai-job-load $id
    [pscustomobject]@{ ok = $true; id = $id; name = $(if ($job) { $job.Name } else { $tp.Name }); next = $(if ($job) { $job.NextRun } else { $null }); text = $txt }
}

function Get-AiNote {
    <#
    .SYNOPSIS
      Print pending reminder notes and clear them. -Keep leaves them queued,
      -Json prints a JSON array, -PassThru returns the objects, -Quiet prints
      nothing (for the prompt hook / machine use), -IfAny stays silent when
      there are none.
    #>
    [CmdletBinding()]
    param([switch]$Keep, [switch]$Json, [switch]$PassThru, [switch]$Quiet, [switch]$IfAny)
    $notes = @()
    $m = $null
    $owned = $false
    try {
        $m = New-Object System.Threading.Mutex($false, $script:AiNotesMutexName)
        try { $owned = $m.WaitOne(3000) }
        catch [System.Threading.AbandonedMutexException] { $owned = $true }   # previous owner died; we hold it now
        # Busy: read without clearing rather than race a writer and lose its note.
        if (-not $owned) { $Keep = $true }
        if (Test-Path -LiteralPath $script:AiNotesFile) {
            try { $notes = @(Get-Content -LiteralPath $script:AiNotesFile -Raw | ConvertFrom-Json) } catch { }
            if (-not $Keep) { Remove-Item -LiteralPath $script:AiNotesFile -Force -ErrorAction SilentlyContinue }
        }
    } finally { if ($m) { if ($owned) { try { $m.ReleaseMutex() } catch { } }; $m.Dispose() } }
    $notes = @($notes | Where-Object { $null -ne $_ })
    if ($Json) { if ($notes.Count) { return (ConvertTo-Json -InputObject $notes -AsArray -Depth 3) } else { return '[]' } }
    if (-not $Quiet) {
        if ($notes.Count) {
            foreach ($n in $notes) {
                $when = ''; try { $when = ([datetime]$n.at).ToString('ddd HH:mm') } catch { $when = "$($n.at)" }
                Write-Host ("  note {0}  " -f $when) -ForegroundColor DarkYellow -NoNewline
                Write-Host $n.text -ForegroundColor White
            }
        } elseif (-not $IfAny) { Write-Host '  no notes.' -ForegroundColor DarkGray }
    }
    if ($PassThru) { return $notes }
}

function Enable-AiPromptNotes {
    <#
    .SYNOPSIS
      Opt-in prompt hook: wraps the current prompt function so pending reminder
      notes print once, right above the next prompt. Cheap (one Test-Path per
      prompt). Disable-AiPromptNotes restores the original prompt.
    #>
    [CmdletBinding()] param()
    if ($global:AiPromptNotesOriginal) { return }
    $orig = Get-Command prompt -CommandType Function -ErrorAction SilentlyContinue
    $global:AiPromptNotesOriginal = if ($orig) { $orig.ScriptBlock } else { { "PS $($executionContext.SessionState.Path.CurrentLocation)$('>' * ($nestedPromptLevel + 1)) " } }
    $notesFile = $script:AiNotesFile
    $body = @"
    try { if (Test-Path -LiteralPath '$($notesFile -replace "'", "''")') { Get-AiNote -IfAny } } catch { }
    & `$global:AiPromptNotesOriginal
"@
    Set-Item -Path function:global:prompt -Value ([scriptblock]::Create($body))
}

function Disable-AiPromptNotes {
    <#.SYNOPSIS Undo Enable-AiPromptNotes.#>
    [CmdletBinding()] param()
    if (-not $global:AiPromptNotesOriginal) { return }
    Set-Item -Path function:global:prompt -Value $global:AiPromptNotesOriginal
    Remove-Variable -Name AiPromptNotesOriginal -Scope Global -ErrorAction SilentlyContinue
}

Set-Alias -Name watch  -Value Watch-AiCommand -Scope Global -Force
Set-Alias -Name top    -Value Show-AiTop      -Scope Global -Force
Set-Alias -Name tabs   -Value Show-AiTab      -Scope Global -Force
Set-Alias -Name remind -Value Add-AiReminder  -Scope Global -Force
Set-Alias -Name notes  -Value Get-AiNote      -Scope Global -Force
