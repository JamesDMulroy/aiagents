#requires -Version 7.0
# piece.ps1 - hand ONE small, fully specified piece of work to a worker AI.
#
# Orchestrating agents tend to delegate whole jobs; whole jobs burn quota and drift.
# This gate enforces small pieces:
#   * at most 3 files the worker may touch, and a short brief
#   * a check command that proves the piece (required unless -Doc)
#   * hard caps: steps, tokens, minutes; the run is stopped when one is hit
#   * quota preflight: refuses a worker whose plan is used up and names the fallback
#   * the worker gets a scope header (only these files, no repo tours, no builds)
#   * the check runs afterwards; edits outside -Files are reported
#   * every piece is logged to %LOCALAPPDATA%\AIAgents\pieces.jsonl (tokens, result)
#
# -To is either "opencode" or the alias of a claude- or codex-type account from your
# accounts file (see README "Configuration"). An account entry may carry
#   "workerModel": default model for pieces,  "fallback": what to suggest when it is full.
#
#   pwsh -NoProfile -File bin\piece.ps1 -To opencode -Model coder `
#        -Dir C:\src\myrepo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" `
#        -BriefFile C:\src\myrepo\.tmp\slug-brief.md
#   ... -Session <id from the last run> -Brief "test_slug fails on X; fix only Y"   (continue the piece)
#
# Exit: 0 check passed (or -Doc done) | 1 check failed or no-change | 2 refused (too big / no quota / bad input)
#       3 stopped at a cap (split the piece) | 4 worker error
# -Files is comma-separated (-Files a.py,b.py). No positional parameters, so a stray value errors.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory)][string]$To,
    [string]$Model,
    [ValidateSet('', 'minimal', 'low', 'medium', 'high', 'xhigh')][string]$Effort = '',   # Codex reasoning effort
    [Parameter(Mandatory)][string]$Dir,
    [Parameter(Mandatory)][string[]]$Files,
    [string]$Check,
    [switch]$Doc,
    [string]$Brief,
    [string]$BriefFile,
    [string]$Session,
    [int]$MaxSteps = 15,
    [int]$Budget = 500000,
    [int]$TimeoutMin = 15
)
$ErrorActionPreference = 'Stop'
$Hard = @{ Files = 3; BriefChars = 4000; Steps = 30; Budget = 1500000; Minutes = 30 }
function Refuse([string]$Why) { [Console]::Error.WriteLine("piece: REFUSED - $Why"); exit 2 }

