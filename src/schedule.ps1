#requires -Version 7.0
# ============================================================================
# Timers and cron for the shell
# ============================================================================
# A one-shot timer (with optional repeat), and a standard cron. Jobs are JSON
# files under %LOCALAPPDATA%\AIAgents\jobs. A single hidden pwsh loop (the
# scheduler) fires due jobs. A job runs in 'silent' mode (hidden, output to a
# log) or 'full' mode (a visible terminal tab). Any AI can create, list and
# remove jobs from its own shell; nothing here opens a window unless a full-mode
# job fires.
# ============================================================================

$script:AiJobDir       = Join-Path $env:LOCALAPPDATA 'AIAgents\jobs'
$script:AiJobLogDir    = Join-Path $env:LOCALAPPDATA 'AIAgents\jobs\logs'
$script:AiSchedState   = Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.json'
# Working directory for detached workers. The folder name contains 'keepalive' so process reapers that honour that token leave scheduled work alone.
$script:AiKeepaliveDir = Join-Path $env:LOCALAPPDATA 'AIAgents\keepalive'
$script:AiJobLogKeep   = 0           # preserve logs unless an owner supplies retention
$script:AiSkipLogged   = @{}         # job id -> last time a skip was logged (throttle)

function _ai-job-dir {
    foreach ($d in $script:AiJobDir, $script:AiJobLogDir) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d -ErrorAction SilentlyContinue | Out-Null }
    }
    return $script:AiJobDir
}

function _ai-keepalive-dir {
    if (-not (Test-Path -LiteralPath $script:AiKeepaliveDir)) { New-Item -ItemType Directory -Force -Path $script:AiKeepaliveDir -ErrorAction SilentlyContinue | Out-Null }
    return $script:AiKeepaliveDir
}

# One line to the scheduler log (%LOCALAPPDATA%\AIAgents\scheduler.log). Never
# writes to the console: the daemon has no window and callers may be piping.
function _ai-sched-log {
    param([string]$Message)
    try {
        $p = if ($script:AiSchedLog) { $script:AiSchedLog } else { Join-Path $env:LOCALAPPDATA 'AIAgents\scheduler.log' }
        $d = Split-Path -Parent $p
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d -ErrorAction SilentlyContinue | Out-Null }
        Add-Content -LiteralPath $p -Value ("{0} {1}" -f (Get-Date).ToString('o'), $Message) -Encoding utf8
    } catch { }
}

