#requires -Version 7.0
# ============================================================================
# AI tab - a terminal tab built for running AI CLIs
# ============================================================================
# Codex has no scriptable status line; Claude Code does; the next CLI will do
# something else again. So the agent view does not live inside any AI's TUI.
# It lives in a second Windows Terminal pane underneath the one running the AI.
# That puts it below the AI's text box for EVERY AI, because no AI has to
# cooperate - we changed the shell, not the CLI.
#
#   aitab                    open an AI tab (shell on top, agent panel below)
#   aitab "B2 Verification"  ...named, so every other view labels it that way
#   aitab -Launch work       ...and start an account alias (here `work`) in it straight away
#   aipanel                  open or reopen the footer below this pane
#
# The panel lines up the whole chain of command at full depth. An orchestrator
# that runs a sub-orchestrator that runs a supervisor that runs three workers
# is drawn as four levels, not flattened - and a script counts as a node just
# as much as a branded CLI does, because orchestrators are usually scripts.
#
# Beside it (or below it in a narrow pane) sits a separate usage box: every
# brand and every pool that meters itself - claude session and weekly, codex
# weekly, gpt-reserve, a second codex account - each with its own percentage,
# right-aligned, and time to reset. See usage.ps1 for where those come from.
# ============================================================================

$script:AiPaneDir = Join-Path $env:LOCALAPPDATA 'AIAgents\panes'

# _ai-clean (strips control characters from untrusted text) lives in src/accounts.ps1.

function _ai-panel-age {
    param([TimeSpan]$T)
    if ($T.TotalDays -ge 1) { return ('{0}d' -f [int]$T.TotalDays) }
    if ($T.TotalHours -ge 1) { return ('{0}h' -f [int]$T.TotalHours) }
    if ($T.TotalMinutes -ge 1) { return ('{0}m' -f [int]$T.TotalMinutes) }
    return ('{0}s' -f [int]$T.TotalSeconds)
}

# Write a row of coloured segments, optionally with a right-aligned cell.
# Segments are @{ t = text; c = colour }.
function _ai-row {
    param([object[]]$Segments, [string]$Right, [string]$RightColor = 'DarkGray', [int]$Width = 100)
    $Right = _ai-clean $Right
    $plain = ($Segments | ForEach-Object { _ai-clean $_.t }) -join ''
    foreach ($s in $Segments) {
        $t = _ai-clean $s.t
        if ($s.c) { Write-Host $t -ForegroundColor $s.c -NoNewline } else { Write-Host $t -NoNewline }
    }
    if ($Right) {
        $pad = $Width - $plain.Length - $Right.Length - 1
        if ($pad -lt 1) { $pad = 1 }
        Write-Host (' ' * $pad) -NoNewline
        Write-Host $Right -ForegroundColor $RightColor -NoNewline
    }
    Write-Host ''
}