# ---- size gate ---------------------------------------------------------------
$Files = @($Files | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($Files.Count -lt 1) { Refuse 'name the 1-3 files the worker may create or edit (-Files).' }
if ($Files.Count -gt $Hard.Files) { Refuse "$($Files.Count) files. A piece touches at most $($Hard.Files). Split it into smaller pieces." }
if ($BriefFile) { $Brief = Get-Content -LiteralPath $BriefFile -Raw }
if (-not $Brief) { Refuse 'no brief (-Brief or -BriefFile).' }
if ($Brief.Length -gt $Hard.BriefChars) { Refuse "brief is $($Brief.Length) chars (max $($Hard.BriefChars)). A brief that long is a whole job: split it." }
if (-not $Check -and -not $Doc) { Refuse 'no -Check. Write the test first and pass the command that runs it (use -Doc only for prose).' }
if ($MaxSteps -lt 1 -or $MaxSteps -gt $Hard.Steps) { Refuse "-MaxSteps must be 1..$($Hard.Steps)." }
if ($Budget -lt 1 -or $Budget -gt $Hard.Budget) { Refuse "-Budget must be 1..$($Hard.Budget) tokens." }
if ($TimeoutMin -lt 1 -or $TimeoutMin -gt $Hard.Minutes) { Refuse "-TimeoutMin must be 1..$($Hard.Minutes)." }
# Model and session ids become CLI arguments: allow only plain identifier characters.
if ($Model -and $Model -notmatch '^[A-Za-z0-9][A-Za-z0-9._:/\[\]-]{0,127}$') { Refuse "-Model '$Model' has characters a model id never needs." }
if ($Session -and $Session -notmatch '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$') { Refuse "-Session '$Session' is not a plain session id." }
$Dir = (Resolve-Path -LiteralPath $Dir).ProviderPath
foreach ($f in $Files) {
    $full = [IO.Path]::GetFullPath((Join-Path $Dir $f))
    if (-not $full.StartsWith($Dir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { Refuse "-Files entry '$f' is outside -Dir." }
}
$bin = $PSScriptRoot
$shims = [IO.Path]::GetFullPath((Join-Path $bin '..\shims'))
$pwshExe = (Get-Process -Id $PID).Path

# ---- resolve the worker ----------------------------------------------------------
. (Join-Path $bin '..\src\accounts.ps1')
function Find-RealExe([string]$Name) {
    # The real CLI, never this toolkit's PATH shims (they would refuse the gate's own launch).
    @(Get-Command $Name -CommandType Application -All -ErrorAction SilentlyContinue |
        Where-Object { -not $_.Source.StartsWith($shims, [StringComparison]::OrdinalIgnoreCase) } |
        Sort-Object { if ($_.Source -like '*.exe') { 0 } else { 1 } } | ForEach-Object Source) | Select-Object -First 1
}
if ($To -eq 'opencode') {
    $kind = 'opencode'; $acct = $null
} else {
    $acct = @(Get-AiAccount) | Where-Object { $_.Aliases -contains $To -or $_.Alias -eq $To } | Select-Object -First 1
    if (-not $acct) { Refuse "no account '$To'. Use -To opencode or an alias from your accounts file (Get-AiAccount lists them)." }
    if ($acct.Kind -notin 'claude', 'codex') { Refuse "account '$To' is a $($acct.Kind) CLI; pieces support claude, codex and opencode." }
    $kind = $acct.Kind
}
$fallback = if ($acct -and $acct.Fallback) { $acct.Fallback } else { 'another worker' }

# ---- quota preflight -----------------------------------------------------------
if ($kind -eq 'opencode') {
    . (Join-Path $bin 'opencode-launch.ps1')
    $m = Resolve-OcModel $Model
    if (-not $Model) { $Model = $m }
    # *-free / *-contributor tiers may train on prompts: never send them code.
    if ($m -match '(-free|-contributor)$' -and $env:PIECE_ALLOW_FREE_TEST -ne '1') { Refuse "$m may train on prompts; never send it code." }
    if ($env:OPENCODE_API_KEY) {
        $plan = @(try { Get-OcPlanUsage } catch { })
        $full = $plan | Where-Object { $_.Status -ne 'ok' -or $_.Percent -ge 95 } | Select-Object -First 1
        if ($full) { Refuse ("opencode {0} window is at {1}% ({2}) until {3:ddd h:mm tt}. Use {4}." -f $full.Window, $full.Percent, $full.Status, $full.ResetsAt, $fallback) }
    }
} else {
    try {
        $env:AIAGENTS_SILENT = '1'
        Import-Module (Join-Path (Split-Path $bin) 'AIAgents.psd1') -DisableNameChecking
        $rows = @(aiagents usage -json | ConvertFrom-Json | Where-Object { $_.Provider -eq $acct.Provider -and $_.Left -ne 'now' -and $_.Pct -ge 98 })
    } catch { $rows = @() }
    if ($rows) { Refuse ("$To $($rows[0].What) quota is at $($rows[0].Pct)% (resets in $($rows[0].Left)). Use $fallback.") }
    if (-not $Model) { $Model = if ($acct.WorkerModel) { $acct.WorkerModel } else { $null } }
}

# ---- the brief the worker sees ---------------------------------------------------
$fileList = ($Files | ForEach-Object { "  - $_" }) -join "`n"
$checkRule = if ($Check) { "- When done, run: $Check`n  If it fails, fix ONLY your files and run it again. Do not create, edit or skip the test." } else { '- This is a prose piece: write it and stop.' }
$header = @"
You are a worker doing ONE small, fully specified piece. Rules:
- Work only in $Dir. You may create or edit ONLY these files:
$fileList
- Do not explore or search the rest of the repository. Read another file only if the brief names it.
- Do not run builds, installs, deploys, servers, git commit/push/merge, or anything except the check below.
- Never open a visible window. Never stop a process you did not start.
$checkRule
- If the piece cannot be done within these files, stop and say exactly what is missing. Do not widen the scope.
- Finish with at most 3 lines: what you changed and the check result.

PIECE:
"@
$prompt = $header + "`n" + $Brief.Trim()

# ---- scope baseline (git repos) --------------------------------------------------
function Get-Dirty { if (Test-Path -LiteralPath (Join-Path $Dir '.git')) { @(git -C $Dir status --porcelain 2>$null) } else { @() } }
$before = Get-Dirty
# SHA-256 of each -Files entry before the run, so a worker that changes none of them is caught.
function Get-FileHashes { $h = [ordered]@{}; foreach ($f in $Files) { $p = Join-Path $Dir $f; $h[$f] = if (Test-Path -LiteralPath $p -PathType Leaf) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } else { '' } }; $h }
$hashBefore = Get-FileHashes

# ---- launch: argument list only (no command strings); the prompt goes on stdin ----
$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
$psi.WorkingDirectory = $Dir
$psi.Environment['PWD'] = $Dir
$psi.Environment['PIECE_GATE'] = "$PID"   # shims allow a worker start only when this gate is its launcher
$psi.Environment['GIT_TERMINAL_PROMPT'] = '0'; $psi.Environment['GCM_INTERACTIVE'] = 'never'
$stdinPrompt = $true
switch ($kind) {
    'opencode' {
        Initialize-OcEnvironment
        # The native exe, never a .cmd wrapper: cmd.exe cuts arguments at the first line break.
        $psi.FileName = Find-RealExe 'opencode.exe'
        if (-not $psi.FileName) { Refuse 'opencode.exe not found.' }
        foreach ($a in @('run', '--standalone', '--archived', '--auto', '--format', 'json', '-m', $m)) { $psi.ArgumentList.Add($a) }
        if ($Session) { $psi.ArgumentList.Add('--session'); $psi.ArgumentList.Add($Session) }
        $psi.ArgumentList.Add($prompt); $stdinPrompt = $false
        $psi.Environment['OPENCODE_CONFIG_CONTENT'] = New-OcConfigContent -MaxSteps $MaxSteps
    }
    'codex' {
        . (Join-Path $bin 'codex-launch.ps1')
        $psi.FileName = Get-CodexExePath
        if ($acct.EnvVar -and $acct.ConfigDir) { $psi.Environment[$acct.EnvVar] = $acct.ConfigDir }
        $psi.ArgumentList.Add('exec')
        if ($Session) { $psi.ArgumentList.Add('resume'); $psi.ArgumentList.Add($Session) }
        foreach ($a in @('--json', '--skip-git-repo-check')) { $psi.ArgumentList.Add($a) }
        if ($Effort) { $psi.ArgumentList.Add('-c'); $psi.ArgumentList.Add("model_reasoning_effort=$Effort") }
        if ($Model) { $psi.ArgumentList.Add('-m'); $psi.ArgumentList.Add($Model) }
        $psi.ArgumentList.Add('-')   # read the prompt from stdin
    }
    'claude' {
        $psi.FileName = Find-RealExe $acct.Command
        if (-not $psi.FileName) { Refuse "$($acct.Command) not found on PATH." }
        if ($acct.EnvVar -and $acct.ConfigDir) { $psi.Environment[$acct.EnvVar] = $acct.ConfigDir }
        $cl = @('-p', '--max-turns', "$MaxSteps", '--output-format', 'stream-json', '--verbose')
        if ($Model) { $cl += @('--model', $Model) }
        if ($Session) { $cl += @('--resume', $Session) }
        foreach ($a in $cl) { $psi.ArgumentList.Add($a) }
    }
}

$t0 = Get-Date
$proc = [Diagnostics.Process]::Start($psi)
$procStart = try { $proc.StartTime } catch { $t0 }
if ($stdinPrompt) { $proc.StandardInput.Write($prompt) }
$proc.StandardInput.Close()
$errTask = $proc.StandardError.ReadToEndAsync()
$tokens = 0; $steps = 0; $stop = $null; $text = [Collections.Generic.List[string]]::new(); $sid = $Session
$seenMsg = @{}

function Stop-Tree([int]$Root, [datetime]$RootStart) {
    # Only the process this script started and that process's own descendants. A child
    # must have been created after its parent: a PID reused by an older, unrelated process
    # that merely records the same parent id is left alone.
    $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$Root" -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationDate -and $_.CreationDate -ge $RootStart })
    foreach ($k in $kids) { Stop-Tree ([int]$k.ProcessId) $k.CreationDate }
    $p = Get-Process -Id $Root -ErrorAction SilentlyContinue
    if ($p -and [Math]::Abs(($p.StartTime - $RootStart).TotalSeconds) -lt 2) { Stop-Process -Id $Root -Force -ErrorAction SilentlyContinue }
}

$pending = $proc.StandardOutput.ReadLineAsync()
while ($true) {
    if (-not $pending.Wait(1000)) {
        if (((Get-Date) - $t0).TotalMinutes -ge $TimeoutMin) { $stop = "time cap ($TimeoutMin min)"; break }
        continue
    }
    $line = $pending.Result
    if ($null -eq $line) { break }
    $pending = $proc.StandardOutput.ReadLineAsync()
    if ($line -notmatch '^\s*\{') { continue }
    try { $e = $line | ConvertFrom-Json -Depth 30 } catch { continue }
    switch ($kind) {
        'opencode' {
            if ($e.sessionID) { $sid = $e.sessionID }
            if ($e.type -eq 'step_finish') {
                $k = $e.part.tokens; $steps++
                $tokens += [int64]$k.input + [int64]$k.output + [int64]$k.reasoning + [int64]$k.cache.read + [int64]$k.cache.write
            } elseif ($e.type -eq 'text' -and $e.part.text) { $text.Add($e.part.text) }
            elseif ($e.type -eq 'error') { $text.Add("ERROR: $($e.error.message)") }
        }
        'codex' {
            if ($e.type -eq 'thread.started') { $sid = $e.thread_id }
            elseif ($e.type -eq 'item.completed') {
                if ($e.item.type -in 'command_execution', 'file_change', 'mcp_tool_call', 'web_search') { $steps++ }
                elseif ($e.item.type -eq 'agent_message') { $text.Add($e.item.text) }
                elseif ($e.item.type -eq 'error') { $text.Add("ERROR: $($e.item.message)") }
            } elseif ($e.type -eq 'turn.completed') {
                $u = $e.usage; $tokens += [int64]$u.input_tokens + [int64]$u.output_tokens + [int64]$u.reasoning_output_tokens
            } elseif ($e.type -in 'turn.failed', 'error') { $text.Add("ERROR: $($e.error.message)$($e.message)") }
        }
        'claude' {
            if ($e.session_id) { $sid = $e.session_id }
            if ($e.type -eq 'assistant' -and $e.message.usage) {
                $u = $e.message.usage
                $n = [int64]$u.input_tokens + [int64]$u.output_tokens + [int64]$u.cache_read_input_tokens + [int64]$u.cache_creation_input_tokens
                # One API message can arrive as several events: count each message once (last value wins).
                if ($seenMsg.ContainsKey($e.message.id)) { $tokens -= $seenMsg[$e.message.id] } else { $steps++ }
                $seenMsg[$e.message.id] = $n; $tokens += $n
            } elseif ($e.type -eq 'result') { if ($e.result) { $text.Add($e.result) }; if ($e.is_error) { $text.Add("ERROR: $($e.subtype)") } }
        }
    }
    if ($tokens -gt $Budget) { $stop = "token cap ($([int]($tokens/1000))k > $([int]($Budget/1000))k)"; break }
    if ($kind -eq 'codex' -and $steps -gt $MaxSteps) { $stop = "step cap ($MaxSteps)"; break }
}
if ($stop -and -not $proc.HasExited) { Stop-Tree $proc.Id $procStart }
$null = $proc.WaitForExit(30000)
$code = if ($proc.HasExited) { $proc.ExitCode } else { -1 }
$stderr = try { $errTask.Result } catch { '' }
if ($kind -eq 'opencode' -and -not $stop -and $steps -ge $MaxSteps) { $stop = "step cap ($MaxSteps)" }
$secs = [int]((Get-Date) - $t0).TotalSeconds

# ---- the check + scope report ---------------------------------------------------------
# -Check is a command line written by the caller (the orchestrator), run as given.
$result = 'done'; $checkOut = ''
if ($Check -and -not $stop) {
    $cp = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', $Check)) { $cp.ArgumentList.Add($a) }
    $cp.UseShellExecute = $false; $cp.CreateNoWindow = $true; $cp.WorkingDirectory = $Dir
    $cp.RedirectStandardOutput = $true; $cp.RedirectStandardError = $true
    $c = [Diagnostics.Process]::Start($cp)
    $cStart = try { $c.StartTime } catch { Get-Date }
    $o = $c.StandardOutput.ReadToEndAsync(); $r = $c.StandardError.ReadToEndAsync()
    if (-not $c.WaitForExit(300000)) { Stop-Tree $c.Id $cStart; $result = 'check-timeout' }
    else { $result = if ($c.ExitCode -eq 0) { 'pass' } else { 'fail' } }
    $checkOut = (($o.Result + $r.Result) -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 15) -join "`n"
}
if ($stop) { $result = 'stopped' } elseif ($code -ne 0 -and $result -ne 'pass') { $result = if ($result -eq 'fail') { 'fail' } else { 'error' } }
$hashAfter = Get-FileHashes
if (-not $Doc -and $result -eq 'pass' -and -not @($Files | Where-Object { $hashBefore[$_] -ne $hashAfter[$_] }).Count) { $result = 'no-change' }
$after = Get-Dirty
$norm = { param($l) ($l.Substring([Math]::Min(3, $l.Length)) -replace '^"|"$', '') -replace '/', '\' }
$allowed = $Files | ForEach-Object { $_ -replace '/', '\' }
$outside = @($after | Where-Object { $before -notcontains $_ } | ForEach-Object { & $norm $_ } |
    Where-Object { $p = $_; -not ($allowed | Where-Object { $p -eq $_ -or $p.EndsWith("\$_") }) })

# ---- ledger + report ---------------------------------------------------------------------
$ledger = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
New-Item -ItemType Directory -Force -Path (Split-Path $ledger) | Out-Null
$rec = [ordered]@{ at = (Get-Date).ToString('o'); to = $To; model = $Model; effort = $Effort; dir = $Dir; files = $Files; session = $sid
    steps = $steps; tokens = $tokens; secs = $secs; result = $result; stop = $stop; outside = $outside; briefChars = $Brief.Length }
Add-Content -LiteralPath $ledger -Value ($rec | ConvertTo-Json -Compress -Depth 4)

if ($text.Count) { ($text | Select-Object -Last 3) -join "`n" | Write-Output }
if ($stderr -and $result -in 'error', 'stopped') { "--- worker stderr (tail)"; ($stderr -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 8) -join "`n" }
if ($checkOut) { "--- check: $Check"; $checkOut }
if ($outside) { "--- WARNING: edits outside -Files (review or revert): $($outside -join ', ')" }
"piece: to=$To model=$Model steps=$steps tokens=$([int]($tokens/1000))k secs=$secs result=$result$(if ($result -eq 'no-change') { ' (the worker changed none of -Files)' } elseif ($stop) { " (${stop}: split the piece)" }) session=$sid"
exit @{ pass = 0; done = 0; fail = 1; 'no-change' = 1; 'check-timeout' = 1; stopped = 3; error = 4 }[$result]