# Single-quote a string for embedding in a PowerShell command line: nothing
# inside '...' is expanded, so a prompt containing $, $(...) or " arrives as
# typed. PowerShell also treats U+2018-U+201B as single quotes, so escape via
# the engine's own helper rather than doubling only the ASCII quote.
function _ai-sq { param([string]$Text) return "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([string]$Text) + "'" }

# Job ids are the first 8 hex chars of a 'N'-format GUID. Anything else is
# refused before it is joined into a path (no traversal via a crafted id).
function _ai-job-id-check { param([string]$Id) if ("$Id" -cnotmatch '^[0-9a-f]{8}$') { throw 'bad job id' } return $Id }

# Detached GUI broker owns the hidden child and keeps complete output/exit logs.
function _ai-spawn-detached {
    param([string]$PwshCommand)
    try {
        if (-not (Get-Command Start-AiHiddenWorker -ErrorAction SilentlyContinue)) {
            . (Join-Path $PSScriptRoot 'hidden.ps1')
        }
        return Start-AiHiddenWorker -Command $PwshCommand -WorkingDirectory (_ai-keepalive-dir)
    } catch {
        _ai-sched-log "spawn failed: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
# Silent mode: are we allowed to touch the screen?
# ---------------------------------------------------------------------------
# An AI driving the toolkit from its tool shell, a scheduled job, or anything
# with redirected stdio, must not pop panels or steal focus. Callers check this
# before any visible action.
$script:AiAncestorAgent = $null      # cached for the process lifetime: $true/$false once computed

# Walk ParentProcessId upwards; true if any ancestor is an AI agent CLI. Each
# hop checks the parent was created no later than the child, so a recycled pid
# cannot masquerade as an ancestor. Result cached in $script: (ancestry cannot
# change while we run).
function _ai-ancestor-is-agent {
    if ($null -ne $script:AiAncestorAgent) { return $script:AiAncestorAgent }
    $result = $false
    try {
        $agentRx = '^(claude|codex|gemini|copilot|cursor-agent|aider|goose)(\.exe|\.cmd)?$'
        $cur = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $PID" -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction Stop
        $seen = @{}
            while ($cur) {
            $ppid = [int]$cur.ParentProcessId
            if ($ppid -le 4 -or $seen.ContainsKey($ppid)) { break }
            $seen[$ppid] = $true
            $parent = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ppid" -Property ProcessId, ParentProcessId, Name, CreationDate -ErrorAction Stop
            if (-not $parent) { break }
            # pid reuse guard: a real parent was created no later than its child
            if ($parent.CreationDate -and $cur.CreationDate -and $parent.CreationDate -gt $cur.CreationDate) { break }
            if ("$($parent.Name)" -match $agentRx) { $result = $true; break }
            $cur = $parent
        }
    } catch { $result = $false }
    $script:AiAncestorAgent = $result
    return $result
}

function Test-AiSilent {
    [CmdletBinding()]
    param()
    # Cheap checks first (env, console state); the ancestry walk (WMI) only runs
    # when everything else says "interactive", and its result is cached.
    if ($env:AIAGENTS_SILENT) { return $true }
    if ($env:AIAGENTS_OWNER_PID -and $env:AIAGENTS_OWNER_PID -ne [string]$PID) { return $true }
    if ([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-(NonI|noni)' }) { return $true }
    foreach ($v in 'CLAUDECODE', 'CLAUDE_CODE_CHILD_SESSION', 'CODEX_SANDBOX', 'AIAGENTS_AGENT') {
        if ([Environment]::GetEnvironmentVariable($v)) { return $true }   # inside an AI agent's tool shell
    }
    if (-not $env:WT_SESSION) { return $true }                 # not in Windows Terminal - nothing to split anyway
    try { if ([Console]::IsOutputRedirected -or [Console]::IsInputRedirected) { return $true } } catch { }
    try { if (-not [Environment]::UserInteractive) { return $true } } catch { }
    if (_ai-ancestor-is-agent) { return $true }               # an AI agent is somewhere above us
    return $false
}

# ---------------------------------------------------------------------------
# Cron: five fields (min hour dom mon dow), '*', 'a,b', 'a-b', '*/n', 'a/n'
# (= a..max step n), month names JAN..DEC and day names SUN..SAT (any case).
# dow 0/7=Sun. Vixie semantics for dom/dow: a field is "restricted" only when it
# does not START with '*'; when both are restricted either matching fires (OR),
# otherwise both must match (AND).
# ---------------------------------------------------------------------------
$script:AiCronMonthNames = @{ JAN = 1; FEB = 2; MAR = 3; APR = 4; MAY = 5; JUN = 6; JUL = 7; AUG = 8; SEP = 9; OCT = 10; NOV = 11; DEC = 12 }
$script:AiCronDayNames   = @{ SUN = 0; MON = 1; TUE = 2; WED = 3; THU = 4; FRI = 5; SAT = 6 }

function _ai-cron-parse-field {
    param([string]$Field, [int]$Min, [int]$Max, [hashtable]$Names)
    $set = [System.Collections.Generic.HashSet[int]]::new()
    $text = $Field
    if ($Names) {
        $text = [regex]::Replace($text, '[A-Za-z]+', {
            param($m)
            $k = $m.Value.ToUpperInvariant()
            if ($Names.ContainsKey($k)) { return [string]$Names[$k] }
            throw "bad cron name '$($m.Value)' in field '$Field'"
        }.GetNewClosure())
    }
    foreach ($part in ($text -split ',')) {
        $step = 1; $range = $part
        if ($part -match '^(.*)/(\d+)$') { $range = $Matches[1]; $step = [int]$Matches[2] }
        if ($step -lt 1) { throw "bad cron step in '$Field'" }
        $lo = $Min; $hi = $Max
        if ($range -eq '*' -or $range -eq '') { }
        elseif ($range -match '^(\d+)-(\d+)$') { $lo = [int]$Matches[1]; $hi = [int]$Matches[2] }
        elseif ($range -match '^\d+$') {
            $lo = [int]$range
            # Vixie: a single value with a step ('5/15') means from that value to the max
            $hi = if ($part -match '/') { $Max } else { $lo }
        }
        else { throw "bad cron field '$Field'" }
        if ($lo -lt $Min -or $hi -gt $Max -or $lo -gt $hi) { throw "cron value out of range in '$Field' ($Min-$Max)" }
        for ($v = $lo; $v -le $hi; $v += $step) { [void]$set.Add($v) }
    }
    # Comma keeps the HashSet intact; a bare return unrolls it to its elements,
    # which then read back as a scalar or a fixed-size array.
    return , $set
}

function Test-AiCronMatch {
    <#.SYNOPSIS True if $When (default now, seconds ignored) matches a 5-field cron.#>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Cron, [datetime]$When = (Get-Date))
    $f = @($Cron.Trim() -split '\s+')
    if ($f.Count -ne 5) { throw "cron needs 5 fields (min hour day-of-month month day-of-week), got $($f.Count)" }
    $min = _ai-cron-parse-field $f[0] 0 59
    $hr  = _ai-cron-parse-field $f[1] 0 23
    $dom = _ai-cron-parse-field $f[2] 1 31
    $mon = _ai-cron-parse-field $f[3] 1 12 $script:AiCronMonthNames
    $dow = _ai-cron-parse-field $f[4] 0 7  $script:AiCronDayNames
    if ($dow.Contains(7)) { [void]$dow.Add(0) }
    if (-not $min.Contains($When.Minute)) { return $false }
    if (-not $hr.Contains($When.Hour)) { return $false }
    if (-not $mon.Contains($When.Month)) { return $false }
    # Vixie rule: a dom/dow field is restricted only when it does not start with
    # '*' ('*/2' is NOT restricted). Both restricted -> OR; otherwise AND.
    $domRestricted = -not $f[2].StartsWith('*'); $dowRestricted = -not $f[4].StartsWith('*')
    $domOk = $dom.Contains($When.Day)
    $dowOk = $dow.Contains([int]$When.DayOfWeek)
    if ($domRestricted -and $dowRestricted) { return ($domOk -or $dowOk) }
    return ($domOk -and $dowOk)
}

# ---------------------------------------------------------------------------
# Job records
# ---------------------------------------------------------------------------
function _ai-parse-interval {
    param([string]$Text)   # 90, 5m, 2h, 1d, 30s
    if ($Text -match '^(\d+)\s*([smhd]?)$') {
        $n = [int]$Matches[1]
        switch ($Matches[2]) {
            's' { return $n }
            'm' { return $n * 60 }
            'h' { return $n * 3600 }
            'd' { return $n * 86400 }
            default { return $n }   # bare number = seconds
        }
    }
    throw "bad interval '$Text' (use 30s, 5m, 2h, 1d, or a number of seconds)"
}

# -At for New-AiTimer: "HH:mm" (today, or tomorrow if already past),
# "tomorrow HH:mm", or any full datetime. Always local time.
function _ai-parse-at {
    param([string]$Text, [datetime]$Now = (Get-Date))
    $t = "$Text".Trim()
    if (-not $t) { throw 'empty -At' }
    $timeRx = '^(\d{1,2}):(\d{2})(?::(\d{2}))?$'
    if ($t -match '^(?i)tomorrow(?:\s+(.+))?$') {
        $rest = $Matches[1]
        if (-not $rest) { return $Now.Date.AddDays(1).Add($Now.TimeOfDay) }
        if ($rest -notmatch $timeRx) { throw "bad -At '$Text' (use 'tomorrow HH:mm')" }
        $h = [int]$Matches[1]; $m = [int]$Matches[2]; $s = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
        if ($h -gt 23 -or $m -gt 59 -or $s -gt 59) { throw "bad -At '$Text'" }
        return $Now.Date.AddDays(1).AddHours($h).AddMinutes($m).AddSeconds($s)
    }
    if ($t -match $timeRx) {
        $h = [int]$Matches[1]; $m = [int]$Matches[2]; $s = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
        if ($h -gt 23 -or $m -gt 59 -or $s -gt 59) { throw "bad -At '$Text'" }
        $when = $Now.Date.AddHours($h).AddMinutes($m).AddSeconds($s)
        if ($when -le $Now) { $when = $when.AddDays(1) }
        return $when
    }
    $parsed = [datetime]::MinValue
    $ok = [datetime]::TryParse($t, [cultureinfo]::CurrentCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed)
    if (-not $ok) { $ok = [datetime]::TryParse($t, [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed) }
    if (-not $ok) { throw "bad -At '$Text' (use HH:mm, 'tomorrow HH:mm', or a full date and time)" }
    $parsed = $parsed.ToLocalTime()
    if ($parsed -le $Now) { throw "-At '$Text' is in the past" }
    return $parsed
}

function _ai-job-save { param($Job) $id = _ai-job-id-check "$($Job.Id)"; [void](_ai-job-dir); ($Job | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath (Join-Path $script:AiJobDir "$id.json") -Encoding utf8 }
function _ai-job-load { param([string]$Id) $f = Join-Path $script:AiJobDir "$(_ai-job-id-check $Id).json"; if (Test-Path -LiteralPath $f) { try { return (Get-Content -LiteralPath $f -Raw | ConvertFrom-Json) } catch { } } return $null }
# Set a field on a job record even if an older record lacks the property.
function _ai-job-set { param($Job, [string]$Field, $Value) $Job | Add-Member -NotePropertyName $Field -NotePropertyValue $Value -Force }
function _ai-job-get { param($Job, [string]$Field) if ($Job.PSObject.Properties[$Field]) { return $Job.$Field } return $null }

function Get-AiJob {
    <#.SYNOPSIS All scheduled jobs.#>
    [CmdletBinding()] param([switch]$IncludeDone)
    [void](_ai-job-dir)
    $jobs = @(Get-ChildItem -LiteralPath $script:AiJobDir -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
        try { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json } catch { }
    })
    if (-not $IncludeDone) { $jobs = @($jobs | Where-Object { $_.State -ne 'done' }) }
    return $jobs | Sort-Object NextRun
}

# Build the command a job runs. -Claude/-Codex are sugar for the headless
# invocation of each CLI; -Command is a raw shell line. Prompts are embedded
# single-quoted so `$`, `$(...)` and `"` in a prompt reach the CLI literally.
function _ai-build-jobcmd {
    param([string]$Command, [string]$Claude, [string]$Codex, [string]$Resume, [string]$CodexModel, [string]$ClaudeModel, [string]$CodexHome, [int]$TargetPid, [string]$Submit = 'enter', [string]$SessionId, [switch]$Unsafe)
    if ($Submit -notin @('enter','tab','auto')) { throw '-Submit must be enter, tab, or auto' }
    if ($TargetPid -lt 0) { throw '-TargetPid must be a live positive PID' }
    if ($TargetPid -gt 0) {
        if (-not $Codex -or $Command -or $Claude -or $Resume -or $CodexModel) { throw '-TargetPid requires -Codex text and cannot be combined with another action, -Resume, or -CodexModel' }
        if ($Codex -match '[\x00-\x1f]') { throw '-Codex text for a live PID must be one printable line' }
        $target = Get-Process -Id $TargetPid -ErrorAction Stop
        if ($target.ProcessName -ne 'codex') { throw "PID $TargetPid is not a Codex process" }
        # Only inject into the current user's own Codex, never another account's.
        if (-not (_ai-owner-is-me $TargetPid)) { throw "PID $TargetPid is not owned by the current user" }
        $createdFiletime = $target.StartTime.ToUniversalTime().Ticks - 504911232000000000L
        $pythonw = Get-AiPythonw
        $injector = Join-Path $PSScriptRoot '..\bin\console-inject.py'
        $log = Join-Path $script:AiJobLogDir "console-$TargetPid.jsonl"
        $sessionArgs = ''
        if ($SessionId -or $Submit -eq 'auto') {
            $parsedSession = [guid]::Empty
            if (-not $SessionId -or -not [guid]::TryParse($SessionId, [ref]$parsedSession)) { throw '-SessionId must be an exact UUID for -Submit auto' }
            if (-not $CodexHome -or -not [IO.Path]::IsPathFullyQualified($CodexHome)) { throw '-CodexHome must be an absolute path for -Submit auto' }
            $sessionFiles = @(Get-ChildItem -LiteralPath (Join-Path $CodexHome 'sessions') -Recurse -File -Filter "*$SessionId.jsonl" -ErrorAction Stop)
            if ($sessionFiles.Count -ne 1) { throw "Expected one saved Codex session $SessionId in $CodexHome; found $($sessionFiles.Count)" }
            $lockFile = Join-Path $CodexHome "thread-writer-locks\$SessionId.lock"
            if (-not (Test-Path -LiteralPath $lockFile)) { throw "Codex session lock missing: $lockFile" }
            $sessionArgs = " --session-file $(_ai-sq $sessionFiles[0].FullName) --lock-file $(_ai-sq $lockFile)"
        }
        # The message travels as base64 UTF-8 so no byte of it is ever parsed by a shell or argparse.
        $messageB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Codex))
        $line = "& $(_ai-sq $pythonw) -I $(_ai-sq $injector) --pid $TargetPid --created-filetime $createdFiletime --message-b64 $(_ai-sq $messageB64) --submit $Submit$sessionArgs --log $(_ai-sq $log); if (`$LASTEXITCODE -ne 0) { throw $(_ai-sq "console injection failed; see $log") }"
        return @{ Kind = 'console'; Line = $line }
    }
    if ($SessionId -or $Submit -eq 'auto') { throw '-SessionId and -Submit auto require -TargetPid' }
    if ($CodexHome -and (-not $Codex -or -not [IO.Path]::IsPathFullyQualified($CodexHome))) { throw '-CodexHome needs -Codex and an absolute path' }
    if ($Command) {
        if ($Resume) { throw '-Resume requires -Claude or -Codex, not -Command' }
        return @{ Kind = 'shell'; Line = $Command }
    }
    # Permission/sandbox bypass flags only on explicit -Unsafe. '--' ends option
    # parsing so a prompt that starts with '-' is never read as a flag.
    if ($Claude) {
        $u = if ($Unsafe) { ' --dangerously-skip-permissions' } else { '' }
        $m = if ($ClaudeModel) { " --model $(_ai-sq $ClaudeModel)" } else { '' }
        $r = if ($Resume) { " --resume $(_ai-sq $Resume)" } else { '' }
        return @{ Kind = 'claude'; Line = "claude$u$m$r -p -- $(_ai-sq $Claude)" }
    }
    if ($Codex) {
        $u = if ($Unsafe) { ' --dangerously-bypass-approvals-and-sandbox' } else { '' }
        $m = if ($CodexModel) { " --model $(_ai-sq $CodexModel)" } else { '' }
        $codexHomePrefix = if ($CodexHome) { "`$env:CODEX_HOME=$(_ai-sq $CodexHome); " } else { '' }
        if ($Resume) {
            $session = [guid]::Empty
            if (-not [guid]::TryParse($Resume, [ref]$session)) { throw 'Codex -Resume requires an exact session UUID' }
            return @{ Kind = 'codex'; Line = "${codexHomePrefix}codex exec resume --skip-git-repo-check$u$m -- $(_ai-sq $Resume) $(_ai-sq $Codex)" }
        }
        return @{ Kind = 'codex'; Line = "${codexHomePrefix}codex exec --skip-git-repo-check$u$m -- $(_ai-sq $Codex)" }
    }
    throw 'give -Command, -Claude, or -Codex'
}

# -Full opens a NEW terminal window/tab on EVERY fire. Warn always; refuse for
# unbounded repeats (every/cron) unless -MaxRuns caps them.
function _ai-check-full {
    param([switch]$Full, [bool]$Repeating, [int]$MaxRuns)
    if (-not $Full) { return }
    Write-Warning 'full mode opens a NEW terminal window on EVERY fire'
    if ($Repeating -and $MaxRuns -le 0) { throw '-Full with -Repeat or cron opens a new terminal window on every fire; give -MaxRuns <n> to cap it, or drop -Full' }
}

function New-AiTimer {
    <#
    .SYNOPSIS
      A one-shot timer that fires once after a delay (or at a time), optionally repeating.
    .DESCRIPTION
      aitimer 5m -Claude "check the deploy and summarise"        # once, silent
      aitimer 30s -Command "git fetch" -Repeat                   # every 30s
      aitimer 2h -Codex "run the nightly report" -Full          # in a visible tab
      aitimer -At 09:30 -Claude "morning summary"               # today 09:30 (tomorrow if past)
      aitimer -At "tomorrow 07:00" -In 1d -Repeat -MaxRuns 5    # 07:00 daily, five times
    .PARAMETER In
      Delay before the first (and, without -Repeat, only) fire: 30s, 5m, 2h, 1d.
      With -At it is the repeat interval instead.
    .PARAMETER At
      Fire at a time: "HH:mm" (today, or tomorrow if already past), "tomorrow HH:mm",
      or a full date and time. Local time.
    .PARAMETER Repeat
      Keep firing every <In> instead of once.
    .PARAMETER MaxRuns
      Stop (state 'done') after this many fires.
    .PARAMETER Full
      Fire in a visible terminal tab (which gets its own panel). Default: silent.
      Opens a NEW window on every fire, so with -Repeat it requires -MaxRuns.
    .PARAMETER Name
      A label, so `jobs` reads well.
    .PARAMETER Unsafe
      Run -Claude/-Codex with their permission/sandbox bypass flags. Off by default.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$In,
        [string]$At,
        [string]$Command, [string]$Claude, [string]$Codex,
        [string]$Resume, [string]$ClaudeModel, [string]$CodexModel, [string]$CodexHome, [Alias('Pid')][int]$TargetPid, [string]$Submit = 'enter', [string]$SessionId,
        [switch]$Repeat, [switch]$Full, [string]$Name, [string]$Cwd,
        [int]$MaxRuns = 0, [switch]$Unsafe
    )
    if (-not $In -and -not $At) { throw 'give a delay (30s, 5m, 2h, 1d) or -At HH:mm' }
    if ($Repeat -and -not $In) { throw '-Repeat needs an interval: -In 5m' }
    if ($MaxRuns -lt 0) { throw '-MaxRuns must be 0 (unlimited) or positive' }
    $secs = if ($In) { _ai-parse-interval $In } else { $null }
    $now = Get-Date
    $first = if ($At) { _ai-parse-at -Text $At -Now $now } else { $now.AddSeconds($secs) }
    _ai-check-full -Full:$Full -Repeating ([bool]$Repeat) -MaxRuns $MaxRuns
    $cmd = _ai-build-jobcmd -Command $Command -Claude $Claude -Codex $Codex -Resume $Resume -CodexModel $CodexModel -ClaudeModel $ClaudeModel -CodexHome $CodexHome -TargetPid $TargetPid -Submit $Submit -SessionId $SessionId -Unsafe:$Unsafe
    $job = [pscustomobject]@{
        Id      = [guid]::NewGuid().ToString('N').Substring(0, 8)
        Name    = if ($Name) { $Name } else { "$($cmd.Kind) timer" }
        Type    = if ($Repeat) { 'every' } else { 'once' }
        Interval = $secs
        Cron    = $null
        Mode    = if ($Full) { 'full' } else { 'silent' }
        CmdKind = $cmd.Kind
        Command = $cmd.Line
        Cwd     = if ($Cwd) { $Cwd } else { (Get-Location).Path }
        Created = $now.ToString('o')
        CreatedBy = "$($env:AIAGENTS_AGENT)"          # an AI may stamp who scheduled it
        NextRun = $first.ToString('o')
        LastRun = $null
        Runs    = 0
        MaxRuns = $MaxRuns
        LastPid = $null
        LastPidStart = $null
        State   = 'scheduled'
    }
    _ai-job-save $job
    Start-AiScheduler | Out-Null
    if (-not (Test-AiSilent)) {
        $whenTxt = if ($At) { "at $($first.ToString('yyyy-MM-dd HH:mm'))" } else { "in $In" }
        Write-Host ("scheduled '{0}' [{1}] {2} {3}, mode {4}. id {5}" -f $job.Name, $job.CmdKind, $job.Type, $whenTxt, $job.Mode, $job.Id) -ForegroundColor DarkGray
    }
    return $job.Id
}

function New-AiCron {
    <#
    .SYNOPSIS
      A standard 5-field cron job.
    .DESCRIPTION
      aicron "0 9 * * 1-5" -Claude "morning standup notes"     # weekdays 09:00
      aicron "*/15 * * * *" -Command "git fetch"
      aicron "0 8 * * MON-FRI" -Codex "standup" -MaxRuns 10
    .PARAMETER Command
      Run this raw PowerShell command as written.
    .PARAMETER Claude
      Run this prompt with the Claude CLI.
    .PARAMETER Codex
      Run this prompt with the Codex CLI.
    .PARAMETER Resume
      Resume a Claude session or the exact Codex session UUID.
    .PARAMETER ClaudeModel
      Select the Claude CLI model.
    .PARAMETER CodexModel
      Select the Codex CLI model.
    .PARAMETER CodexHome
      Set CODEX_HOME to this absolute path for Codex.
    .PARAMETER TargetPid
      Send Codex text to this live Codex process ID.
    .PARAMETER Submit
      Submit live-PID text with enter, tab, or auto.
    .PARAMETER SessionId
      Exact Codex session UUID, required for -Submit auto.
    .PARAMETER Full
      Run in a visible Terminal tab; requires -MaxRuns for cron jobs.
    .PARAMETER Name
      Optional label for the scheduled job.
    .PARAMETER Cwd
      Working directory for each job run; defaults to the current directory.
    .PARAMETER Unsafe
      Add the CLI's own approval and sandbox bypass flag.
    .PARAMETER MaxRuns
      Stop (state 'done') after this many fires. Required with -Full.
    .EXAMPLE
      New-AiCron '0 9 * * 1-5' -Claude 'Summarize my calendar'
      Run the Claude prompt on weekdays at 09:00.
    .EXAMPLE
      New-AiCron '*/30 * * * *' -Command 'Get-Date' -Name clock -Cwd "$HOME\projects"
      Run the PowerShell command every 30 minutes from your projects folder.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Cron,
        [string]$Command, [string]$Claude, [string]$Codex,
        [string]$Resume, [string]$ClaudeModel, [string]$CodexModel, [string]$CodexHome, [Alias('Pid')][int]$TargetPid, [string]$Submit = 'enter', [string]$SessionId,
        [switch]$Full, [string]$Name, [string]$Cwd,
        [int]$MaxRuns = 0, [switch]$Unsafe
    )
    if ($MaxRuns -lt 0) { throw '-MaxRuns must be 0 (unlimited) or positive' }
    [void](Test-AiCronMatch -Cron $Cron -When (Get-Date))   # validates, throws on a bad expression
    _ai-check-full -Full:$Full -Repeating $true -MaxRuns $MaxRuns
    $cmd = _ai-build-jobcmd -Command $Command -Claude $Claude -Codex $Codex -Resume $Resume -CodexModel $CodexModel -ClaudeModel $ClaudeModel -CodexHome $CodexHome -TargetPid $TargetPid -Submit $Submit -SessionId $SessionId -Unsafe:$Unsafe
    $job = [pscustomobject]@{
        Id      = [guid]::NewGuid().ToString('N').Substring(0, 8)
        Name    = if ($Name) { $Name } else { "$($cmd.Kind) cron" }
        Type    = 'cron'
        Interval = $null
        Cron    = $Cron.Trim()
        Mode    = if ($Full) { 'full' } else { 'silent' }
        CmdKind = $cmd.Kind
        Command = $cmd.Line
        Cwd     = if ($Cwd) { $Cwd } else { (Get-Location).Path }
        Created = (Get-Date).ToString('o')
        CreatedBy = "$($env:AIAGENTS_AGENT)"
        NextRun = $null                       # cron is evaluated per minute, not by NextRun
        LastRun = $null
        LastMinute = $null
        Runs    = 0
        MaxRuns = $MaxRuns
        LastPid = $null
        LastPidStart = $null
        State   = 'scheduled'
    }
    _ai-job-save $job
    Start-AiScheduler | Out-Null
    if (-not (Test-AiSilent)) { Write-Host ("scheduled '{0}' [{1}] cron '{2}', mode {3}. id {4}" -f $job.Name, $job.CmdKind, $job.Cron, $job.Mode, $job.Id) -ForegroundColor DarkGray }
    return $job.Id
}

function Remove-AiJob {
    <#.SYNOPSIS Remove a scheduled job by id (or -All).#>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(ValueFromPipelineByPropertyName)][Alias('Job')][string[]]$Id, [switch]$All)
    process {
        $targets = if ($All) { @(Get-AiJob -IncludeDone | ForEach-Object { $_.Id }) } else { @($Id) }
        foreach ($t in $targets) {
            $f = Join-Path $script:AiJobDir "$(_ai-job-id-check $t).json"
            if (Test-Path -LiteralPath $f) {
                if ($PSCmdlet.ShouldProcess($t, 'remove job')) { Remove-Item -LiteralPath $f -Force; if (-not (Test-AiSilent)) { Write-Host "removed job $t" -ForegroundColor DarkGray } }
            } elseif (-not (Test-AiSilent)) { Write-Host "no job $t" -ForegroundColor DarkGray }
        }
    }
}

# ---------------------------------------------------------------------------
# Firing a job
# ---------------------------------------------------------------------------
# Is the process a job spawned last time still alive? Keyed by pid AND start
# time so a recycled pid never counts as "still running".
function _ai-job-pid-alive {
    param($Job)
    $lp = _ai-job-get $Job 'LastPid'
    if (-not $lp) { return $false }
    $p = Get-Process -Id ([int]$lp) -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    $stored = _ai-job-get $Job 'LastPidStart'
    if ($stored) {
        try {
            $delta = [Math]::Abs([long]$p.StartTime.Ticks - [long]$stored)
            if ($delta -gt [TimeSpan]::FromSeconds(2).Ticks) { return $false }   # pid reused by something else
        } catch { }
    }
    return $true
}

# Keep only the newest N log files for a job id.
function _ai-job-log-rotate {
    param([string]$Id, [int]$Keep = $script:AiJobLogKeep)
    if ($Keep -le 0) { return }
    try {
        $files = @(Get-ChildItem -LiteralPath $script:AiJobLogDir -Filter "$Id-*.log" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        if ($files.Count -gt $Keep) { $files | Select-Object -Skip $Keep | Remove-Item -Force -ErrorAction SilentlyContinue }
    } catch { _ai-sched-log "job $Id log rotate failed: $($_.Exception.Message)" }
}

function _ai-job-is-ai { param($Job) return (($Job.CmdKind -in @('claude', 'codex')) -or ("$($Job.Command)" -match '(?i)\b(claude|codex)\b')) }

function _ai-free-mb {
    try { return [int]((Get-CimInstance -ClassName Win32_OperatingSystem -Property FreePhysicalMemory -ErrorAction Stop).FreePhysicalMemory / 1024) } catch { return -1 }
}

# Log a skip at most once a minute per job (the tick is 5 s; a job blocked for
# an hour must not write 720 lines).
function _ai-job-log-skip {
    param($Job, [string]$Why)
    $k = "$($Job.Id)"
    $last = $script:AiSkipLogged[$k]
    if ($last -and ((Get-Date) - $last).TotalSeconds -lt 60) { return }
    $script:AiSkipLogged[$k] = Get-Date
    _ai-sched-log "job $k '$($Job.Name)' skipped: $Why"
}

function Invoke-AiJob {
    <#.SYNOPSIS Run a job now (the scheduler calls this; also callable by hand). Returns the spawned pid (0 if none/unknown).#>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Job)

    $jobId = _ai-job-id-check "$($Job.Id)"
    # The stored Command runs as-is, so only trust a job file the current user owns.
    $jobFile = Join-Path $script:AiJobDir "$jobId.json"
    $fileOwner = $null
    try { $fileOwner = (Get-Acl -LiteralPath $jobFile -ErrorAction Stop).Owner } catch { }
    if (-not $fileOwner -or $fileOwner -ne [Security.Principal.WindowsIdentity]::GetCurrent().Name) {
        _ai-sched-log "job $jobId skipped: job file owner '$fileOwner' is not the current user"
        return 0
    }
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $cwdSq = _ai-sq "$($Job.Cwd)"
    if ($Job.Mode -eq 'full' -and -not (Test-AiSilent)) {
        # Visible tab. Reuse the AI-tab machinery so it also gets a panel.
        if (Get-Command Start-AiTab -ErrorAction SilentlyContinue) {
            $launch = "Set-Location -LiteralPath $cwdSq -ErrorAction Stop; $($Job.Command)"
            Start-AiTab -Name "$($Job.Name)" -Launch $launch | Out-Null
        } else { throw 'AI PowerShell tab launcher is unavailable.' }
        return -1 # accepted visible launch; its shell PID belongs to Terminal
    }
    # No window: _ai-spawn-detached must hide the outer pwsh at creation; wrapping the inner command cannot fix a visible outer host.
    [void](_ai-job-dir)
    $log = Join-Path $script:AiJobLogDir "$($Job.Id)-$ts.log"
    $logSq = _ai-sq $log
    # A failed cd aborts the job (logged) rather than running in the wrong cwd.
    $inner = "`$env:AIAGENTS_SILENT='1'; try { Set-Location -LiteralPath $cwdSq -ErrorAction Stop } catch { Set-Content -LiteralPath $logSq -Value ('job aborted: cannot cd to ' + $cwdSq + ': ' + `$_.Exception.Message); exit 1 }; $($Job.Command) *>&1 | Tee-Object -FilePath $logSq"
    $spawned = _ai-spawn-detached -PwshCommand $inner
    _ai-job-log-rotate -Id $Job.Id
    return [int]$spawned
}

function _ai-job-advance {
    param($Job, [datetime]$Now)
    $Job.LastRun = $Now.ToString('o')
    $Job.Runs = [int]$Job.Runs + 1
    switch ($Job.Type) {
        'once'  { $Job.State = 'done' }
        'every' { $Job.NextRun = $Now.AddSeconds([int]$Job.Interval).ToString('o') }
        'cron'  { $Job.LastMinute = $Now.ToString('yyyy-MM-dd HH:mm') }
    }
    $max = [int](_ai-job-get $Job 'MaxRuns')
    if ($max -gt 0 -and [int]$Job.Runs -ge $max) { $Job.State = 'done' }
    _ai-job-save $Job
}

# One tick: fire everything due, advance it. Called by the scheduler loop, and
# safe to call by hand. Each job is isolated: one failing job neither aborts
# the loop nor skips the others. A job is advanced (and saved) BEFORE it is
# fired, so a crash mid-fire cannot re-fire it on the next tick.
function Invoke-AiScheduleTick {
    [CmdletBinding()] param([datetime]$Now = (Get-Date))
    $cfg = $null
    foreach ($job in (Get-AiJob)) {
        try {
            $due = $false
            switch ($job.Type) {
                'once'  { $due = ($job.NextRun -and [datetime]$job.NextRun -le $Now) }
                'every' { $due = ($job.NextRun -and [datetime]$job.NextRun -le $Now) }
                'cron'  {
                    $thisMin = $Now.ToString('yyyy-MM-dd HH:mm')
                    if ($job.LastMinute -ne $thisMin) { try { $due = Test-AiCronMatch -Cron $job.Cron -When $Now } catch { $due = $false; _ai-sched-log "job $($job.Id) bad cron '$($job.Cron)': $($_.Exception.Message)" } }
                }
            }
            if (-not $due) { continue }
            # -MaxRuns reached (defensive; _ai-job-advance normally marks it)
            $max = [int](_ai-job-get $job 'MaxRuns')
            if ($max -gt 0 -and [int]$job.Runs -ge $max) { $job.State = 'done'; _ai-job-save $job; _ai-sched-log "job $($job.Id) '$($job.Name)' done: $($job.Runs)/$max runs"; continue }
            # concurrency 1 per job: the previous fire is still running
            if (_ai-job-pid-alive $job) { _ai-job-log-skip $job "previous run (pid $(_ai-job-get $job 'LastPid')) still running"; continue }
            # memory floor for AI CLIs
            if (_ai-job-is-ai $job) {
                if (-not $cfg) { $cfg = if (Get-Command _ai-sched-config -ErrorAction SilentlyContinue) { _ai-sched-config } else { @{ MinFreeMB = 0 } } }
                $minFree = if ($null -ne $cfg.MinFreeMB) { [int]$cfg.MinFreeMB } else { 0 }
                $free = _ai-free-mb
                if ($free -ge 0 -and $free -lt $minFree) { _ai-job-log-skip $job "free memory $free MB below floor $minFree MB"; continue }
            }
            # A failed launch must remain due; do not consume a scheduled run.
            $spawned = 0
            try { $spawned = Invoke-AiJob -Job $job } catch { _ai-sched-log "job $($job.Id) '$($job.Name)' fire failed: $($_.Exception.Message)" }
            if ($spawned -ne 0) {
                _ai-job-advance -Job $job -Now $Now
            }
            if ($spawned -gt 0) {
                _ai-job-set $job 'LastPid' ([int]$spawned)
                $start = $null
                try { $start = (Get-Process -Id ([int]$spawned) -ErrorAction Stop).StartTime.Ticks } catch { }
                _ai-job-set $job 'LastPidStart' $start
                _ai-job-save $job
            }
        } catch {
            _ai-sched-log "job $($job.Id) tick error: $($_.Exception.Message)"
        }
    }
}

Set-Alias -Name aitimer -Value New-AiTimer  -Scope Global -Force
Set-Alias -Name aicron  -Value New-AiCron   -Scope Global -Force
Set-Alias -Name jobs    -Value Show-AiJob   -Scope Global -Force