# Which shell is this panel watching? The panel pane and the shell pane are
# siblings under Windows Terminal, so ancestry cannot link them - they are
# paired by the session id Start-AiTab stamps into $env:AI_TAB for both.
function _ai-panel-target {
    param([string]$SessionId, [int]$TimeoutSec = 30)
    if (-not $SessionId) {
        $t = Get-AiTab | Where-Object IsMine | Select-Object -First 1
        return $(if ($t) { $t.Pid } else { $PID })
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $hit = Get-AiTab | Where-Object { $_.Session -eq $SessionId -and $_.Pid -ne $PID } | Select-Object -First 1
        if ($hit) { return $hit.Pid }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

# Collapse the raw process subtree into a chain of command. A node is worth a
# line if it is a branded agent OR a script being interpreted (orchestrators,
# supervisors and managers are usually scripts). Everything else - plain
# shells, conhost, wrappers - is skipped, and its children re-attach to the
# nearest node that does count. Depth is the depth of THAT chain, so nesting is
# shown at its true level however many layers deep it goes.
function _ai-command-chain {
    param([object[]]$Subtree)

    $byPid = @{}
    foreach ($p in $Subtree) { $byPid[$p.Pid] = $p }

    # Rebuild parent links within the subtree from the process depths we were
    # given: a node's parent is the nearest preceding entry one level shallower.
    $nodes = @{}
    foreach ($p in $Subtree) {
        $isNode = ($p.Brand -and -not $p.IsHelper) -or
                  ($p.Label -match '\.(py|js|mjs|cjs|ts|vbs|rb|pl|ps1)$') -or
                  (-not $p.Brand -and -not $p.IsHelper -and $p.Name -notmatch '^(pwsh|powershell|cmd|conhost|openconsole|bash|sh)\.exe$')
        $nodes[$p.Pid] = $isNode
    }
    return $nodes
}

# Print one row of coloured segments, cut to a width, optionally padded out
# to it. Segments are @{ t = text; c = colour }.
function _ai-cell {
    param([object[]]$Segments, [int]$Width, [switch]$Pad)
    $left = $Width
    foreach ($s in $Segments) {
        if ($left -le 0) { break }
        $t = _ai-clean $s.t
        if ($t.Length -gt $left) { $t = $t.Substring(0, $left) }
        if ($s.c) { Write-Host $t -ForegroundColor $s.c -NoNewline } else { Write-Host $t -NoNewline }
        $left -= $t.Length
    }
    if ($Pad -and $left -gt 0) { Write-Host (' ' * $left) -NoNewline }
}

# The same cut for a captured frame: each row's segments trimmed so their text
# fits Width, extra segment keys (SessionId, Depth) kept.
function _ai-fit-rows {
    param([object[]]$Rows, [int]$Width)
    foreach ($row in $Rows) {
        $left = [Math]::Max(1, $Width)
        $out = [System.Collections.Generic.List[object]]::new()
        foreach ($s in @($row)) {
            if ($left -le 0) { break }
            $t = _ai-clean $s.t
            $copy = @{}; foreach ($k in $s.Keys) { $copy[$k] = $s[$k] }
            if ($t.Length -gt $left) { $t = $t.Substring(0, $left) }
            $copy.t = $t
            $out.Add($copy)
            $left -= $t.Length
        }
        ,$out.ToArray()
    }
}

# Every live descendant of Root in the current snapshot, as a pid set. A child
# that predates its parent is a reused pid, not a descendant.
function _ai-descendant-pids {
    param([int]$Root)
    $map = @{}; $kids = @{}
    foreach ($p in @($script:AiLastProcs)) {
        if (-not $p) { continue }
        $map[[int]$p.ProcessId] = $p; $up = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
        $kids[$up].Add($p)
    }
    $set = @{}
    $queue = [System.Collections.Generic.Queue[int]]::new(); $queue.Enqueue($Root)
    while ($queue.Count) {
        $id = $queue.Dequeue(); $parent = $map[$id]
        foreach ($c in @($kids[$id])) {
            if (-not $c) { continue }
            $cid = [int]$c.ProcessId
            if ($cid -le 4 -or $set.ContainsKey($cid)) { continue }
            if ($parent -and $parent.CreationDate -and $c.CreationDate -and $c.CreationDate -lt $parent.CreationDate) { continue }
            $set[$cid] = $true; $queue.Enqueue($cid)
        }
    }
    return $set
}

# parent: roots are agents whose launcher is not in the group; children sit
# under their parent at any depth. Same row shape as the tab's own section.
function _ai-group-rows {
    param([object[]]$Members, [int[]]$New = @(), [switch]$Flat)
    $rows = [System.Collections.Generic.List[object]]::new()
    $inGroup = @{}
    foreach ($m in $Members) { $inGroup[$m.Pid] = $true }
    # Sort once by start time and index children by parent, so the walk below
    # never filters or sorts again (it used to, at every level of every group).
    $children = @{}
    $roots = [System.Collections.Generic.List[object]]::new()
    foreach ($m in @($Members | Sort-Object Started)) {
        if ($Flat -or -not $m.Under -or -not $inGroup.ContainsKey($m.Under.Pid)) { $roots.Add($m); continue }
        $up = $m.Under.Pid
        if (-not $children.ContainsKey($up)) { $children[$up] = [System.Collections.Generic.List[object]]::new() }
        $children[$up].Add($m)
    }
    $done = @{}
    $emit = {
        param($a, [int]$depth)
        if ($done.ContainsKey($a.Pid)) { return }
        $done[$a.Pid] = $true
        $segs = @(@{ t = '    ' + ('  ' * $depth) })
        if ($depth -gt 0) { $segs += @{ t = '`- '; c = 'DarkGray' } }
        $segs += @{ t = (('{0,-11}' -f $a.Brand) + ' '); c = $(if ($a.Color) { $a.Color } else { 'White' }) }
        $segs += @{ t = ('{0,-7}' -f $a.Pid); c = 'Gray' }
        if ($a.Model) { $segs += @{ t = ('{0,-16}' -f $a.Model); c = 'White' } }
        $segs += @{ t = ('{0,4}' -f (_ai-panel-age $a.Age)); c = 'DarkGray' }
        if ($a.Origin -ne 'tty') { $segs += @{ t = "  $($a.Origin)"; c = 'DarkYellow' } }
        if ($a.Via) { $segs += @{ t = "  via $($a.Via)"; c = 'DarkYellow' } }
        if ($a.Descendants -gt 0) { $segs += @{ t = "  +$($a.Descendants) procs"; c = 'DarkGray' } }
        if ($a.Under -and -not $inGroup.ContainsKey($a.Under.Pid)) { $segs += @{ t = "  child of $($a.Under.Brand) $($a.Under.Pid)"; c = 'DarkGray' } }
        if ($a.Orphan) { $segs += @{ t = "  ORPHAN " + $(if ($a.OrphanOf) { "was child of $($a.OrphanOf)" } else { "parent $($a.ParentPid) exited" }); c = 'Red' } }
        if ($a.Stuck) { $segs += @{ t = "  UNKILLABLE $($a.Name): stuck exiting in the kernel; only a reboot clears it"; c = 'Red' } }
        if ($a.IsSelfChain) { $segs += @{ t = '  <- this session'; c = 'DarkGreen' } }
        if ($a.Pid -in $New) { $segs += @{ t = '  NEW'; c = 'Green' } }
        $rows.Add($segs)
        if (-not $Flat -and $children.ContainsKey($a.Pid)) {
            foreach ($c in $children[$a.Pid]) { & $emit $c ($depth + 1) }
        }
    }
    foreach ($r in $roots) { & $emit $r 0 }
    # The comma keeps the list intact: without it PowerShell unrolls the list
    # AND each row's segment array into the output stream, one word per line.
    return ,$rows
}

# Rows for a process subtree drawn as a chain of command: branded agents and
# script interpreters are nodes at their true depth; each node's own runtime
# helpers roll up into a count. Used for the tab's own section and for every
# other group alike, so a launcher's orchestrators line up the same way.
function _ai-chain-rows {
    param([object[]]$Subtree, [int[]]$New = @(), [int]$Indent = 4)
    $rows = [System.Collections.Generic.List[object]]::new()
    $isNode = _ai-command-chain -Subtree $Subtree
    $chainNodes = @($Subtree | Where-Object { $isNode[$_.Pid] })
    if (-not $chainNodes) { return ,$rows }

    $byPidSub = @{}; foreach ($x in $Subtree) { $byPidSub[$x.Pid] = $x }
    $nodeSet = @{}; foreach ($n in $chainNodes) { $nodeSet[$n.Pid] = $true }
    $chainParent = {
        param($x)
        $cur = $x.ParentPid
        $visited = @{}
        while ($cur -and $byPidSub.ContainsKey($cur) -and -not $visited.ContainsKey($cur)) {
            $visited[$cur] = $true
            if ($nodeSet.ContainsKey($cur)) { return $cur }
            $cur = $byPidSub[$cur].ParentPid
        }
        return 0
    }
    # One sort, shallowest first (so a parent's depth is known before its
    # children's), which is also the order children are listed under a parent.
    $byDepth = @($chainNodes | Sort-Object Depth, Pid)
    $chainDepth = @{}; $parentOf = @{}
    $kidsOf = @{}
    foreach ($n in $byDepth) {
        $pp = & $chainParent $n
        $parentOf[$n.Pid] = $pp
        $chainDepth[$n.Pid] = if ($pp -and $chainDepth.ContainsKey($pp)) { $chainDepth[$pp] + 1 } else { 0 }
        if (-not $kidsOf.ContainsKey($pp)) { $kidsOf[$pp] = [System.Collections.Generic.List[object]]::new() }
        $kidsOf[$pp].Add($n)
    }
    $helperCount = @{}
    foreach ($h in @($Subtree | Where-Object { -not $isNode[$_.Pid] -and $_.IsHelper })) {
        $owner = & $chainParent $h
        if ($owner) { $helperCount[$owner] = 1 + ($helperCount[$owner] ?? 0) }
    }
    $ordered = [System.Collections.Generic.List[object]]::new()
    $visit = {
        param($pid0)
        if (-not $kidsOf.ContainsKey($pid0)) { return }
        foreach ($c in $kidsOf[$pid0]) { $ordered.Add($c); & $visit $c.Pid }
    }
    & $visit 0
    $pad = ' ' * $Indent
    foreach ($n in $ordered) {
        $d = $chainDepth[$n.Pid]
        $segs = @(@{ t = $pad + ('  ' * $d) })
        if ($d -gt 0) { $segs += @{ t = '`- '; c = 'DarkGray' } }
        $segs += @{ t = (('{0,-11}' -f $n.Label) + ' '); c = ($n.Brand ? $n.Color : 'White') }
        $segs += @{ t = ('{0,-7}' -f $n.Pid); c = 'Gray' }
        if ($n.Model) { $segs += @{ t = ('{0,-16}' -f $n.Model); c = 'White' } }
        $segs += @{ t = ('{0,4}' -f (_ai-panel-age $n.Age)); c = 'DarkGray' }
        if (-not $n.Brand -and $n.Label -match '\.(py|js|mjs|cjs|ts|vbs|rb|pl|ps1)$') { $segs += @{ t = '  orch'; c = 'DarkCyan' } }
        $hc = $helperCount[$n.Pid]
        if ($hc) { $segs += @{ t = "  +$hc runtime"; c = 'DarkGray' } }
        if ($n.Pid -in $New) { $segs += @{ t = '  NEW'; c = 'Green' } }
        $rows.Add($segs)
    }
    return ,$rows
}

function Show-AiPanel {
    <#
    .SYNOPSIS
      Live agent panel for an AI tab. Left: this tab's chain of command at full
      depth, then every other tab, categorised. Right: a separate usage box -
      every brand and every pool with its own meter, percentages right-aligned.
    .PARAMETER SessionId
      Pairs this panel with its sibling shell pane. Set by Start-AiTab.
    .PARAMETER Interval
      Refresh seconds (default 2).
    .PARAMETER Once
      Render a single frame and return.
    .PARAMETER TabPid
      Watch this shell instead of resolving one from -SessionId.
    .PARAMETER NoOthers
      Hide the other AI tabs from the panel.
    .PARAMETER NoUsage
      Hide the usage box.
    .PARAMETER Mode
      Choose Live (default), which refreshes the panel, or Log, which prints
      a snapshot and exits.
    #>
    [CmdletBinding()]
    param(
        [string]$SessionId,
        [int]$Interval = 2,
        [switch]$NoOthers,
        [switch]$NoUsage,
        [switch]$Once,
        [int]$TabPid = 0,
        # Live as long as the tab's shell lives, then exit 0 so the pane closes
        # itself (Windows Terminal closes a pane on a clean exit). This is how
        # the auto-panel gets out of the way when the tab is closed.
        [switch]$ExitWithTab,
        # Live: clear and redraw every tick (agentsw). Log: append a snapshot
        # only when something changes - an agent appears or leaves, an orphan,
        # a usage percentage moves. Nothing is ever cleared, so the terminal's
        # own scrollbar works and holds history; the newest snapshot is at the
        # bottom. The auto-panel uses Log.
        [ValidateSet('Live', 'Log')][string]$Mode = 'Live'
    )
    # A Log panel only prints on change, so it need not look often. Every
    # open tab runs one; at 2s each they add up to a constant load on WMI.
    if ($Mode -eq 'Log' -and -not $PSBoundParameters.ContainsKey('Interval')) { $Interval = 15 }

    $target = if ($TabPid) { $TabPid } else { _ai-panel-target -SessionId $SessionId }
    if (-not $target) {
        Write-Host "AI panel: no shell pane registered for session $(_ai-clean $SessionId)" -ForegroundColor Red
        return
    }

    # Register so a second launcher in the same tab does not open a second panel.
    $reg = $null
    if ($ExitWithTab) {
        if (-not (Test-Path -LiteralPath $script:AiPanelRegDir)) { New-Item -ItemType Directory -Force -Path $script:AiPanelRegDir | Out-Null }
        $reg = Join-Path $script:AiPanelRegDir "$target.json"
        _ai-json-write -Path $reg -Data @{ PanelPid = $PID; TabPid = $target; At = (Get-Date).ToString('o') }
    }

    # Everything a frame needs, and everything it remembers between frames,
    # lives in this one bag. A code reload swaps the function that draws frames
    # (_ai-panel-frame); the state it draws from stays here, so a reload never
    # stacks another Show-AiPanel on top of this one holding its own copy.
    $st = @{
        Target = $target; Mode = $Mode; Once = [bool]$Once; NoOthers = [bool]$NoOthers; NoUsage = [bool]$NoUsage
        Known = @{}; First = $true; LastShape = $null; LastPrint = $null
        # Log mode appends and never clears, so a print per tick reads like text
        # being typed at you. Only ever print on a real structural change (a group,
        # a top-level session, or an orphan appears/leaves), and never more often
        # than this many seconds - so a busy fleet cannot make it flood.
        LogMinGapSec = 15
    }
    $srcDir = $PSScriptRoot
    $manifest = Join-Path (Split-Path -Parent $srcDir) 'AIAgents.psd1'
    # Import-Module -Force replaces the module. This invocation of Show-AiPanel
    # keeps running the OLD code, and the old module's private helpers are gone
    # the moment it is removed - so every call from this loop into the toolkit
    # goes through the module as it is NOW. That is what makes new code take
    # effect on the next tick without re-entering Show-AiPanel.
    $modName = try { $MyInvocation.MyCommand.Module.Name } catch { $null }
    $call = {
        param([string]$Fn, [hashtable]$Params = @{})
        $m = if ($modName) { Get-Module -Name $modName | Select-Object -Last 1 }
        if ($m) { & $m { param($f, $q) & $f @q } $Fn $Params } else { & $Fn @Params }
    }
    # Hot reload is checked about every 20s (every 10th tick at the default
    # interval), by one pass over the source dir - not a sort of it every tick.
    $codeStamp = & $call '_ai-src-newest' @{ Dir = $srcDir }
    $reloadEvery = [Math]::Max(1, [int][Math]::Ceiling(20 / [Math]::Max(1, $Interval)))
    # The tab shell's start time, so a reused pid cannot keep the panel alive
    # after its tab is long gone.
    $tabStart = try { (Get-Process -Id $target -ErrorAction Stop).StartTime } catch { $null }
    $tick = 0
    # Stop files are per panel process, so stopping one of two panels on a tab
    # cannot take the other with it. The old shared name is honoured too.
    $stopFile = if ($reg) { $reg -replace '\.json$', ".$PID.stop" } else { $null }
    $stopAny  = if ($reg) { $reg -replace '\.json$', '.stop' } else { $null }
    # Only ever remove the registry entry if it is OURS - another panel may
    # have registered since (a duplicate we are being asked to yield to).
    $releaseReg = {
        if (-not $reg) { return }
        try { $o = & $call '_ai-json-read' @{ Path = $reg }; if ([int]($o.PanelPid ?? 0) -eq $PID) { Remove-Item -LiteralPath $reg -Force -ErrorAction SilentlyContinue } } catch { }
    }
    # Delete this panel's own generated script, so a dead tab's script can never
    # linger and be relaunched to stream a tab that no longer exists.
    $selfScript = Join-Path $script:AiPaneDir "tab-$target-panel.ps1"
    $cleanExit = { & $releaseReg; try { if (Test-Path -LiteralPath $selfScript) { Remove-Item -LiteralPath $selfScript -Force -ErrorAction SilentlyContinue } } catch { } }
    try {
        while ($true) {
            $tick++
            if ($ExitWithTab) {
                $tabProc = Get-Process -Id $target -ErrorAction SilentlyContinue
                $gone = -not $tabProc
                if (-not $gone -and $tabStart) { try { if ($tabProc.StartTime -ne $tabStart) { $gone = $true } } catch { } }
                if ($gone) { & $cleanExit; exit 0 }
            }
            # Asked to leave (Stop-AiPanel writes this): exit 0 so the pane closes.
            if ($stopFile -and ((Test-Path -LiteralPath $stopFile) -or (Test-Path -LiteralPath $stopAny))) {
                Remove-Item -LiteralPath $stopFile, $stopAny -Force -ErrorAction SilentlyContinue
                & $cleanExit
                exit 0
            }
            # New code on disk: reload the module and carry on with this same
            # loop and state - the next frame is drawn by the new code.
            if ($ExitWithTab -and ($tick % $reloadEvery) -eq 0) {
                $newest = & $call '_ai-src-newest' @{ Dir = $srcDir }
                # A file younger than 3s may be mid-edit (or one of several); leave it for the next check.
                if ($newest -gt $codeStamp -and ((Get-Date) - $newest).TotalSeconds -ge 3) {
                    $codeStamp = $newest
                    Import-Module $manifest -DisableNameChecking -Global -Force -ErrorAction SilentlyContinue
                    Write-Host '  (panel reloaded new code)' -ForegroundColor DarkGray
                    continue
                }
            }
            try {
                & $call '_ai-panel-frame' @{ State = $st }
                $st.LastError = $null
            } catch {
                $message = $_.Exception.Message
                if ($message -ne $st.LastError) {
                    Write-Host "  footer refresh failed; retrying: $(_ai-clean $message)" -ForegroundColor DarkYellow
                    $st.LastError = $message
                }
            }
            if ($Once) { return }
            Start-Sleep -Seconds $Interval
        }
    } finally {
        if ($reg) { & $releaseReg }
        if (-not $Once) { Write-Host 'panel stopped.' -ForegroundColor DarkGray }
    }
}

# Newest LastWriteTime among the source files, in one pass.
function _ai-src-newest {
    param([string]$Dir)
    $max = [datetime]::MinValue
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Filter '*.ps1' -ErrorAction SilentlyContinue)) {
        if ($f.LastWriteTime -gt $max) { $max = $f.LastWriteTime }
    }
    return $max
}

