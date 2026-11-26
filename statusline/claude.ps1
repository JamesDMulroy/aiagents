#requires -Version 7.0
# Claude Code status line: model/context on line 1, then the AI agents running
# anywhere on this box - any brand, including ones this session did not start
# and ones no terminal owns. Renders directly under the input box.
#
# Wired up by install.ps1 into ~/.claude/settings.json -> statusLine.command.
# Portable: the module is found relative to this file, never by absolute path.
#
# It also writes Claude Code's own rate_limits to the shared state dir, which is
# how the PowerShell panel can show Claude quota without asking Anthropic
# anything - Claude Code already hands us the numbers on stdin.
#
# COST RULES (this runs in a fresh pwsh on every render, in every session):
#   * never import the module here. The agent list is READ from the shared
#     snapshot %LOCALAPPDATA%\AIAgents\agents.json that Get-AiAgent writes.
#   * a render never starts a process. The app (the AI PowerShell footer feed)
#     keeps the snapshot live; a render only drops rows whose pid is gone.
#   * every file is read once, config.json once, no cmdlet pipelines where a
#     loop does; the state files this script owns are rewritten only when
#     their content changed (or once a minute), so ten sessions do not churn
#     the disk on every tool call.

$ErrorActionPreference = 'Stop'

# Claude Code captures this script's stdout (a redirected pipe). PowerShell 7's
# default $PSStyle.OutputRendering = 'Host' STRIPS ANSI colour from redirected
# output - which silently flattened the agent list and usage box to plain text.
# Force 'Ansi' so the colours we emit actually reach the terminal.
try { if ($PSStyle) { $PSStyle.OutputRendering = 'Ansi' } } catch { }

$raw = [Console]::In.ReadToEnd()
try { $ctx = $raw | ConvertFrom-Json } catch { $ctx = $null }

$E = [char]27
# Strip C0/C1 control characters (ESC, CSI, BEL, ...) from untrusted text so a
# model name, tab name or agents.json row cannot inject terminal escapes.
function _sl_clean($text) { if ($null -eq $text) { return '' }; "$text" -replace '[\x00-\x1f\x7f-\x9f]', '' }
# Colour wrapper: only $text is cleaned; the escape codes are our own.
function C([string]$code, [string]$text) { "$E[${code}m$(_sl_clean $text)$E[0m" }

$now = Get-Date
$stateDir = Join-Path $env:LOCALAPPDATA 'AIAgents'
# Which accounts exist is data (app settings / accounts.json), read here by the
# same standalone helper the module uses - a dot-source, not a module import.
$accounts = @()
try { . (Join-Path $PSScriptRoot '..\src\accounts.ps1'); $accounts = @(Get-AiAccount) } catch { }
if (-not [IO.Directory]::Exists($stateDir)) { [void][IO.Directory]::CreateDirectory($stateDir) }

# Small file helpers: no cmdlets, no pipelines - each is a few microseconds.
function _sl_read([string]$path) {
    # $null when missing or unreadable; parsed JSON otherwise
    if (-not [IO.File]::Exists($path)) { return $null }
    try { return ([IO.File]::ReadAllText($path) | ConvertFrom-Json) } catch { return $null }
}
function _sl_age([string]$path) {
    # seconds since last write, +inf when missing
    if (-not [IO.File]::Exists($path)) { return [double]::PositiveInfinity }
    try { return ($now - [IO.File]::GetLastWriteTime($path)).TotalSeconds } catch { return [double]::PositiveInfinity }
}
function _sl_write_if_changed([string]$path, [string]$text, [string]$volatile, [int]$maxAgeSec) {
    # Write only when the content (ignoring the $volatile timestamp field) differs
    # from what is on disk, or the file is older than $maxAgeSec. Build-then-compare
    # keeps a fleet of sessions from rewriting identical bytes on every render.
    try {
        if ([IO.File]::Exists($path) -and (_sl_age $path) -lt $maxAgeSec) {
            $old = [IO.File]::ReadAllText($path).TrimEnd()
            if (($old -replace $volatile, '') -eq ($text.TrimEnd() -replace $volatile, '')) { return $false }
        }
        [IO.File]::WriteAllText($path, $text + "`r`n")   # utf8, no BOM - same as Set-Content -Encoding utf8
        return $true
    } catch { return $false }
}
function _sl_alive([int]$procId) {
    # the Process object, or $null when the pid is gone (never throws)
    if ($procId -le 0) { return $null }
    try { return [System.Diagnostics.Process]::GetProcessById($procId) } catch { return $null }
}

# ---- which ACCOUNT is this session? ----------------------------------------
# Several Claude accounts can run here, each in its own CLAUDE_CONFIG_DIR (or
# the default dir). Quota is per account, so the usage file must be too. The
# status line inherits the session's environment, so the config dir - matched
# against the configured accounts, else the email in its .claude.json - tells
# us which account we are reporting for.
# Stable string hash. [string]::GetHashCode() is randomised per process on .NET
# Core, so using it for a cache filename means every render misses and writes a
# new file (that is how the acct cache grew to >1000 files). MD5 is deterministic
# across processes; 6 bytes -> 12 hex chars is plenty to key a handful of dirs.
function _ai-strhash([string]$s) {
    $md5 = [System.Security.Cryptography.MD5]::Create()
    try { $h = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)) } finally { $md5.Dispose() }
    ([BitConverter]::ToString($h, 0, 6) -replace '-', '').ToLower()
}