# The agent list for a frame. Every open tab runs a panel; with the shared
# snapshot (Get-AiAgent -Cached) they read one fleet-wide enumeration instead
# of each doing their own. Older agents.ps1 without it is used as is.
function _ai-panel-agents {
    $cmd = Get-Command Get-AiAgent -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Parameters.ContainsKey('Cached')) {
        if ($cmd.Parameters.ContainsKey('MaxAgeSec')) { return ,@(Get-AiAgent -Cached -MaxAgeSec 15) }
        return ,@(Get-AiAgent -Cached)
    }
    return ,@(Get-AiAgent)
}

# Process subtrees for every root a frame draws (the tab, then each group's
# root), from ONE process snapshot. Get-AiTabProcess reuses the snapshot
# Get-AiAgent took if it is under 4s old and walks the process table itself
# otherwise - once per call, so a frame with N groups could cost N walks, and a
# cached agent list takes no snapshot at all. So: make sure there is a fresh
# snapshot once, then hand every root to Get-AiTabProcess while it is fresh.
function _ai-panel-subtrees {
    param([int[]]$Roots)
    $fresh = $script:AiLastProcs -and $script:AiLastProcsAt -and ((Get-Date) - $script:AiLastProcsAt).TotalSeconds -lt 3
    if (-not $fresh) {
        try { $script:AiLastProcs = Get-AiProcessSnapshot; $script:AiLastProcsAt = Get-Date } catch { }
    }
    $out = @{}
    $map=@{};$kids=@{}
    foreach($p in $script:AiLastProcs){
        $map[[int]$p.ProcessId]=$p;$up=[int]$p.ParentProcessId
        if(-not $kids.ContainsKey($up)){$kids[$up]=[Collections.Generic.List[object]]::new()}
        $kids[$up].Add($p)
    }
    $index=@{Map=$map;Kids=$kids}
    foreach ($r in $Roots) {
        if (-not $r -or $out.ContainsKey($r)) { continue }
        # One frame, one snapshot: keep it current for the whole batch, however
        # long a big fleet takes to walk.
        if ($script:AiLastProcs) { $script:AiLastProcsAt = Get-Date }
        $out[$r] = @(Get-AiTabProcess -TabPid $r -ProcessIndex $index)
    }
    return $out
}

# One frame of the panel: gather, shape, decide whether to print, draw. Its
# only memory is $State, so Show-AiPanel can swap this function for a newer one
# mid-run. Everything else - the process snapshot, the agent list, the rows -
# is local and dies with the call, which keeps a panel that runs for days from
# holding on to old snapshots.
function _ai-panel-shape {
    param([object[]]$Agents, $UsageGrid, [object[]]$Sessions)
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($a in @($Agents | Sort-Object Pid)) {
        $parent = if ($a.Under) { $a.Under.Pid } else { '' }
        $parts.Add("a:$($a.Pid):${parent}:$($a.TabPid):$($a.Brand):$($a.Model):$($a.For):$($a.Orphan)")
    }
    foreach ($s in @($Sessions | Sort-Object Id)) {
        $parts.Add("s:$($s.Id):$($s.ParentId):$($s.State):$($s.Name):$($s.Model)")
    }
    foreach ($s in @($UsageGrid.Subscriptions)) {
        $parts.Add("u:$($s.Provider):$($s.SessionPct):$($s.SessionLeft):$($s.WeeklyPct):$($s.WeeklyLeft):$($s.Active)")
        foreach ($p in @($s.Pools)) { $parts.Add("p:$($s.Provider):$($p.Name):$($p.Pct):$($p.Left):$($p.Note)") }
    }
    return ($parts -join '|')
}