$account = 'default'
$email = $null
try {
    $cfgDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    # Account is stable per config dir, so cache it - the email lives in a large
    # .claude.json (tens of KB) that is not worth parsing on every render.
    $acctCache = Join-Path $stateDir ('acct-' + (_ai-strhash ($cfgDir.ToLower())) + '.json')
    $ac = _sl_read $acctCache
    if ($ac) { $account = "$($ac.account)"; $email = "$($ac.email)" }
    if (-not $account) { $account = 'default' }
    if ($account -eq 'default') {
        $idFile = Join-Path $cfgDir '.claude.json'
        $idj = _sl_read $idFile
        if ($idj) { $email = "$($idj.oauthAccount.emailAddress)" }
        # Prefer the config dir's own name (.claude-<name> -> <name>); it survives
        # token auth where there is no email. Email is the fallback / nudge.
        if ($env:CLAUDE_CONFIG_DIR) {
            $leaf = (Split-Path -Leaf $env:CLAUDE_CONFIG_DIR) -replace '^\.?claude-?', ''
            if ($leaf) { $account = $leaf.ToLower() }
        }
        if ($account -eq 'default' -and $email -and -not (Get-AiAccountByConfigDir -ConfigDir $cfgDir -Kind claude -Accounts $accounts)) {
            $byMail = Resolve-AiClaudeAccount -Tag '' -Email $email -Accounts $accounts
            if ($byMail -ne 'default') { $account = $byMail }
            elseif ($email -match '^([^@]+)@') { $account = $Matches[1].ToLower() }
        }
        if (-not $account) { $account = 'default' }
        try { [IO.File]::WriteAllText($acctCache, ([pscustomobject]@{ account = $account; email = $email } | ConvertTo-Json -Compress) + "`r`n") } catch { }
    }
} catch { }

# One Anthropic account can be opened from more than one config dir, which would
# split its quota across two tags. Canonicalise every run: a configured account
# whose config dir this is wins; else its id / email / "match" entries decide,
# so it heals even a tag already cached under an old split name. The default
# dir resolves to the account configured for it rather than a phantom
# 'default' file that duplicates its quota.
try {
    $byDir = Get-AiAccountByConfigDir -ConfigDir $cfgDir -Kind claude -Accounts $accounts
    $account = if ($byDir) { $byDir.Id } else { Resolve-AiClaudeAccount -Tag $account -Email "$email" -Accounts $accounts }
} catch { }

# ---- hand Claude's own quota numbers to the rest of the toolkit -----------
# Rewritten only when the numbers change or the file is a minute old: the
# panel reads At as the age of the numbers, and a minute of slack is fine.
if ($ctx.rate_limits) {
    try {
        $uj = [pscustomobject]@{
            At = $now.ToString('o')
            account = $account
            email = "$email"
            model = "$($ctx.model.display_name)"
            rate_limits = $ctx.rate_limits
        } | ConvertTo-Json -Depth 6
        $safeAccount = ("$account" -replace '[^A-Za-z0-9._-]', '_').Trim('.')
        if (-not $safeAccount) { $safeAccount = 'default' }
        [void](_sl_write_if_changed (Join-Path $stateDir "usage-claude-$safeAccount.json") $uj '"At":\s*"[^"]*",?' 60)
        # the pre-account file would otherwise linger as a duplicate line
        $legacy = Join-Path $stateDir 'usage-claude.json'
        if ([IO.File]::Exists($legacy)) { [IO.File]::Delete($legacy) }
    } catch { }
}