function _ai-panel-frame {
    param([hashtable]$State)
    $st = $State
    $target = $st.Target; $Mode = $st.Mode; $Once = $st.Once; $NoOthers = $st.NoOthers; $NoUsage = $st.NoUsage
    $first = $st.First; $known = $st.Known
    # One enumeration serves both the heading (this tab's resolved name -
    # session name, thread name, tabname, whichever applies) and the
    # "elsewhere" list.
    $all = _ai-panel-agents
    $tabName = ($all | Where-Object { $_.TabPid -eq $target } | Select-Object -First 1).TabName
    if (-not $tabName) { $tabName = (Get-AiTab | Where-Object Pid -eq $target | Select-Object -First 1).Name }
    if (-not $tabName) { $tabName = "pwsh $target" }

    # All mode (the app's footer): the target is only the owner whose lifetime
    # the feed follows. Left is the target's whole process tree grouped by tab
    # shell, All is every AI session on the machine; there is no "this tab".
    $allMode = [bool]$st.All
    $others = if ($allMode) { @($all) } elseif ($NoOthers) { @() } else { @($all | Where-Object { $_.TabPid -ne $target }) }
    foreach($brand in @($all.Brand | Sort-Object -Unique)){if($brand -and $brand -notin @('claude','codex')){Register-AiSubscription -Provider $brand}}
    $usageGrid = if ($NoUsage) { $null } elseif ($Once) { Get-AiUsageGrid } else { Get-AiUsageGrid -Async }

    # Session-state rows (per tab) feed the sections and the Log shape key.
    $sessionStates = if (Get-Command Get-AiSessionState -ErrorAction SilentlyContinue) { @(Get-AiSessionState) } else { @() }

    # The other groups: other tabs by name, then launchers of detached work.
    # Each is drawn as the chain of command under its root - the tab shell, or
    # for detached work the outermost launcher (the .vbs, the top orchestrator)
    # - so all the roots are collected first and their subtrees come from one
    # process snapshot, not one walk per group.
    $rest = @($others | Where-Object { -not $_.Orphan })
    $groups = @($rest | Group-Object { $_.For })
    $ordered = @($groups | Where-Object { $_.Group[0].TabPid } | Sort-Object Name) +
               @($groups | Where-Object { -not $_.Group[0].TabPid } | Sort-Object Name)
    $rootOf = @{}
    $roots = [System.Collections.Generic.List[int]]::new()
    $appGroups = @(); $appTabs = @()
    if ($allMode) {
        # A fresh snapshot first: the owner's descendants decide the app's groups.
        [void](_ai-panel-subtrees -Roots @())
        $desc = _ai-descendant-pids -Root $target
        $appGroups = @($all | Where-Object { $desc.ContainsKey([int]$_.Pid) } |
                       Group-Object { if ($desc.ContainsKey([int]$_.TabPid)) { [int]$_.TabPid } else { 0 } })
        $appTabs = @($appGroups | ForEach-Object { [int]$_.Name } | Where-Object { $_ })
        foreach ($s in $sessionStates) { if ($desc.ContainsKey([int]$s.TabPid) -and [int]$s.TabPid -notin $appTabs) { $appTabs += [int]$s.TabPid } }
        foreach ($t in $appTabs) { $roots.Add($t) }
    } else { $roots.Add([int]$target) }
    foreach ($g in $ordered) {
        $detached = -not $g.Group[0].TabPid
        $root = if ($detached) { ($g.Group | Where-Object LauncherPid | Select-Object -First 1).LauncherPid } else { $g.Group[0].TabPid }
        if ($root) { $rootOf[$g.Name] = [int]$root; $roots.Add([int]$root) }
    }
    $trees = _ai-panel-subtrees -Roots $roots.ToArray()
    $subtree = @(if (-not $allMode) { $trees[[int]$target] })

    $new = @(); $live = @{}
    foreach ($x in ($subtree + $others)) { $live[$x.Pid] = $true; if (-not $known.ContainsKey($x.Pid) -and -not $first) { $new += $x.Pid } }
    $st.Known = $live

    # Include worker and quota changes in the Log snapshot key. The previous
    # top-level-only key kept polling but never displayed those updates.
    $shape = _ai-panel-shape -Agents $all -UsageGrid $usageGrid -Sessions $sessionStates
    if ($Mode -eq 'Log' -and -not $Once) {
        $since = if ($st.LastPrint) { ((Get-Date) - $st.LastPrint).TotalSeconds } else { 1e9 }
        $shapeChanged = ($shape -ne $st.LastShape)
        # Print changes with a minimum gap so a busy fleet cannot flood the pane.
        if (-not $shapeChanged -or $since -lt $st.LogMinGapSec) { return }
    }
    $st.LastShape = $shape
    $st.LastPrint = Get-Date

    $width = if ($st.Capture) { [int]$st.Width } else { try { $Host.UI.RawUI.WindowSize.Width } catch { 100 } }
    $height = try { $Host.UI.RawUI.WindowSize.Height } catch { 20 }
    if ($Once -or $Mode -eq 'Log') { $height = [int]::MaxValue }
    if (-not $st.Capture -and -not $Once -and $Mode -eq 'Live') { try { Clear-Host } catch { } }
    if ($Mode -eq 'Log' -and -not $first) { Write-Host '' }   # blank line between snapshots

    # Layout: usage box beside the agents when there is room, below them
    # when the pane is narrow. Either way it is its own bordered region.
    $usageW = 42
    # All mode lays each section out on its own, at the full width.
    $sideBySide = (-not $NoUsage) -and ($width -ge 100) -and -not $allMode
    $leftW = if ($sideBySide) { $width - $usageW - 3 } else { $width }

    $rule = @(@{ t = '  ' + ('-' * [Math]::Max(4, $leftW - 4)); c = 'DarkGray' })
    # One section per group: heading, then the chain of command under its root
    # (resolved above), so orchestrators line up exactly as in the tab's own
    # section; flat rows when no root is known; then that tab's session rows.
    $section = {
        param([string]$Name, [int]$TabPid, [object[]]$Members, [int]$Root)
        $out = [System.Collections.Generic.List[object]]::new()
        $detached = -not $TabPid
        $out.Add($rule)
        $out.Add(@(
            @{ t = '  - '; c = 'DarkGray' }
            @{ t = $Name; c = ($detached ? 'Yellow' : 'White') }
            @{ t = $(if ($detached) { '  (no terminal)' } else { "  pwsh $TabPid" }); c = 'DarkGray' }
        ))
        $rows = @()
        if ($Root) { $rows = _ai-chain-rows -Subtree @($trees[$Root]) -New $new }
        if ($rows.Count -gt 0) { foreach ($row in $rows) { $out.Add($row) } }
        elseif ($Members) { foreach ($row in (_ai-group-rows -Members $Members -New $new)) { $out.Add($row) } }
        if ($TabPid) { foreach ($row in (Get-AiSessionRows -TabPid $TabPid -Sessions $sessionStates)) { $out.Add($row) } }
        return ,$out
    }
    $tabLabel = {
        param([int]$TabPid, [object[]]$Members)
        $n = ($Members | Where-Object TabName | Select-Object -First 1).TabName
        if (-not $n) { $n = (Get-AiTab | Where-Object Pid -eq $TabPid | Select-Object -First 1).Name }
        if (-not $n) { $n = "pwsh $TabPid" }
        $n
    }

    # ---- every group, in full ----------------------------------------
    # Tabs by name, then launchers of detached work, then orphans. In the
    # default mode these follow this tab's own section; in All mode they are
    # the All list (every AI session on the machine).
    $groupRows = [System.Collections.Generic.List[object]]::new()
    $covered = @{}
    foreach ($g in $ordered) {
        $tp = [int]$g.Group[0].TabPid
        if ($tp) { $covered[$tp] = $true }
        $root = if ($rootOf.ContainsKey($g.Name)) { $rootOf[$g.Name] } else { 0 }
        foreach ($row in (& $section $g.Name $tp $g.Group $root)) { $groupRows.Add($row) }
    }
    if ($allMode) {
        # Tabs that have session rows but no live agent process.
        foreach ($tp in @($sessionStates | ForEach-Object { [int]$_.TabPid } | Sort-Object -Unique)) {
            if ($tp -and -not $covered.ContainsKey($tp)) { foreach ($row in (& $section (& $tabLabel $tp @()) $tp @() 0)) { $groupRows.Add($row) } }
        }
    }
    $orphans = @($all | Where-Object Orphan)
    if ($orphans) {
        $groupRows.Add($rule)
        $stuckN = @($orphans | Where-Object Stuck).Count
        $groupRows.Add(@(@{ t = '  ! orphans'; c = 'Red' }, @{ t = "  parent process gone - $($orphans.Count - $stuckN) still running" + $(if ($stuckN) { ", $stuckN unkillable" } else { '' }); c = 'DarkGray' }))
        foreach ($row in (_ai-group-rows -Members $orphans -New $new -Flat)) { $groupRows.Add($row) }
    }

    # ---- LEFT: agents --------------------------------------------
    $L = [System.Collections.Generic.List[object]]::new()
    $A = $null
    if ($allMode) {
        # The owner's own sessions: its descendants, one section per tab shell.
        $L.Add(@(@{ t = '  this app'; c = 'Green' }, @{ t = "   $(Get-Date -Format 'HH:mm:ss')"; c = 'DarkGray' }))
        $byTab = @{}; foreach ($g in $appGroups) { $byTab[[int]$g.Name] = $g.Group }
        foreach ($tp in @($appTabs | Sort-Object { & $tabLabel $_ @($byTab[$_]) })) {
            foreach ($row in (& $section (& $tabLabel $tp @($byTab[$tp])) $tp @($byTab[$tp]) $tp)) { $L.Add($row) }
        }
        if ($byTab.ContainsKey(0)) { foreach ($row in (& $section 'app' 0 @($byTab[0]) 0)) { $L.Add($row) } }
        if (-not $appTabs -and -not $byTab.ContainsKey(0)) { $L.Add($rule); $L.Add(@(@{ t = '    nothing running in this app yet'; c = 'DarkGray' })) }
        $A = [System.Collections.Generic.List[object]]::new()
        $A.Add(@(@{ t = '  all AI sessions'; c = 'Green' }, @{ t = "   $(Get-Date -Format 'HH:mm:ss')"; c = 'DarkGray' }))
        if ($groupRows.Count -eq 0) { $A.Add($rule); $A.Add(@(@{ t = '    no AI sessions running'; c = 'DarkGray' })) }
        foreach ($row in $groupRows) { $A.Add($row) }
    } else {
        $L.Add(@(@{ t = '  agents - '; c = 'DarkGray' }, @{ t = $tabName; c = 'Green' }, @{ t = "   $(Get-Date -Format 'HH:mm:ss')"; c = 'DarkGray' }))
        $L.Add($rule)
        $chainRows = _ai-chain-rows -Subtree $subtree -New $new
        if ($chainRows.Count -eq 0) {
            $L.Add(@(@{ t = '    nothing running in this tab yet'; c = 'DarkGray' }))
        } else {
            foreach ($row in $chainRows) { $L.Add($row) }
        }
        foreach ($row in (Get-AiSessionRows -TabPid $target -Sessions $sessionStates)) { $L.Add($row) }
        foreach ($row in $groupRows) { $L.Add($row) }
    }

    # ---- RIGHT: usage box (one line per subscription; pools nested) --
    # Columns: a label column sized to the longest label (always ending in at
    # least one space; capped so the box fits its width, a longer label is cut
    # with an ellipsis), then session and weekly, 9 characters each. Notes and
    # pool numbers start in the session column, so every row type lines up.
    $R = [System.Collections.Generic.List[object]]::new()
    if (-not $NoUsage) {
        $boxW = if ($sideBySide) { $usageW } else { $width }
        $colW = 9
        $accounts = @(Get-AiAccount)
        $labels = @('usage')
        foreach ($s in @($usageGrid.Subscriptions)) {
            if (-not $s) { continue }
            $labels += (Get-AiAccountDisplay -Provider $s.Provider -Accounts $accounts)
            foreach ($p in $s.Pools) { $labels += "  $($p.Name)" }
        }
        $longest = ($labels | ForEach-Object { "$_".Length } | Measure-Object -Maximum).Maximum
        $labW = [Math]::Max(4, [Math]::Min($longest + 1, $boxW - 1 - 2 * $colW))
        $label = {
            param([string]$Text)
            if ($Text.Length -gt $labW - 1) { $Text = $Text.Substring(0, [Math]::Max(0, $labW - 2)) + [char]0x2026 }
            ' ' + $Text.PadRight($labW)
        }
        $R.Add(@(@{ t = ((& $label 'usage') + 'session'.PadRight($colW) + 'weekly'); c = 'DarkGray' }))
        $R.Add(@(@{ t = ' ' + ('-' * ($labW + 2 * $colW - 1)); c = 'DarkGray' }))
        if (-not $usageGrid -or -not $usageGrid.Subscriptions) {
            $R.Add(@(@{ t = ' no usage data yet'; c = 'DarkGray' }))
        } else {
            $pctCol = { param($p) if ($null -eq $p) { 'DarkGray' } elseif ($p -ge 95) { 'Red' } elseif ($p -ge 75) { 'Yellow' } else { 'Green' } }
            $pctText = { param($p) if ($null -eq $p) { '   -' } else { ('{0,3}%' -f $p) } }
            foreach ($s in $usageGrid.Subscriptions) {
                $prov = Get-AiAccountDisplay -Provider $s.Provider -Accounts $accounts
                # No numbers at all: say why, starting in the session column.
                if ($s.NoData -or $s.NoReader) {
                    $R.Add(@(
                        @{ t = (& $label $prov); c = 'DarkGray' }
                        @{ t = $(if ($s.NoReader) { 'no usage reader' } else { 'no data yet - run it once' }); c = 'DarkGray' }
                    ))
                } else {
                    $R.Add(@(
                        @{ t = (& $label $prov); c = $(if ($s.Active) { 'White' } else { 'DarkGray' }) }
                        @{ t = (& $pctText $s.SessionPct); c = (& $pctCol $s.SessionPct) }
                        @{ t = (' {0,-4}' -f $s.SessionLeft); c = 'DarkGray' }
                        @{ t = (& $pctText $s.WeeklyPct); c = (& $pctCol $s.WeeklyPct) }
                        @{ t = (' {0,-4}' -f $s.WeeklyLeft); c = 'DarkGray' }
                        @{ t = $(if (-not $s.Active) { ' unavailable' } else { '' }); c = 'DarkGray' }
                    ))
                }
                foreach ($p in $s.Pools) {
                    $R.Add(@(
                        @{ t = (& $label "  $($p.Name)"); c = 'DarkCyan' }
                        @{ t = (& $pctText $p.Pct); c = (& $pctCol $p.Pct) }
                        @{ t = (' {0,-4}' -f $(if ($p.Left) { "($($p.Left))" } else { '' })); c = 'DarkGray' }
                        @{ t = $(if ($p.Note) { $p.Note } else { '' }); c = 'DarkGreen' }
                    ))
                }
            }
            $age = $usageGrid.AgeSec
            if ($age -gt 300) { $R.Add(@(@{ t = (' data {0}m old, refreshing' -f [int]($age / 60)); c = 'DarkGray' })) }
        }
    }

    if ($st.Capture) {
        $st.First = $false
        # Every row is cut to the width it was laid out for, so a consumer never
        # has to wrap: Left at its column, Right at the usage box, All at Width.
        $frame = [ordered]@{
            Left = @(_ai-fit-rows -Rows $L -Width $leftW)
            Right = @(_ai-fit-rows -Rows $R -Width $(if ($sideBySide) { $usageW } else { $width }))
        }
        if ($allMode) { $frame.All = @(_ai-fit-rows -Rows $A -Width $width) }
        $frame.Sessions = $sessionStates; $frame.At = (Get-Date).ToString('o'); $frame.TabPid = $target; $frame.Width = $width
        return [pscustomobject]$frame
    }
    # ---- compose --------------------------------------------------
    # Log mode owns a scrollable Terminal pane. Print the whole snapshot so
    # agents below the short viewport remain reachable through its scrollbar.
    $rowsAvail = if ($st.Mode -eq 'Log') { $L.Count + $R.Count + 1 } else { $height - 1 }
    if ($sideBySide) {
        $n = [Math]::Min($rowsAvail, [Math]::Max($L.Count, $R.Count))
        for ($i = 0; $i -lt $n; $i++) {
            if ($i -lt $L.Count) { _ai-cell -Segments $L[$i] -Width $leftW -Pad } else { Write-Host (' ' * $leftW) -NoNewline }
            Write-Host ' | ' -ForegroundColor DarkGray -NoNewline
            if ($i -lt $R.Count) { _ai-cell -Segments $R[$i] -Width $usageW }
            Write-Host ''
        }
    } else {
        $n = 0
        foreach ($row in $L) { if ($n -ge $rowsAvail) { break }; _ai-cell -Segments $row -Width $width; Write-Host ''; $n++ }
        if ($R.Count -and $n -lt $rowsAvail) {
            Write-Host ''; $n++
            foreach ($row in $R) { if ($n -ge $rowsAvail) { break }; _ai-cell -Segments $row -Width $width; Write-Host ''; $n++ }
        }
    }

    $st.First = $false
    # Nothing from this frame is wanted until the next one takes its own. The
    # locals ($all, $trees, $subtree, the rows) die with this call; the process
    # snapshot Get-AiAgent parked for Get-AiTabProcess is module state, and
    # would otherwise sit there - every process on the machine - between frames.
    $all = $null; $others = $null; $trees = $null; $subtree = $null; $L = $null; $R = $null
    $script:AiLastProcs = $null
}