# ---- session identity: claude.exe pid and owning tab, computed ONCE ---------
# The status line reruns on every render event - many times a minute, across
# every session. Walking the process tree each time (a WMI query per ancestor)
# was the single biggest cost: a fleet of sessions doing that is a WmiPrvSE
# storm that starves the machine. But claudePid and the owning tab never change
# for the life of a session, so resolve them once (from one snapshot) and cache
# per session; later renders only re-verify the pid is alive AND still the same
# claude.exe (name + start time - a recycled pid must not inherit the cache).
$claudePid = 0
$myTabPid = 0
$sessId = "$($ctx.session_id)"
$identFile = if ($sessId) { Join-Path $stateDir ("ident-" + ($sessId -replace '[^a-zA-Z0-9_-]','_') + '.json') } else { $null }
$haveIdent = $false
if ($identFile) {
    try {
        $o = _sl_read $identFile
        if ($o -and $o.ClaudePid -and $o.StartTicks) {
            $pr = _sl_alive ([int]$o.ClaudePid)
            # same name and started within 2 s of the recorded time (CIM and
            # System.Diagnostics round CreationDate differently)
            if ($pr -and $pr.ProcessName -match '^claude(-code)?(\.exe)?$' -and [Math]::Abs($pr.StartTime.Ticks - [long]$o.StartTicks) -lt 20000000) {
                $claudePid = [int]$o.ClaudePid; $myTabPid = [int]$o.TabPid; $haveIdent = $true
            }
        }
    } catch { }
}
if (-not $haveIdent) {
    try {
        $snap = @{}
        foreach ($p in (Get-CimInstance Win32_Process -ErrorAction Stop)) { $snap[[int]$p.ProcessId] = $p }
        $cur = $PID
        $claudeStart = 0
        for ($i = 0; $i -lt 16 -and $cur -and $snap.ContainsKey($cur); $i++) {
            $pr = $snap[$cur]
            if (-not $claudePid -and "$($pr.Name)" -match '^claude(-code)?\.exe$') { $claudePid = $cur; $claudeStart = if ($pr.CreationDate) { $pr.CreationDate.Ticks } else { 0 } }
            $up = [int]$pr.ParentProcessId
            if ($up -le 0 -or -not $snap.ContainsKey($up)) { break }
            # A parent that started AFTER its child is a recycled pid, not an
            # ancestor (same guard as agents.ps1 _ai-ancestors): stop there.
            $par = $snap[$up]
            if ($par.CreationDate -and $pr.CreationDate -and $par.CreationDate -gt $pr.CreationDate) { break }
            # the tab = the shell whose parent is WindowsTerminal
            if ("$($pr.Name)" -match '^(pwsh|powershell)\.exe$' -and "$($par.Name)" -match '^WindowsTerminal\.exe$') { $myTabPid = $cur }
            $cur = $up
        }
        if ($identFile -and $claudePid) {
            [IO.File]::WriteAllText($identFile, ([pscustomobject]@{ ClaudePid = $claudePid; TabPid = $myTabPid; StartTicks = $claudeStart; At = $now.ToString('o') } | ConvertTo-Json -Compress) + "`r`n")
        }
        # Once per session (this branch runs once), drop ident files of sessions
        # long gone so the state dir does not accumulate one per session forever.
        try {
            foreach ($f in [IO.Directory]::GetFiles($stateDir, 'ident-*.json')) {
                if (($now - [IO.File]::GetLastWriteTime($f)).TotalDays -gt 3) { [IO.File]::Delete($f) }
            }
        } catch { }
    } catch { }
}

# ---- tell the toolkit which model THIS session runs -----------------------
# Record the model against that pid, so `agents` and the panel can name the
# model of every interactive Claude session - even after /model switched it,
# which nothing on the command line reveals. Same rule: rewrite only on change.
if ($ctx.model -and $claudePid) {
    try {
        $mdir = Join-Path $stateDir 'models'
        if (-not [IO.Directory]::Exists($mdir)) { [void][IO.Directory]::CreateDirectory($mdir) }
        $label = if ($ctx.model.display_name) { "$($ctx.model.display_name)" } else { "$($ctx.model.id)" }
        if ($ctx.agent.name) { $label += " [$($ctx.agent.name)]" }
        $mj = [pscustomobject]@{
            model = $label; id = "$($ctx.model.id)"; session = "$($ctx.session_id)"
            session_name = "$($ctx.session_name)"        # what the tab is called - Windows Terminal shows this same text
            cwd = "$($ctx.workspace.current_dir)"
            context_pct = $ctx.context_window.used_percentage
            cost_usd = $ctx.cost.total_cost_usd
            at = $now.ToString('o')
        } | ConvertTo-Json -Compress
        [void](_sl_write_if_changed (Join-Path $mdir "claude-$claudePid.json") $mj ',"at":"[^"]*"' 60)
    } catch { }
}

# ---- line 1: the usual status ---------------------------------------------
if ($env:AIAGENTS_HOSTED -and $env:AIAGENTS_OWNER_PID -and $sessId) {
    $sessionsDir=Join-Path $stateDir 'sessions'
    [void][IO.Directory]::CreateDirectory($sessionsDir)
    $data=@{Provider='claude';Id=$sessId;ParentId=$null;Name="$($ctx.session_name)";Model="$($ctx.model.display_name)";State='open';Cwd="$($ctx.workspace.current_dir)";ContextPct=$ctx.context_window.used_percentage;CostUsd=$ctx.cost.total_cost_usd;TabPid=[int]$env:AIAGENTS_OWNER_PID;Instance=$env:AIAGENTS_INSTANCE;At=$now.ToString('o')}
    $file=Join-Path $sessionsDir ("claude-"+($sessId -replace '[^a-zA-Z0-9_-]','_')+'-status.json')
    $tmp="$file.$PID.tmp"
    [IO.File]::WriteAllText($tmp,($data | ConvertTo-Json -Compress))
    [IO.File]::Move($tmp,$file,$true)
    # The same shell-owned renderer now displays this data for every AI.
    exit 0
}
$model = if ($ctx.model.display_name) { _sl_clean $ctx.model.display_name } else { 'claude' }
$dir = if ($ctx.workspace.current_dir) { _sl_clean (Split-Path -Leaf $ctx.workspace.current_dir) } else { '' }
$pct = if ($null -ne $ctx.context_window.used_percentage) { [int]$ctx.context_window.used_percentage } else { $null }