function Start-AiTab {
    <#
    .SYNOPSIS
      Open an AI PowerShell tab in the existing terminal window.
    .PARAMETER Name
      Tab name (default AI).
    .PARAMETER Launch
      PowerShell command to run in the new tab. Treat this input as trusted.
    .PARAMETER PanelSize
      Fraction of the terminal height for the panel, from 0 to 1 (default 0).
    .PARAMETER Admin
      Open the new tab with administrator privileges.
    #>
    [CmdletBinding()]
    param([Parameter(Position=0)][string]$Name = 'AI', [string]$Launch, [double]$PanelSize = 0, [switch]$Admin)
    if ($PSBoundParameters.ContainsKey('Admin')) { Start-AiShell -Name $Name -Launch $Launch -PanelSize $PanelSize -Admin:$Admin }
    else { Start-AiShell -Name $Name -Launch $Launch -PanelSize $PanelSize }
}

# ============================================================================
# Native Windows Terminal footer pane
# ============================================================================
# The native shell owns one footer pane. AI launch commands never create panes;
# the profile initializes one on startup, and aipanel can reopen it explicitly.

$script:AiPanelRegDir = Join-Path $env:LOCALAPPDATA 'AIAgents\panels'

function _ai-config-panel-size {
    try {
        $cfg = _ai-json-read -Path (Join-Path $env:LOCALAPPDATA 'AIAgents\config.json')
        if ($null -ne $cfg.panelSize) { $v = [double]$cfg.panelSize; if ($v -gt 0.05 -and $v -lt 0.9) { return $v } }
    } catch { }
    return 0.2
}