$parts = @((C '38;5;140' $model))
$plainParts = @($model)
if ($dir) { $parts += (C '38;5;110' $dir); $plainParts += $dir }
if ($null -ne $pct) {
    $pctColor = if ($pct -ge 90) { '38;5;203' } elseif ($pct -ge 70) { '38;5;179' } else { '38;5;108' }
    $parts += (C $pctColor "$pct% ctx"); $plainParts += "$pct% ctx"
}
$line1 = $parts -join (C '38;5;240' ' | ')
$line1Len = ($plainParts -join ' | ').Length

# If this tab already has the panel pane underneath, the panel is the one
# place for all of this - the status line keeps only its header line, so the
# two do not stack up and eat half the screen. One read of this tab's entry in
# the panels\ registry; the panel's liveness is a pid check, not a process walk.
$tabHasPanel = $false
try {
    if ($myTabPid) {
        $o = _sl_read (Join-Path $stateDir "panels\$myTabPid.json")
        if ($o -and $o.PanelPid -and (_sl_alive ([int]$o.PanelPid))) { $tabHasPanel = $true }
    }
} catch { }
if ($tabHasPanel) {
    Write-Output ($line1 + (C '38;5;240' '   agents & usage: panel below'))
    exit 0
}

# ---- config.json, read once ---------------------------------------------
# statusAgents: false  -> keep only the model/context/quota line
# statusRows: N        -> fixed height for the agent block (default: 20% of LINES)
$showAgents = $true
$maxRows = 0
try {
    $cfg = _sl_read (Join-Path $stateDir 'config.json')
    if ($cfg) {
        if ($null -ne $cfg.statusAgents) { $showAgents = [bool]$cfg.statusAgents }
        if ($null -ne $cfg.statusRows) { $maxRows = [int]$cfg.statusRows }
    }
} catch { }

# ---- agents: ON by default, read from the shared snapshot ------------------
# The app keeps agents.json live: every AI PowerShell footer feed rewrites it
# through Get-AiAgent on its 15 s tick. A render only reads it and never starts
# a process; rows whose pid has exited or been recycled are dropped here, so a
# snapshot from before a reboot cannot show dead agents. Stale after 90 s.
$agents = @()
$snapAge = [double]::PositiveInfinity
if ($showAgents) {
    $snapFile = Join-Path $stateDir 'agents.json'
    $snap = _sl_read $snapFile
    if ($snap) {
        try { $snapAge = ($now - [datetime]$snap.at).TotalSeconds } catch { $snapAge = _sl_age $snapFile }
        $rowsIn = if ($snap.agents -is [array]) { $snap.agents } elseif ($null -ne $snap.agents) { @($snap.agents) } else { @() }
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($r in $rowsIn) {
            if ($null -eq $r -or -not $r.Pid) { continue }
            # The snapshot can be hours old (or from before a reboot): drop rows
            # whose pid has exited or been recycled. In-process, no new process.
            $live = _sl_alive ([int]$r.Pid)
            if (-not $live) { continue }
            if ($r.Started) {
                try { if ([math]::Abs(($live.StartTime - [datetime]$r.Started).TotalSeconds) -gt 2) { continue } } catch { }   # StartTime is denied for elevated pids: keep them
            }
            try {
                # Age is a TimeSpan in the module. ConvertTo-Json writes a TimeSpan
                # as its Ticks (a 13-digit number for a day-old process), other
                # writers may give an object with TotalSeconds, seconds, or a
                # "d.hh:mm:ss" string. Take them all; fall back to Started.
                $ageSec = 0
                $ag = $r.Age
                # Started (ISO) is exact and unambiguous; Get-AiAgent's snapshot
                # always writes it. Age (ticks) is only a fallback: a 90-second
                # process is 9e8 ticks, which no magnitude test can tell from seconds.
                if ($r.Started) { try { $ageSec = [int]($now - [datetime]$r.Started).TotalSeconds } catch { $ageSec = 0 } }
                if ($ageSec -gt 0) { }
                elseif ($null -ne $r.AgeSec) { $ageSec = [int][double]$r.AgeSec }
                elseif ($ag -is [System.ValueType] -and $ag -isnot [bool]) {
                    $ageSec = [int]([double]$ag / 1e7)   # ticks (the module writes TimeSpan.Ticks)
                }
                elseif ($null -ne $ag -and $null -ne $ag.TotalSeconds) { $ageSec = [int][double]$ag.TotalSeconds }
                elseif ($ag -is [string] -and $ag) { try { $ageSec = [int]([TimeSpan]::Parse($ag)).TotalSeconds } catch { } }
                elseif ($r.Started) { try { $ageSec = [int]($now - [datetime]$r.Started).TotalSeconds } catch { } }
                if ($snapAge -lt [double]::PositiveInfinity -and $ageSec -gt 0 -and -not $r.Started) { $ageSec += [int]$snapAge }   # only an Age-derived value is frozen at snapshot time
                $underPid = if ($null -ne $r.UnderPid) { [int]$r.UnderPid } elseif ($r.Under -and $null -ne $r.Under.Pid) { [int]$r.Under.Pid } else { 0 }
                $list.Add([pscustomobject]@{
                    Pid = [int]$r.Pid; Brand = (_sl_clean $r.Brand); Origin = (_sl_clean $r.Origin); Model = (_sl_clean $r.Model)
                    TabPid = $(if ($r.TabPid) { [int]$r.TabPid } else { $null }); For = (_sl_clean $r.For)
                    Orphan = [bool]$r.Orphan; OrphanOf = (_sl_clean $r.OrphanOf); UnderPid = $underPid; AgeSec = $ageSec
                })
            } catch { }   # one odd row must never blank the whole status line
        }
        $agents = $list.ToArray()
    }

    # the pre-snapshot per-user cache is dead weight now
    try { $oldCache = Join-Path $env:TEMP 'claude-statusline-agents.json'; if ([IO.File]::Exists($oldCache)) { [IO.File]::Delete($oldCache) } } catch { }
}

$brandColor = @{
    claude = '38;5;170'; codex = '38;5;80'; gemini = '38;5;69'; copilot = '38;5;73'
    cursor = '38;5;140'; openclaw = '38;5;179'; opencode = '38;5;179'; aider = '38;5;108'
    goose = '38;5;65'; amp = '38;5;62'; qwen = '38;5;131'; kimi = '38;5;131'; ollama = '38;5;245'
}
function AgeStr([int]$s) {
    if ($s -ge 86400) { return "$([int]($s/86400))d" }
    if ($s -ge 3600) { return "$([int]($s/3600))h" }
    if ($s -ge 60) { return "$([int]($s/60))m" }
    return "${s}s"
}
# Stable sort by AgeSec descending (what `Sort-Object AgeSec -Descending` did),
# without the cmdlet: an insertion sort is plenty for a screenful of agents.
function _sl_by_age_desc([System.Collections.Generic.List[object]]$items) {
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($it in $items) {
        $k = $out.Count
        while ($k -gt 0 -and $out[$k - 1].AgeSec -lt $it.AgeSec) { $k-- }
        $out.Insert($k, $it)
    }
    return $out
}
# Culture-aware, case-insensitive ordering of names, as Sort-Object Name did.
function _sl_sorted_names([System.Collections.Generic.List[string]]$names) {
    $arr = $names.ToArray()
    [Array]::Sort($arr, [StringComparer]::CurrentCultureIgnoreCase)
    return $arr
}

# ---- how tall may the agent block be? -------------------------------------
# Claude Code sets LINES to the terminal height. Default to a share of that,
# so a tall window shows more; override with statusRows in config.json.
if ($maxRows -le 0) {
    $lines = 0; try { $lines = [int]$env:LINES } catch { }
    $maxRows = if ($lines -gt 0) { [Math]::Max(4, [Math]::Floor($lines * 0.2)) } else { 6 }
}