function _ai-split-current-pane {
    param([string]$Executable, [string]$Size, [string]$Pwsh, [string]$Panel, [string]$TabColor, [string]$Profile, [string]$Node, [int]$TabPid, [string]$TabToken)
    # wt.exe must inherit this pane's Terminal context. The former detached
    # ProcessStartInfo returned 0 without attaching a pane to the current tab.
    # TabColor is optional: without it the footer profile's own tabColor shows.
    $color = @(if ($TabColor) { '--tabColor'; $TabColor })
    if ($Node -and $TabToken) {
        & $Executable -w 0 split-pane -H --size $Size --profile $Profile @color $Node $Panel --tab-token $TabToken
    } elseif ($Node) {
        & $Executable -w 0 split-pane -H --size $Size --profile $Profile @color $Node $Panel --tab-pid $TabPid
    } else {
        & $Executable -w 0 split-pane -H --size $Size --profile $Profile @color $Pwsh -NoProfile -NoLogo -File $Panel
    }
    if ($LASTEXITCODE -ne 0) { throw "split-pane failed ($LASTEXITCODE)" }
    Start-Sleep -Milliseconds 300
    & $Executable -w 0 move-focus up
    if ($LASTEXITCODE -ne 0) { throw "move-focus failed ($LASTEXITCODE)" }
}

function _ai-invoke-terminal-args {
    param([string]$Executable, [string[]]$Arguments)
    # Existing-window commands need the caller's Terminal context. wt.exe is a
    # GUI launcher, so this does not create a separate console window.
    & $Executable @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Windows Terminal launch failed ($LASTEXITCODE)." }
}

# wt.exe -w 0 split-pane splits whichever pane has focus in the active window,
# not the pane that ran it. A footer requested while another tab is in front
# (tabs starting together, or the owner switching tabs during startup) lands in
# that tab, and several footers stack there, each with its own scroll rail. So
# a shell asks for its footer only while its own tab is the selected tab of the
# foreground Terminal window. A tab is known by its title; when that title is
# not unique in the window it is swapped for a token for a moment to prove it.
function _ai-own-tab-in-front {
    if (-not ('AIAgents.Foreground' -as [type])) {
        Add-Type -Namespace AIAgents -Name Foreground -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();'
    }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $ae = [Windows.Automation.AutomationElement]
    $read = {
        $h = [AIAgents.Foreground]::GetForegroundWindow()
        if ($h -eq [IntPtr]::Zero) { return $null }
        $w = $ae::FromHandle($h)
        if ($w.Current.ClassName -ne 'CASCADIA_HOSTING_WINDOW_CLASS') { return $null }
        $cond = [Windows.Automation.PropertyCondition]::new($ae::ControlTypeProperty, [Windows.Automation.ControlType]::TabItem)
        $names = [Collections.Generic.List[string]]::new(); $selected = $null
        foreach ($t in $w.FindAll([Windows.Automation.TreeScope]::Descendants, $cond)) {
            $names.Add($t.Current.Name)
            $p = $null
            if ($t.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern, [ref]$p) -and $p.Current.IsSelected) { $selected = $t.Current.Name }
        }
        [pscustomobject]@{ Selected = $selected; Names = $names }
    }
    try {
        $title = [Console]::Title
        $s = & $read
        if (-not $s -or $s.Selected -ne $title) { return $false }
        if (@($s.Names | Where-Object { $_ -eq $title }).Count -eq 1) { return $true }
        $token = 'ai-footer-' + [guid]::NewGuid().ToString('n')
        try {
            [Console]::Title = $token
            foreach ($i in 1..10) {
                Start-Sleep -Milliseconds 50
                $s = & $read
                if ($s -and $s.Selected -eq $token) { return $true }
            }
            return $false
        } finally { [Console]::Title = $title }
    } catch { return $false }
}

# Waits on a thread of this shell (so it also works while an AI CLI holds the
# prompt) until this tab is in front, then splits once. The thread ends with
# the split or with the shell; it starts no process until the split itself.
function _ai-footer-when-focused {
    param([string]$Executable, [string]$Size, [string]$Panel, [string]$TabColor, [string]$Profile, [string]$Node, [int]$TabPid, [string]$TabToken)
    if ($script:AiFooterWaiter -and -not $script:AiFooterWaiter.Handle.IsCompleted) { return }
    $split = @{}
    foreach ($k in $PSBoundParameters.Keys) { $split[$k] = $PSBoundParameters[$k] }
    $fns = @{
        '_ai-own-tab-in-front'  = "${function:_ai-own-tab-in-front}"
        '_ai-split-current-pane' = "${function:_ai-split-current-pane}"
    }
    $log = Join-Path $env:LOCALAPPDATA 'AIAgents\footer-errors.log'
    $ps = [powershell]::Create()
    $null = $ps.AddScript({
        param($Fns, $Split, $Log)
        foreach ($f in $Fns.GetEnumerator()) { Set-Item -Path "function:$($f.Key)" -Value ([scriptblock]::Create($f.Value)) }
        try {
            while (-not (_ai-own-tab-in-front)) { Start-Sleep -Milliseconds 1500 }
            _ai-split-current-pane @Split
        } catch {
            try { Add-Content -LiteralPath $Log -Value "$(Get-Date -Format o) footer split for tab $($Split.TabPid): $($_.Exception.Message)" -Encoding utf8 } catch { }
        }
    }).AddArgument($fns).AddArgument($split).AddArgument($log)
    $script:AiFooterWaiter = @{ Shell = $ps; Handle = $ps.BeginInvoke() }
}

# ---- tab colours -----------------------------------------------------------
# A tab's colour is its profile's tabColor and nothing else: light red for the
# Admin profile, teal for the normal one, never derived from focus or from what
# the shell happens to be running as. The footer pane is coloured to match the
# profile that launched the tab (WT_PROFILE_ID), so the tab does not flip when
# focus moves between the shell and the footer.
$script:AiTabColorNormal = '#00A899'
$script:AiTabColorAdmin  = '#E57373'
$script:AiAdminProfileGuid = '{a1a9e415-0000-4aa9-b100-a1a9e175ad00}'
$script:AiAdminProfileName = 'AI PowerShell (Admin)'

function _ai-wt-settings-text {
    # settings.json of the Terminal that hosts this shell; $null when unreadable.
    foreach ($rel in 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState', 'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState', 'Microsoft\Windows Terminal') {
        $p = Join-Path (Join-Path $env:LOCALAPPDATA $rel) 'settings.json'
        if (Test-Path -LiteralPath $p) { try { return [IO.File]::ReadAllText($p) } catch { } }
    }
    return $null
}