# Each left-hand line is kept with its visible length, so a usage column can
# be right-aligned beside it regardless of the colour codes inside.
$left = [System.Collections.Generic.List[object]]::new()
if ($showAgents -and $snapAge -gt 90) {
    # the snapshot is old (or there is none yet): say so on the header line
    $t = if ($snapAge -eq [double]::PositiveInfinity) { '  agents: refreshing...' } else { "  agents (stale $(AgeStr ([int]$snapAge)))" }
    $line1 += (C '38;5;240' $t); $line1Len += $t.Length
}
$left.Add(@{ a = $line1; n = $line1Len })
if (-not $showAgents) {
    # agent block disabled - nothing to add; line 1 + usage only
} elseif ($agents.Count -eq 0) {
    $left.Add(@{ a = (C '38;5;240' '  no AI agents running'); n = 24 })
} else {
    # This tab's group first, then the rest grouped by tab, then no-terminal.
    # "This tab" is the tab of THIS claude.exe - resolved here, never cached.
    $myTab = $null
    foreach ($a in $agents) { if ($a.Pid -eq $claudePid) { $myTab = $a.TabPid; break } }
    # Grouped by For: the tab's name, or for detached work the script that
    # launched it. This tab first, other tabs by name, detached last.
    # Orphans (parent process gone) are their own group, right after this tab.
    # One pass builds the groups (insertion order = snapshot order, as Group-Object kept it).
    $groups = [ordered]@{}
    foreach ($a in $agents) {
        $key = if ($a.Orphan) { '! orphans' } else { $a.For }
        if (-not $groups.Contains($key)) { $groups[$key] = [System.Collections.Generic.List[object]]::new() }
        $groups[$key].Add($a)
    }
    $mineNames = [System.Collections.Generic.List[string]]::new()
    $tabNames = [System.Collections.Generic.List[string]]::new()
    $freeNames = [System.Collections.Generic.List[string]]::new()
    $hasOrphans = $groups.Contains('! orphans')
    foreach ($key in $groups.Keys) {
        if ($key -eq '! orphans') { continue }
        $first = $groups[$key][0]
        if ($first.TabPid -eq $myTab -and $myTab) { $mineNames.Add($key) }
        elseif ($first.TabPid) { $tabNames.Add($key) }
        else { $freeNames.Add($key) }
    }
    $orderedNames = [System.Collections.Generic.List[string]]::new()
    foreach ($k in $mineNames) { $orderedNames.Add($k) }
    if ($hasOrphans) { $orderedNames.Add('! orphans') }
    foreach ($k in (_sl_sorted_names $tabNames)) { $orderedNames.Add($k) }
    foreach ($k in (_sl_sorted_names $freeNames)) { $orderedNames.Add($k) }

    # One agent per line. A group with a single agent keeps it on the heading
    # line to save rows; a busier group gets a heading and then one indented
    # line per agent, children nested under their parent, so ten workers under
    # one launcher are ten short lines instead of one that runs off the page.
    $agentLine = {
        param($a, [int]$depth)
        $bc = if ($brandColor[$a.Brand]) { $brandColor[$a.Brand] } else { '38;5;250' }
        $plain = "$($a.Brand) $($a.Pid)"
        $b = (C $bc $a.Brand) + (C '38;5;244' " $($a.Pid)")
        if ($a.Pid -eq $claudePid) { $b += (C '38;5;114' ' (me)'); $plain += ' (me)' }
        if ($a.Model) { $b += (C '38;5;252' " $($a.Model)"); $plain += " $($a.Model)" }
        if ($a.Origin -ne 'tty') { $b += (C '38;5;209' " $($a.Origin)"); $plain += " $($a.Origin)" }
        if ($a.Orphan) { $t = $(if ($a.OrphanOf) { " was child of $($a.OrphanOf)" } else { ' parent gone' }); $b += (C '38;5;203' $t); $plain += $t }
        $b += (C '38;5;240' " $(AgeStr $a.AgeSec)"); $plain += " $(AgeStr $a.AgeSec)"
        $ind = '      ' + ('  ' * $depth)
        $conn = if ($depth -gt 0) { '`- ' } else { '' }
        return @{ a = ($ind + (C '38;5;240' $conn) + $b); n = ($ind.Length + $conn.Length + $plain.Length) }
    }

    $lines = 0
    $groupsShown = 0
    $truncated = $false
    foreach ($gName in $orderedNames) {
        $members = $groups[$gName]
        $isOrphanGroup = ($gName -eq '! orphans')
        $isMine = (-not $isOrphanGroup -and $members[0].TabPid -eq $myTab -and $myTab)
        $head = if ($isMine) { '  > ' } else { '  - ' }
        $name = if ($gName.Length -gt 28) { $gName.Substring(0, 27) + '.' } else { $gName }
        $detached = -not $members[0].TabPid
        $nameColor = if ($isOrphanGroup) { '38;5;203' } elseif ($isMine) { '38;5;114' } elseif ($detached) { '38;5;209' } else { '38;5;250' }

        # order: roots (parent not in this group) first, children beneath them
        $inGroup = @{}; foreach ($m in $members) { $inGroup[$m.Pid] = $true }
        $roots = [System.Collections.Generic.List[object]]::new()
        $kidsOf = @{}
        foreach ($m in $members) {
            if (-not $m.UnderPid -or -not $inGroup.ContainsKey($m.UnderPid) -or $m.UnderPid -eq $m.Pid) { $roots.Add($m); continue }
            if (-not $kidsOf.ContainsKey($m.UnderPid)) { $kidsOf[$m.UnderPid] = [System.Collections.Generic.List[object]]::new() }
            $kidsOf[$m.UnderPid].Add($m)
        }
        $entries = [System.Collections.Generic.List[object]]::new()
        $emit = {
            param($a, [int]$d)
            $entries.Add(@{ a = $a; d = $d })
            if ($kidsOf.ContainsKey($a.Pid)) { foreach ($c in (_sl_by_age_desc $kidsOf[$a.Pid])) { & $emit $c ($d + 1) } }
        }
        foreach ($r in (_sl_by_age_desc $roots)) { & $emit $r 0 }

        if ($entries.Count -eq 1) {
            if ($lines -ge $maxRows) { $truncated = $true; break }
            $one = & $agentLine $entries[0].a 0
            $row = (C '38;5;240' $head) + (C $nameColor ('{0,-28} ' -f $name)) + ($one.a.TrimStart())
            $left.Add(@{ a = $row; n = 4 + 29 + ($one.n - 6) })
            $lines++
        } else {
            if ($lines -ge $maxRows) { $truncated = $true; break }
            $left.Add(@{ a = ((C '38;5;240' $head) + (C $nameColor $name) + (C '38;5;240' "  ($($entries.Count))")); n = 4 + $name.Length + 5 })
            $lines++
            $shownHere = 0
            # NB: not $e - PowerShell variables are case-insensitive and $E is
            # the escape character the colour helper relies on.
            foreach ($ent in $entries) {
                if ($lines -ge $maxRows) { $truncated = $true; break }
                $left.Add((& $agentLine $ent.a $ent.d))
                $lines++; $shownHere++
            }
            if ($shownHere -lt $entries.Count) {
                $t = "        +{0} more in this group" -f ($entries.Count - $shownHere)
                $left.Add(@{ a = (C '38;5;240' $t); n = $t.Length })
            }
        }
        $groupsShown++
        if ($truncated) { break }
    }
    if ($groupsShown -lt $orderedNames.Count) {
        $t = "  +{0} more group(s) - run 'agents', or raise statusRows in config.json" -f ($orderedNames.Count - $groupsShown)
        $left.Add(@{ a = (C '38;5;240' $t); n = $t.Length })
    }
}

# ---- usage: a right-aligned column, read straight from the cache files ------
# Read the cached JSON directly - NO module import. The usage cache is just
# files (codex in usage.json, one file per claude account), so parse them here.
# The panel / `usage` command keep those files current; the status line never
# probes.
function _sl_left { param($resetsAt)
    if (-not $resetsAt) { return '' }
    try { $d = ([datetime]$resetsAt) - $now } catch { return '' }
    if ($d.TotalSeconds -le 0) { return 'now' }
    if ($d.TotalDays -ge 1) { return "$([int]$d.TotalDays)d" }
    if ($d.TotalHours -ge 1) { return "$([int]$d.TotalHours)h" }
    return "$([int]$d.TotalMinutes)m"
}
function _sl_new_sub([string]$prov) {
    $parts = $prov -split '\s+', 2
    [pscustomobject]@{ Provider = $prov; Brand = $parts[0]; Acct = "$($parts[1])"; SessionPct = $null; SessionLeft = ''; WeeklyPct = $null; WeeklyLeft = ''; Pools = @(); Active = $false }
}
# One entry per subscription, seeded so idle accounts (no open session) still
# show; model pools (fable, gpt-reserve, spend) nest underneath.
$subList = [ordered]@{}
$seed = [System.Collections.Generic.List[string]]::new()
foreach ($s in $accounts) { $seed.Add("$($s.Provider)") }
$subsJ = _sl_read (Join-Path $stateDir 'subscriptions.json')
if ($subsJ) { foreach ($s in @($subsJ)) { $seed.Add("$s") } }
foreach ($prov in $seed) {
    if ($prov -and -not $subList.Contains($prov)) { $subList[$prov] = _sl_new_sub $prov }
}
try {
    $urows = [System.Collections.Generic.List[object]]::new()
    $d = _sl_read (Join-Path $stateDir 'usage.json')
    if ($d) { foreach ($r in @($d.Rows)) { if ($r -and $r.Provider -notlike 'claude*') { $urows.Add($r) } } }
    $cfiles = [IO.Directory]::GetFiles($stateDir, 'usage-claude-*.json')
    [Array]::Sort($cfiles, [StringComparer]::OrdinalIgnoreCase)
    foreach ($cfp in $cfiles) {
        $d = _sl_read $cfp
        if (-not $d) { continue }
        $acct = if ($d.account) { "$($d.account)" } else { ([IO.Path]::GetFileNameWithoutExtension($cfp) -replace '^usage-claude-', '') }
        try { $acct = Resolve-AiClaudeAccount -Tag $acct -Email "$($d.email)" -Accounts $accounts } catch { }
        $known = $accounts | Where-Object { $_.Kind -eq 'claude' -and $_.Id -eq $acct } | Select-Object -First 1
        $prov = if ($known) { $known.Provider } elseif ($acct -and $acct -ne 'default') { "claude $acct" } else { 'claude' }
        foreach ($pp in $d.rate_limits.PSObject.Properties) {
            $k = $pp.Name; $w = $pp.Value
            if (-not $w -or $null -eq $w.used_percentage) { continue }
            $reset = if ($w.resets_at) { [DateTimeOffset]::FromUnixTimeSeconds([long]$w.resets_at).LocalDateTime } else { $null }
            $window = switch ($k) { 'five_hour' { 'session' } 'seven_day' { 'weekly' } default { '' } }
            $pool = switch ($k) { 'five_hour' { 'claude' } 'seven_day' { 'claude' } 'spend_limit' { 'spend' } default { $k } }
            $urows.Add([pscustomobject]@{ Provider = $prov; Pool = $pool; UsedPct = [double]$w.used_percentage; Window = $window; ResetsAt = $reset; Note = $null })
        }
    }
    # stable sort by Provider, then Window (culture, case-insensitive - what
    # `Sort-Object Provider, Window` did), without the cmdlet
    $sorted = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $urows) {
        $k = $sorted.Count
        while ($k -gt 0) {
            $c = [string]::Compare("$($sorted[$k - 1].Provider)", "$($r.Provider)", [StringComparison]::CurrentCultureIgnoreCase)
            if ($c -eq 0) { $c = [string]::Compare("$($sorted[$k - 1].Window)", "$($r.Window)", [StringComparison]::CurrentCultureIgnoreCase) }
            if ($c -le 0) { break }
            $k--
        }
        $sorted.Insert($k, $r)
    }
    foreach ($r in $sorted) {
        $prov = "$($r.Provider)"
        if (-not $subList.Contains($prov)) { $subList[$prov] = _sl_new_sub $prov }
        $ent = $subList[$prov]
        $ent.Active = $true
        $pct = [int][Math]::Round($r.UsedPct)
        $lft = (_sl_left $r.ResetsAt)
        $isMain = ("$($r.Pool)" -eq $ent.Brand -or "$($r.Pool)" -in 'claude', 'codex')
        if ($isMain -and "$($r.Window)" -ne 'spend') {
            $w = "$($r.Window)"
            $isWeekly = ($w -match 'week|wk') -or ($w -match '^\d+d$' -and [int]($w -replace 'd', '') -ge 2)
            if ($isWeekly) { $ent.WeeklyPct = $pct; $ent.WeeklyLeft = $lft } else { $ent.SessionPct = $pct; $ent.SessionLeft = $lft }
        }
        else {
            $nm = if ("$($r.Window)" -eq 'spend') { 'spend' } else { "$($r.Pool)" }
            $dup = $false
            foreach ($pl in $ent.Pools) { if ($pl.Name -eq $nm) { $dup = $true; break } }
            if (-not $dup) { $ent.Pools += [pscustomobject]@{ Name = $nm; Pct = $pct; Left = $lft; Note = $r.Note } }
        }
    }
} catch { }