function _ai-json-strip-comments {
    # Removes // and /* */ comments (never inside strings) and trailing commas.
    param([string]$Text)
    $sb = [Text.StringBuilder]::new(); $i = 0; $n = $Text.Length
    while ($i -lt $n) {
        $c = $Text[$i]
        if ($c -eq '"') {
            [void]$sb.Append($c); $i++
            while ($i -lt $n) {
                $d = $Text[$i]; [void]$sb.Append($d); $i++
                if ($d -eq '\' -and $i -lt $n) { [void]$sb.Append($Text[$i]); $i++; continue }
                if ($d -eq '"') { break }
            }
        } elseif ($c -eq '/' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '/') {
            while ($i -lt $n -and $Text[$i] -ne "`n") { $i++ }
        } elseif ($c -eq '/' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '*') {
            $end = $Text.IndexOf('*/', $i + 2); $i = if ($end -lt 0) { $n } else { $end + 2 }
        } else { [void]$sb.Append($c); $i++ }
    }
    return [regex]::Replace($sb.ToString(), ',(\s*[\]}])', '$1')
}

# Pure decision: which footer profile and --tabColor for a tab launched from
# the Terminal profile $ProfileId. TabColor $null = pass no --tabColor.
function _ai-footer-style {
    param([string]$ProfileId, [string]$SettingsText, [bool]$IsElevated, [switch]$Admin)
    $normal = 'AI PowerShell Footer'; $adminName = 'AI PowerShell Footer (Admin)'
    $byElevation = {
        if ($Admin -or $IsElevated) { @{ TabColor = $script:AiTabColorAdmin; Profile = $adminName; Source = 'elevation' } }
        else { @{ TabColor = $script:AiTabColorNormal; Profile = $normal; Source = 'elevation' } }
    }
    if (-not $ProfileId -or -not $SettingsText) { return (& $byElevation) }
    try {
        $settings = (_ai-json-strip-comments $SettingsText) | ConvertFrom-Json -ErrorAction Stop
        $list = if ($settings.profiles -is [array]) { @($settings.profiles) } else { @($settings.profiles.list) }
    } catch { return (& $byElevation) }
    $want = $ProfileId.Trim('{}').ToLowerInvariant()
    $hit = $list | Where-Object { $_.guid -and "$($_.guid)".Trim('{}').ToLowerInvariant() -eq $want } | Select-Object -First 1
    if (-not $hit) {
        return @{ TabColor = $null; Profile = $(if ($Admin) { $adminName } else { $normal }); Source = 'unknown' }
    }
    $isAdminProfile = $Admin -or $want -eq $script:AiAdminProfileGuid.Trim('{}') -or $hit.name -eq $script:AiAdminProfileName
    $color = if ($hit.tabColor) { "$($hit.tabColor)" } else { $null }
    return @{ TabColor = $color; Profile = $(if ($isAdminProfile) { $adminName } else { $normal }); Source = 'profile' }
}

# ---- tab token files ---------------------------------------------------------
# An elevated owner cannot be found by a non-elevated footer through its command
# line or Get-Process StartTime, so the owner states its identity in a file.
function _ai-tab-token-dir { Join-Path $env:LOCALAPPDATA 'AIAgents\tabs' }

function _ai-process-created {
    # CIM CreationDate as a round-trip string; readable across integrity levels.
    param([int]$ProcessId)
    $p = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p -and $p.CreationDate) { return ([datetime]$p.CreationDate).ToString('o') }
    return $null
}

function Write-AiTabTokenFile {
    [CmdletBinding()] param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Token)
    $dir = _ai-tab-token-dir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter 'token-*.json' -ErrorAction SilentlyContinue)) {
        try {
            # Another shell may delete the file between enumeration and read; -ErrorAction Stop routes that into the catch.
            $j = Get-Content -LiteralPath $old.FullName -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($old.LastWriteTime -lt (Get-Date).AddDays(-7) -or -not (Get-Process -Id ([int]$j.Pid) -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue }
        } catch { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue }
    }
    $data = [ordered]@{ Pid = $PID; Start = (_ai-process-created $PID); Elevated = [bool](_ai-is-elevated) }
    $data | ConvertTo-Json -Compress | Set-Content -LiteralPath (Join-Path $dir "token-$Token.json") -Encoding utf8
}

function Read-AiTabTokenFile {
    # {Pid, Start} of the live owner a token file names, else $null.
    [CmdletBinding()] param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Token)
    $path = Join-Path (_ai-tab-token-dir) "token-$Token.json"
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $j = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $created = _ai-process-created ([int]$j.Pid)
        $stored = try { ([datetime]$j.Start).ToString('o') } catch { "$($j.Start)" }   # ConvertFrom-Json turns ISO strings into dates
        if ($created -and $created -eq $stored) { return [pscustomobject]@{ Pid = [int]$j.Pid; Start = $created } }
    } catch { }
    return $null
}

# Finds the shell a footer belongs to: token file first, then the command line
# of a non-elevated owner. $null after $TimeoutSec without an owner.
function Resolve-AiTabOwner {
    [CmdletBinding()] param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$Token, [int]$TimeoutSec = 90, [int]$PollMs = 250)
    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSec); $n = 0
    while ($true) {
        $owner = Read-AiTabTokenFile -Token $Token
        if ($owner) { return $owner }
        if ($n++ % 4 -eq 0) {
            $row = Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" |
                Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'aipwsh-init\.ps1' -and $_.CommandLine -match "-TabToken $Token(?:\s|$)" } |
                Select-Object -First 1
            if ($row) { return [pscustomobject]@{ Pid = [int]$row.ProcessId; Start = ([datetime]$row.CreationDate).ToString('o') } }
        }
        if ([datetime]::UtcNow -ge $deadline) { return $null }
        Start-Sleep -Milliseconds $PollMs
    }
}

function Initialize-AiShellPanel {
    [CmdletBinding()] param([double]$PanelSize=0, [string]$TabToken, [switch]$Admin)
    # With -TabToken the caller is not the tab's shell (aipwsh-admin.ps1 asks for
    # the footer of a tab whose shell runs elevated); the footer finds that shell
    # by the token.
    if (-not $env:WT_SESSION -or $env:AIAGENTS_NO_PANEL) { return }
    if (-not $TabToken -and (-not $env:AIAGENTS_TAB -or $env:AIAGENTS_OWNER_PID -ne [string]$PID)) { return }
    if ($script:AiShellPanelOwner -eq $PID) { return }
    if ($PanelSize -le 0) { $PanelSize = _ai-config-panel-size }
    $wt = Get-Command wt.exe -CommandType Application -ErrorAction SilentlyContinue
    if (-not $wt) { Write-Warning 'AI footer: Windows Terminal launcher is unavailable'; return }
    $tabPid = $PID
    $panel = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\footer-view.cjs'
    $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
    $size = $PanelSize.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture)
    $style = _ai-footer-style -ProfileId $env:WT_PROFILE_ID -SettingsText (_ai-wt-settings-text) -IsElevated ([bool](_ai-is-elevated)) -Admin:$Admin
    $footer = @{ Executable = $wt.Source; Size = $size; Node = $node; Panel = $panel; Profile = $style.Profile }
    if ($style.TabColor) { $footer.TabColor = $style.TabColor }
    if ($TabToken) { $footer.TabToken = $TabToken } else { $footer.TabPid = $tabPid }
    try {
        _ai-footer-when-focused @footer
        $script:AiShellPanelOwner = $PID
    } catch { Write-Warning "AI footer could not open: $($_.Exception.Message)" }
}

# ---- Admin tab: an elevated shell inside a normal (non-elevated) window ------
# The Admin profile runs bin\aipwsh-admin.ps1 NON-elevated. That script opens
# this tab's footer from the non-elevated side (an elevated wt.exe cannot attach
# to a non-elevated window), then runs the elevated shell with Windows sudo's
# inline mode, so admin and normal tabs live side by side in one window.
function _ai-admin-shell-command {
    # Pure: the sudo command line that runs the elevated AI shell for $Token.
    param([string]$Sudo, [string]$Pwsh, [string]$InitScript, [string]$Token, [string]$LaunchB64, [string]$WtSession, [string]$WtProfileId)
    $arguments = @('--inline', $Pwsh, '-NoProfile', '-NoLogo', '-NoExit', '-File', $InitScript, '-NoPanel', '-TabToken', $Token)
    if ($LaunchB64) { $arguments += @('-LaunchB64', $LaunchB64) }
    # sudo starts the elevated shell with a fresh environment, so it would not
    # know it is in Windows Terminal (no mouse editing, no relay). Pass only the
    # tab's identity, not the whole non-elevated environment.
    if ($WtSession) { $arguments += @('-WtSession', $WtSession) }
    if ($WtProfileId) { $arguments += @('-WtProfileId', $WtProfileId) }
    return [pscustomobject]@{ Sudo = $Sudo; Arguments = $arguments }
}

function _ai-invoke-sudo {
    # Inline sudo shares this console, so nothing is redirected and the child
    # is not given a console of its own.
    param([string]$Sudo, [string[]]$Arguments)
    $psi = [Diagnostics.ProcessStartInfo]::new($Sudo)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $psi.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($psi)
    try { $process.WaitForExit(); return $process.ExitCode } finally { $process.Dispose() }
}

function Start-AiAdminShell {
    <#.SYNOPSIS Footer from the non-elevated side, then the elevated AI shell via sudo inline. Returns the exit code.#>
    [CmdletBinding()] param([string]$LaunchB64, [double]$PanelSize = 0, [string]$Sudo = (Join-Path $env:SystemRoot 'System32\sudo.exe'))
    if (-not (Test-Path -LiteralPath $Sudo)) {
        Write-Host 'AI PowerShell (Admin): sudo.exe was not found; enable "sudo" (inline mode) in Windows Settings > System > For developers.' -ForegroundColor Red
        return 1
    }
    $token = [guid]::NewGuid().ToString('n')
    $null = Initialize-AiShellPanel -PanelSize $PanelSize -TabToken $token -Admin
    $pwsh = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop).Source
    $cmd = _ai-admin-shell-command -Sudo $Sudo -Pwsh $pwsh -InitScript (Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\aipwsh-init.ps1') -Token $token -LaunchB64 $LaunchB64 -WtSession $env:WT_SESSION -WtProfileId $env:WT_PROFILE_ID
    $code = [int](_ai-invoke-sudo -Sudo $cmd.Sudo -Arguments $cmd.Arguments)
    if ($code -ne 0) { Write-Host "AI PowerShell (Admin): the elevated shell did not run or was denied (sudo exit $code)." -ForegroundColor Red }
    return $code
}