$cols = 0; try { $cols = [int]$env:COLUMNS } catch { }
if ($cols -le 0) { $cols = 140 }
$usageW = 40
$leftW = $cols - $usageW - 2
$rightRows = [System.Collections.Generic.List[object]]::new()
if ($subList.Count) {
    $pctC = { param($p) if ($null -eq $p) { '38;5;240' } elseif ($p -ge 95) { '38;5;203' } elseif ($p -ge 75) { '38;5;179' } else { '38;5;108' } }
    $rightRows.Add(@{ a = (C '38;5;240' ('{0,-13}{1,-9}{2}' -f 'usage', 'session', 'weekly')); n = 40 })
    foreach ($ent in $subList.Values) {
        $prov = (_sl_clean ('{0} {1}' -f $ent.Brand, $ent.Acct)).Trim()
        $st = if ($null -eq $ent.SessionPct) { '   -' } else { ('{0,3}%' -f $ent.SessionPct) }
        $wt = if ($null -eq $ent.WeeklyPct) { '   -' } else { ('{0,3}%' -f $ent.WeeklyPct) }
        $idle = if (-not $ent.Active) { ' idle' } else { '' }
        $txt = ('{0,-13}{1} {2,-4}{3} {4,-4}{5}' -f $prov, $st, $ent.SessionLeft, $wt, $ent.WeeklyLeft, $idle)
        $provCol = if ($ent.Active) { '38;5;250' } else { '38;5;240' }
        $a = (C $provCol ('{0,-13}' -f $prov)) + (C (& $pctC $ent.SessionPct) $st) + (C '38;5;240' (' {0,-4}' -f $ent.SessionLeft)) + (C (& $pctC $ent.WeeklyPct) $wt) + (C '38;5;240' (' {0,-4}' -f $ent.WeeklyLeft)) + (C '38;5;240' $idle)
        $rightRows.Add(@{ a = $a; n = $txt.Length })
        foreach ($p in $ent.Pools) {
            $lft = if ($p.Left) { "($(_sl_clean $p.Left))" } else { '' }
            $pName = _sl_clean $p.Name
            $txt2 = ('   {0,-12}{1,3}%  {2}' -f $pName, $p.Pct, $lft)
            $a2 = (C '38;5;44' ('   {0,-12}' -f $pName)) +(C (& $pctC $p.Pct) ('{0,3}%' -f $p.Pct)) + (C '38;5;240' ('  {0}' -f $lft))
            if ($p.Note) { $a2 += (C '38;5;71' (" $($p.Note)")) }
            $rightRows.Add(@{ a = $a2; n = $txt2.Length })
        }
    }
}

$n = [Math]::Max($left.Count, $rightRows.Count)
for ($i = 0; $i -lt $n; $i++) {
    $l = if ($i -lt $left.Count) { $left[$i] } else { @{ a = ''; n = 0 } }
    if ($i -lt $rightRows.Count -and $leftW -gt 40) {
        $pad = $leftW - $l.n
        if ($pad -lt 2) { $pad = 2 }
        Write-Output ($l.a + (' ' * $pad) + $rightRows[$i].a)
    } else {
        Write-Output $l.a
    }
}