function Start-AiPanelHere {
    <#.SYNOPSIS Open or reopen the compact footer in this Terminal tab.#>
    [CmdletBinding()]
    param([double]$PanelSize = 0)
    if (-not $env:WT_SESSION) { Write-Warning 'The AI footer requires Windows Terminal.'; return }
    if ($env:AIAGENTS_NO_PANEL) { Write-Warning 'The AI footer is disabled by AIAGENTS_NO_PANEL.'; return }
    $tabPid = $PID
    $token = $env:AIAGENTS_TAB_TOKEN
    $live = @(Get-CimInstance Win32_Process | Where-Object {
        $_.CommandLine -match ('footer-view\.cjs --tab-pid ' + $tabPid + '(?:\s|$)') -or
        ($token -and $_.CommandLine -match ('footer-view\.cjs --tab-token ' + [regex]::Escape($token) + '(?:\s|$)')) -or
        $_.CommandLine -match ('AIAgents\\panes\\tab-' + $tabPid + '-panel\.ps1')
    })
    if ($live.Count -gt 0) { return }
    $env:AIAGENTS_TAB = '1'
    $env:AIAGENTS_OWNER_PID = [string]$PID
    $script:AiShellPanelOwner = 0
    Initialize-AiShellPanel -PanelSize $PanelSize
}

# Cross-tab opening requires identifying the exact tab and its owner. The old
# implementation guessed from process creation order and could split the wrong
# tab after reordering or when multiple Terminal windows were open.
function Start-AiPanelEverywhere {
    [CmdletBinding()] param([double]$PanelSize=0,[switch]$WhatIf)
    Write-Warning 'Use aipanel in each target tab. Cross-tab pane insertion cannot safely identify reordered tabs.'
}

function Stop-AiPanel {
    <#
    .SYNOPSIS
      Ask a panel to close itself (exit 0, so its pane goes away cleanly).
    .PARAMETER TabPid
      The tab whose panel to stop. Defaults to this tab.
    .PARAMETER All
      Every registered panel.
    #>
    [CmdletBinding()]
    param([int]$TabPid = 0, [switch]$All, [switch]$KeepNewest)
    if (-not (Test-Path -LiteralPath $script:AiPanelRegDir)) { New-Item -ItemType Directory -Force -Path $script:AiPanelRegDir | Out-Null }
    # Panels are found by their process, not the registry: the registry holds
    # one entry per tab and cannot describe a duplicate.
    $panels = @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'AIAgents\\panes\\tab-(\d+)-panel\.ps1' } |
        ForEach-Object { [pscustomobject]@{ Pid = [int]$_.ProcessId; Tab = [int]([regex]::Match($_.CommandLine, 'tab-(\d+)-panel').Groups[1].Value); Started = $_.CreationDate } })
    if (-not $All) { $t = if ($TabPid) { $TabPid } else { _ai-my-tab-pid }; $panels = @($panels | Where-Object Tab -eq $t) }
    if ($KeepNewest) {
        $panels = @($panels | Group-Object Tab | Where-Object Count -gt 1 | ForEach-Object { $_.Group | Sort-Object Started | Select-Object -SkipLast 1 })
    }
    if (-not $panels) { Write-Host 'nothing to stop.' -ForegroundColor DarkGray; return }
    foreach ($p in $panels) {
        Set-Content -LiteralPath (Join-Path $script:AiPanelRegDir "$($p.Tab).$($p.Pid).stop") -Value 'stop' -Encoding ascii
        Write-Host (_ai-clean "asked panel $($p.Pid) of tab $($p.Tab) to close") -ForegroundColor DarkGray
    }
}

# ============================================================================
# Launch hook: proxies that make launching an AI open the panel
# ============================================================================
# Resolving a CLI on PATH (Get-Command -CommandType Application) is a full
# PATH scan, ~0.2s each; nine of them cost every new tab ~1.8s before its
# prompt. So resolved sources are remembered in launchers.json, keyed by a hash
# of $env:PATH - same PATH, same answers, including "not installed". A proxy
# whose remembered path has gone re-resolves on its first call and remembers.

$script:AiLauncherCacheFile = Join-Path $env:LOCALAPPDATA 'AIAgents\launchers.json'

function _ai-path-hash {
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try { $b = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(("$env:PATH").ToLowerInvariant())) } finally { $sha.Dispose() }
    return (($b | ForEach-Object { $_.ToString('x2') }) -join '')
}

# name -> source ('' = not on PATH) as remembered for the CURRENT PATH. Empty
# when the file is for another PATH, or older than a day - a CLI installed into
# a dir that was already on PATH would otherwise stay invisible for good.
function _ai-launcher-cache-load {
    $h = @{}
    try {
        $c = _ai-json-read -Path $script:AiLauncherCacheFile
        if ($c.PathHash -eq (_ai-path-hash) -and $c.At -and ((Get-Date) - [datetime]$c.At).TotalHours -lt 24 -and $c.Sources) {
            foreach ($p in $c.Sources.PSObject.Properties) { $h[$p.Name] = "$($p.Value)" }
        }
    } catch { }
    return $h
}

function _ai-launcher-cache-save {
    param([hashtable]$Sources)
    [void](_ai-state-dir)
    _ai-json-write -Path $script:AiLauncherCacheFile -Data @{ PathHash = (_ai-path-hash); At = (Get-Date).ToString('o'); Sources = $Sources }
}

# A proxy whose remembered path has gone calls this with what it found: remember
# it, and re-install the proxy pointing there, so the PATH scan happens once.
function _ai-launcher-remember {
    param([string]$Name, [string]$Source)
    $cache = _ai-launcher-cache-load
    $cache[$Name] = "$Source"
    _ai-launcher-cache-save -Sources $cache
    if ($Source) { Set-Item -Path "function:global:$Name" -Value ([scriptblock]::Create((_ai-launch-proxy-text -Name $Name -Source $Source))) }
}

# The body of a proxy. Self-contained on purpose: it is installed as a plain
# global function, so it can use only exported commands and cmdlets - and it
# survives a module reload. (A function bound to the module is removed with
# the module on Import-Module -Force, and a wrapped launcher's name with it.)
#   - piped input is forwarded: `git diff | claude -p` must reach claude's stdin
#   - no panel for --version/--help/-h/-v, or when stdout is redirected
#   - a command proxy re-resolves its target if the remembered path has gone
function _ai-launch-proxy-text {
    param([string]$Name, [string]$Source, [string]$Original)
    $q = { param($s) [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent("$s") }
    $modName = try { $ExecutionContext.SessionState.Module.Name } catch { $null }
    if (-not $modName) { $modName = 'AIAgents' }
    $resolve = if ($Original) {
        "`$__t = '$(& $q $Original)'"
    } else {
        @'
$__t = '{SRC}'
if (-not (Test-Path -LiteralPath $__t)) {
    $__t = (Get-Command '{NAME}' -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    if (-not $__t) { throw '{NAME}: not found on PATH' }
    $__m = Get-Module -Name '{MOD}' -ErrorAction SilentlyContinue | Select-Object -Last 1
    if ($__m) { try { & $__m { param($n, $s) _ai-launcher-remember -Name $n -Source $s } '{NAME}' $__t } catch { } }
}
'@.Replace('{SRC}', (& $q $Source)).Replace('{NAME}', (& $q $Name)).Replace('{MOD}', (& $q $modName))
    }
    $body = @'
# AIAgents launch proxy for {NAME} (Register-AiLaunchHook)
{RESOLVE}
if ($MyInvocation.ExpectingInput) { $input | & $__t @args } else { & $__t @args }
'@
    # {NAME} sits in a comment line: escape it and strip control characters (line
    # breaks included) so it cannot start a code line. {NAME} goes in first so a
    # name containing '{RESOLVE}' is not expanded inside the comment.
    return $body.Replace('{NAME}', (& $q (_ai-clean $Name)).Replace('{RESOLVE}', '{ RESOLVE }')).Replace('{RESOLVE}', $resolve)
}

function Register-AiLaunchHook {
    # Retained for existing profiles; aliases must launch their target directly.
    [CmdletBinding()]
    param(
        [string[]]$Function = @(),
        [string[]]$Command = @()
    )
}

Set-Alias -Name aitab   -Value Start-AiTab  -Scope Global -Force
Set-Alias -Name aipanel -Value Start-AiPanelHere -Scope Global -Force
Set-Alias -Name panels  -Value Start-AiPanelEverywhere -Scope Global -Force
