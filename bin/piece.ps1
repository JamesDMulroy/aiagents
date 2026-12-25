#requires -Version 7.0
# piece.ps1 - the ONE way to hand work to a worker AI (oc, cj, cf, cc, jimmy).
#
# Owner rule (repeated many times): orchestrators delegate SMALL pieces -
# one function, one file, one test - never the whole job. This gate enforces it:
#   * at most 12 files the worker may touch, and a short brief
#   * a check command that proves the piece (required unless -Doc)
#   * hard caps: steps, tokens, minutes; the run is stopped when one is hit
#   * quota preflight: refuses a worker whose plan is used up and names the next tier
#   * the worker gets a scope header (only these files, no repo tours, no builds)
#   * the lead's check runs afterwards; edits outside -Files are reported
#   * every piece is logged to %LOCALAPPDATA%\AIAgents\pieces.jsonl (tokens, result)
#
#   pwsh -NoProfile -File <toolkit folder>\bin\piece.ps1 -To oc -Model kimi `
#        -Dir C:\repo -Files src\slug.py -Check "python -m pytest tests\test_slug.py -q" `
#        -BriefFile C:\repo\.tmp\slug-brief.md -ItemId <id>
#   ... -Session <id from the last run> -Brief "test_slug fails on X; fix only Y"   (continue the same piece)
#
# Exit: 0 check passed (or -Doc done) | 1 check failed or no-change | 2 refused (too big / no quota)
#       3 stopped at a cap (split the piece) | 4 worker error
# See docs\AI-ROUTING.md.
# Files: comma-separated (-Files a.py,b.py). No positional parameters, so a stray value errors.
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateSet('oc', 'cj', 'cf', 'cc', 'jimmy')][string]$To = 'oc',
    [string]$Model,
    [ValidateSet('', 'minimal', 'low', 'medium', 'high', 'xhigh')][string]$Effort = '',
    [Parameter(Mandatory)][string]$Dir,
    [Parameter(Mandatory)][string[]]$Files,
    [string]$Check,
    [switch]$Doc,
    [string]$Brief,
    [string]$BriefFile,
    [string]$Session,
    [switch]$NoAutoRetry,
    [int]$MaxSteps = 15,
    [int]$Budget = 4000000,
    [int]$TimeoutMin = 60,
    [int]$CheckTimeoutMin = 5,
    [string]$CheckLogDirectory,
    [string]$ItemId = ''
)
if ($ItemId -and $ItemId -notmatch '^[A-Za-z0-9._-]+$') {
    [Console]::Error.WriteLine("piece: ItemId is invalid: $ItemId")
    exit 2
}
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')
$Hard = @{ Files = 12; BriefChars = 12000; Steps = 90; Budget = 8000000; Minutes = 90 }  # owner 2026-12-18: bigger pieces
function Test-ShouldAutoRetry {
    param([string]$To, [string]$Result, [string]$Session, [switch]$NoAutoRetry, [string]$Stop = '', [switch]$Outside)
    if ($NoAutoRetry -or $To -notin 'cj', 'cf' -or [string]::IsNullOrWhiteSpace($Session)) { return $false }
    if ($Result -eq 'no-change') { return $true }
    # a failed check gets one continuation in the same session, unless the run hit a cap or edited outside -Files
    return ($Result -eq 'fail' -and [string]::IsNullOrWhiteSpace($Stop) -and -not $Outside)
}
function Get-AutoRetryMessage {
    param([string]$Result, [string[]]$Files, [string]$Check, [string]$CheckOut)
    if ($Result -eq 'no-change') { return "Your edits didn't land: none of $($Files -join ', ') changed. Make the edits now, save the files, then confirm." }
    $tail = (@($CheckOut -split "`r?`n" | Where-Object { $_ }) | Select-Object -Last 15) -join "`n"
    if ($tail.Length -gt 2500) { $tail = $tail.Substring($tail.Length - 2500) }
    if (-not $tail) { $tail = '(no output captured)' }
    # A long check (a review check is several thousand characters) pushed this message over the brief cap, so the retry was always refused.
    if ($Check.Length -gt 600) { $Check = $Check.Substring(0, 600) + ' ...(cut)' }
    return "The check failed after your edits.`nCommand: $Check`nLast lines of the output:`n$tail`nFix the cause in $($Files -join ', ') only, run the command yourself, and stop only when it passes."
}
function Resolve-PieceDefaults {
    param(
        [string]$To,
        [string]$Model,
        [string]$Effort,
        [int]$MaxSteps,
        [hashtable]$Bound
    )
    if (-not $Model) {
        $Model = switch ($To) { 'oc' { 'kimi' } { $_ -in 'cj', 'cf' } { 'gpt-reserve' } default { $Model } }
    }
    if ($To -in 'cj', 'cf') {
        $Model = switch ($Model) {
            'luna' { 'gpt-6-luna' }
            'sol' { 'gpt-6.1-sol' }
            'astra' { 'gpt-6-astra' }
            'reserve' { 'gpt-reserve' }
            default { $Model }
        }
    }
    if ($To -in 'cj', 'cf' -and -not $Effort) { $Effort = 'medium' }
    if ($To -in 'cj', 'cf' -and -not $Bound.ContainsKey('MaxSteps')) { $MaxSteps = [Math]::Min(60, $Hard.Steps) }
    [pscustomobject]@{ Model = $Model; Effort = $Effort; MaxSteps = $MaxSteps }
}
function Resolve-PieceFiles {
    param([string[]]$Files)
    foreach ($entry in $Files) {
        foreach ($name in ($entry -split ',')) {
            $name = $name.Trim()
            if ($name -match '^(?:''(?<value>.*)''|"(?<value>.*)")$') { $name = $Matches.value.Trim() }
            if ($name) { $name }
        }
    }
}
function Get-PieceResultForRun {
    param([int]$Steps, [long]$Tokens, [bool]$Changed)
    if ($Steps -eq 0 -and $Tokens -eq 0) { return 'error' }
    if (-not $Changed) { return 'no-change' }
    return 'done'
}
function Test-PieceStepCounts([object]$Item, [string]$FreePattern) {
    if ($Item.type -in 'command_execution', 'mcp_tool_call', 'web_search') { return $true }
    if ($Item.type -ne 'file_change') { return $false }
    if ([string]::IsNullOrEmpty($FreePattern)) { return $true }
    try { $regex = [regex]::new($FreePattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase) } catch { return $true }
    $changes = @($Item.changes)
    if ($changes.Count -eq 0) { return $true }
    foreach ($change in $changes) {
        if (-not $regex.IsMatch([string]$change.path)) { return $true }
    }
    return $false
}
function Resolve-PieceCapResult {
    param(
        [bool]$CapReached,
        [bool]$CheckPassed,
        [bool]$OutsideEdits,
        [string]$CapText,
        [string]$CurrentResult = 'stopped'
    )
    if ($CapReached) {
        return [pscustomobject]@{ Result = "stopped"; ExitCode = 3; OverCap = $false }
    }
    return [pscustomobject]@{ Result = $CurrentResult; ExitCode = 3; OverCap = $false }
}
function Get-PieceFinalResult {
    param([AllowEmptyString()][string]$Stop, [string]$CheckResult, [bool]$OutsideEdits, [int]$WorkerCode, [Nullable[int]]$CheckCode)
    # Broker ownership and cleanup errors cannot be waived by a passing check or cap.
    if ($WorkerCode -eq 125 -or $CheckCode -eq 125) {
        return [pscustomobject]@{ Result = 'error'; ExitCode = 4; CapDecision = $null }
    }
    $result = $CheckResult
    $checkPassed = ($result -eq 'pass')
    if ($Stop) { $result = 'stopped' } elseif ($WorkerCode -ne 0 -and $result -ne 'pass') { $result = if ($result -eq 'fail') { 'fail' } else { 'error' } }
    $capDecision = if ($Stop) {
        Resolve-PieceCapResult -CapReached $true -CheckPassed $checkPassed -OutsideEdits $OutsideEdits -CapText $Stop -CurrentResult 'stopped'
    } else { $null }
    if ($capDecision) { $result = $capDecision.Result }
    $exitCode = if ($capDecision) { $capDecision.ExitCode } else { @{ pass = 0; done = 0; fail = 1; 'no-change' = 1; 'check-timeout' = 1; stopped = 3; 'ok-over-cap' = 0; error = 4 }[$result] }
    [pscustomobject]@{ Result = $result; ExitCode = $exitCode; CapDecision = $capDecision }
}
function Get-UsageParts {
    param([ValidateSet('oc', 'codex', 'claude')][string]$Kind, [object]$Usage)
    switch ($Kind) {
        'oc' { $read = [int64]$Usage.cache.read; $cached = $read; $input = [int64]$Usage.input + $read + [int64]$Usage.cache.write; $out = [int64]$Usage.output; $reasoning = [int64]$Usage.reasoning }
        'codex' { $input = [int64]$Usage.input_tokens; $cached = [int64]$Usage.cached_input_tokens; $out = [int64]$Usage.output_tokens; $reasoning = [int64]$Usage.reasoning_output_tokens }
        'claude' { $cached = [int64]$Usage.cache_read_input_tokens; $input = [int64]$Usage.input_tokens + $cached + [int64]$Usage.cache_creation_input_tokens; $out = [int64]$Usage.output_tokens; $reasoning = 0L }
    }
    return @{ in = $input; cached = $cached; out = $out; reasoning = $reasoning }
}
function Write-PieceUsage {
    param([string]$Agent, [string]$Model, [string]$Effort, [string]$Job, [long]$In, [long]$Cached, [long]$Out, [long]$Reasoning, [int]$Steps, [int]$Secs, [string]$Result, [switch]$CodexTotals, [switch]$UsageUnavailable)
    try {
        $path = Join-Path $env:LOCALAPPDATA 'AIAgents\usage.jsonl'
        New-Item -ItemType Directory -Force -Path (Split-Path $path) | Out-Null
        $total = if ($CodexTotals) { $In + $Out } else { $In + $Out + $Reasoning }
        $reportedIn = $In; $reportedCached = $Cached; $reportedOut = $Out; $reportedReasoning = $Reasoning
        if ($UsageUnavailable) { $reportedIn = $null; $reportedCached = $null; $reportedOut = $null; $reportedReasoning = $null; $total = $null }
        $entry = [ordered]@{ at = [DateTime]::UtcNow.ToString('o'); source = 'piece'; agent = $Agent; model = $Model; effort = $Effort; role = 'piece'; job = $Job; in = $reportedIn; cached = $reportedCached; out = $reportedOut; reasoning = $reportedReasoning; total = $total; steps = $Steps; secs = $Secs; result = $Result }
        Add-Content -LiteralPath $path -Value ($entry | ConvertTo-Json -Compress) -Encoding utf8
    } catch {}
}
if ($To -in 'cj', 'cf') {
    $defaults = Resolve-PieceDefaults -To $To -Model $Model -Effort $Effort -MaxSteps $MaxSteps -Bound $PSBoundParameters
    $Model = $defaults.Model; $Effort = $defaults.Effort; $MaxSteps = $defaults.MaxSteps
    "piece: $To $Model effort=$Effort steps=$MaxSteps" | Write-Output
}
function Refuse([string]$Why) {
    # Refusals go to stdout and stderr and to the ledger: a hidden run with only stdout redirected must not look like a silent death.
    $line = "piece: REFUSED - $Why"
    [Console]::Out.WriteLine($line); [Console]::Error.WriteLine($line)
    try {
        $l = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
        New-Item -ItemType Directory -Force -Path (Split-Path $l) | Out-Null
        Add-Content -LiteralPath $l -Encoding utf8 -Value ([ordered]@{ time = (Get-Date).ToString('o'); result = 'refused'; reason = $Why; dir = $Dir; to = $To; itemId = $ItemId } | ConvertTo-Json -Compress)
    } catch {}
    exit 2
}
. (Join-Path $PSScriptRoot 'piece-prompt.ps1')
if (-not [string]::IsNullOrWhiteSpace($Check)) {
    try {
        . (Join-Path $PSScriptRoot 'check-command.ps1')
        Assert-CheckCommandSafe $Check
    } catch {
        Refuse "unsafe -Check command: $($_.Exception.Message)"
    }
}
$workerPolicy = Join-Path $env:LOCALAPPDATA 'AIAgents/worker-policy.json'
if (Test-Path -LiteralPath $workerPolicy) {
    $allowed = @((Get-Content -Raw -LiteralPath $workerPolicy | ConvertFrom-Json -ErrorAction Stop).allowed)
    if ($To -notin $allowed) { Refuse "worker $To is disabled by worker policy" }
}
# The orchestrator names the model and the effort for every piece; the gate never picks for it.
if ($To -eq 'jimmy' -and -not $Model) { $Model = 'llama3.1-8b'; $PSBoundParameters['Model'] = $Model }  # jimmy has one model
if (-not $PSBoundParameters.ContainsKey('To')) { Refuse 'name the worker: -To <oc|cj|cf|cc|jimmy>. Pick the cheapest one that can do this piece (docs\AI-ROUTING.md section 4b).' }
if (-not $PSBoundParameters.ContainsKey('Model') -or -not $Model) { Refuse "name the model: -Model <m>. Pick the cheapest one that can do this piece (docs\AI-ROUTING.md section 4b); step up only after two failures." }
if ($To -in 'cj', 'cf' -and (-not $PSBoundParameters.ContainsKey('Effort') -or -not $Effort)) { Refuse "name the effort: -Effort <minimal|low|medium|high|xhigh>. Default is medium; step up only after two failures." }
if ($To -eq 'cc') {
    if (-not $PSBoundParameters.ContainsKey('Effort') -or -not $Effort) { Refuse "name the effort: -Effort <minimal|low|medium|high|xhigh>. Default is medium; step up only after two failures." }
    if ($Model -notmatch '^(?i)(sonnet|haiku)' -and $Model -notmatch '(?i)-(sonnet|haiku)-') { Refuse 'cc pieces run on Sonnet or Haiku only; design and security work stays with the lead.' }
}

# The pieces.jsonl ledger is audit history, not live ownership: completed,
# failed, and stopped attempts must not permanently reserve their source files.
# Current process ownership is enforced by the PID + start-time lock below.

function Test-PieceLockFree {
    param([AllowEmptyString()][string]$Contents, [scriptblock]$ProcessLookup)
    if ([string]::IsNullOrWhiteSpace($Contents)) { return $true }
    try {
        $owner = $Contents | ConvertFrom-Json
        $process = & $ProcessLookup ([int]$owner.pid)
        if ($null -eq $process) { return $true }
        return ([DateTime]$process.StartTime -ne [DateTime]$owner.startTime)
    } catch { return $true }
}

function Test-PieceFileSyntax([string]$Path) {
    $extension = [IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($extension -in '.ps1', '.psm1', '.psd1') {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if ($errors.Count) {
            $first = $errors[0]
            return "parse error in $(Split-Path -Leaf $Path) line $($first.Extent.StartLineNumber): $($first.Message)"
        }
        return $null
    }
    if ($extension -eq '.py') {
        $pythonName = if ($IsWindows) { 'python.exe' } else { 'python3' }
        $python = Get-Command $pythonName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $python) { return "parse error in $(Split-Path -Leaf $Path) line 1: $pythonName not found" }
        $psi = [Diagnostics.ProcessStartInfo]::new($python.Source)
        foreach ($a in @('-I', '-c', "import ast,sys; s=open(sys.argv[1],encoding='utf-8').read(); ast.parse(s); compile(s,sys.argv[1],'exec')", $Path)) { $psi.ArgumentList.Add($a) }
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($psi)
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $null = $process.WaitForExit()
        if ($process.ExitCode -ne 0) {
            $message = ($stderr.Result -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 1)
            $line = 1
            $lineMatches = [regex]::Matches($stderr.Result, 'File ["''](?<file>.*?)["''], line (?<line>\d+)')
            $checkedPath = [IO.Path]::GetFullPath($Path).Replace('\', '/')
            $ownFrame = $lineMatches | Where-Object { ([string]$_.Groups['file'].Value).Replace('\', '/') -eq $checkedPath } | Select-Object -Last 1
            if ($ownFrame) { $line = [int]$ownFrame.Groups['line'].Value }
            else {
                $lineMatches = [regex]::Matches($stderr.Result, 'line (\d+)')
                if ($lineMatches.Count) { $line = [int]$lineMatches[$lineMatches.Count - 1].Groups[1].Value }
            }
            return "parse error in $(Split-Path -Leaf $Path) line ${line}: $message"
        }
        return $null
    }
    if ($extension -eq '.json') {
        try { $null = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop; return $null }
        catch { return "parse error in $(Split-Path -Leaf $Path) line 1: $($_.Exception.Message)" }
    }
    return $null
}

function Enter-PieceLock([string]$Dir) {
    $resolvedDir = (Resolve-Path -LiteralPath $Dir).ProviderPath.ToLowerInvariant()
    $sha1 = [Security.Cryptography.SHA1]::Create()
    try { $digest = $sha1.ComputeHash([Text.Encoding]::UTF8.GetBytes($resolvedDir)) }
    finally { $sha1.Dispose() }
    $name = (($digest | ForEach-Object { $_.ToString('x2') }) -join '') + '.lock'
    $lockDir = Join-Path $env:LOCALAPPDATA 'AIAgents\locks'
    $lockPath = Join-Path $lockDir $name
    New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    $startTime = (Get-Process -Id $PID).StartTime
    $stream = $null
    $preserveExisting = $false
    try {
        # The exclusive OS handle is the ownership claim. A crashed process releases it;
        # an existing file can then be safely reused as stale metadata.
        $stream = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        Refuse "another piece is already running in $Dir; wait for it or use a separate worktree"
    }
    try {
        # Preserve a live owner written by the previous metadata-only lock version.
        $metadata = ''
        $stream.Position = 0
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true, 1024, $true)
        try { $metadata = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $lookup = { param($ownerPid) try { Get-Process -Id $ownerPid -ErrorAction Stop } catch { $null } }
        if (-not (Test-PieceLockFree -Contents $metadata -ProcessLookup $lookup)) {
            $ownerPid = try { [int](($metadata | ConvertFrom-Json).pid) } catch { 0 }
            $preserveExisting = $true
            $stream.Dispose()
            Refuse "another piece is already running in $Dir (PID $ownerPid); wait for it or use a separate worktree"
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes((@{ pid = [int]$PID; startTime = $startTime.ToString('o') } | ConvertTo-Json -Compress))
        $stream.SetLength(0); $stream.Position = 0; $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true)
    } catch {
        # Clear partial metadata while still owning the stable synchronization file.
        if (-not $preserveExisting -and $stream) {
            try { $stream.SetLength(0); $stream.Flush($true) } catch {}
        }
        if ($stream) { $stream.Dispose() }
        throw
    }
    $script:PieceLockPath = $lockPath
    $script:PieceLockStartTime = $startTime
    $script:PieceLockStream = $stream
}

function Exit-PieceLock {
    if (-not $script:PieceLockStream) { return }
    try {
        $stream = $script:PieceLockStream
        $stream.Position = 0
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true, 1024, $true)
        try { $owner = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($owner -and [int]$owner.pid -eq [int]$PID -and [DateTime]$owner.startTime -eq [DateTime]$script:PieceLockStartTime) {
            $stream.SetLength(0)
            $stream.Flush($true)
        }
    } finally {
        $script:PieceLockStream.Dispose()
        $script:PieceLockStream = $null
        $script:PieceLockPath = $null
        $script:PieceLockStartTime = $null
    }
}

# ---- size gate ---------------------------------------------------------------
$Files = @(Resolve-PieceFiles $Files)
if ($Files.Count -lt 1) { Refuse 'name the files the worker may create or edit (-Files).' }
if ($Files.Count -gt $Hard.Files) { Refuse "$($Files.Count) files. A piece touches at most $($Hard.Files). Split it into smaller pieces." }
if ($BriefFile) { $Brief = Get-Content -LiteralPath $BriefFile -Raw }
if (-not $Brief) { Refuse 'no brief (-Brief or -BriefFile).' }
if ($Brief.Length -gt $Hard.BriefChars) { Refuse "brief is $($Brief.Length) chars (max $($Hard.BriefChars)). A brief that long is a whole job: split it." }
if (-not $Check -and -not $Doc) { Refuse 'no -Check. Write the test first and pass the command that runs it (use -Doc only for prose).' }
if ($MaxSteps -gt $Hard.Steps) { Refuse "-MaxSteps $MaxSteps is over the cap ($($Hard.Steps))." }
if ($Budget -gt $Hard.Budget) { Refuse "-Budget $Budget is over the cap ($($Hard.Budget) tokens)." }
if ($TimeoutMin -gt $Hard.Minutes) { Refuse "-TimeoutMin $TimeoutMin is over the cap ($($Hard.Minutes))." }
if ($CheckTimeoutMin -lt 1 -or $CheckTimeoutMin -gt 60) { Refuse "-CheckTimeoutMin $CheckTimeoutMin must be between 1 and 60." }
$Dir = (Resolve-Path -LiteralPath $Dir).ProviderPath
# jimmy is a small free model that returns ONE whole file per reply and cannot read the repo:
# boilerplate, test scaffolds, fixtures, UI markup, docs. Never security or privacy code.
if ($To -eq 'jimmy') {
    if ($Files.Count -ne 1) { Refuse 'jimmy writes exactly one file per piece (-Files <one file>). Split it, or use cj.' }
    # Its first reply is right about one time in six; the check and the repair rounds are what make it usable.
    if (-not $Check) { Refuse 'jimmy needs a -Check, also for docs (-Doc is not enough): it only works through check-and-repair rounds.' }
    if ("$($Files[0]) $Brief" -match '(?i)\b(auth|login|passw|secret|token|credential|crypt|session|oauth|csrf|captcha|privacy)') { Refuse 'jimmy never gets security or privacy pieces. That piece belongs to the lead.' }
    $jimmyKindsDefault = '(\.(md|txt|html?|css|svg|json|ya?ml|csv|xml)$|(^|/)tests?/|\.Tests\.ps1$|(^|/)test_[^/]*\.py$|(^|/)fixtures?/)'
    try { $jimmyKinds = Get-AiSetting -Name 'jimmyFileKinds' -Default $jimmyKindsDefault } catch { $jimmyKinds = $jimmyKindsDefault }
    try {
        if ([string]::IsNullOrWhiteSpace([string]$jimmyKinds)) { throw 'empty jimmyFileKinds' }
        $jimmyKindsRegex = [regex]::new([string]$jimmyKinds, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    } catch {
        $jimmyKindsRegex = [regex]::new($jimmyKindsDefault, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    $jimmyFilePath = ([string]$Files[0]).Replace('\', '/')
    if (-not $jimmyKindsRegex.IsMatch($jimmyFilePath)) { Refuse "jimmy takes docs, fixtures, test scaffolds and markup only; $($Files[0]) is not one of them (setting jimmyFileKinds). Logic goes to cj or an oc coder." }
    $jimmyTarget = Join-Path $Dir $Files[0]
    $jimmyOld = if (Test-Path -LiteralPath $jimmyTarget -PathType Leaf) { Get-Content -LiteralPath $jimmyTarget -Raw } else { '' }
    if ($jimmyOld.Length -gt 10000) { Refuse "$($Files[0]) is $($jimmyOld.Length) chars; jimmy rewrites the whole file and handles at most 10000. Use cj." }
    # It cannot open files either: the text of the project files the brief names goes into the prompt.
    . (Join-Path $PSScriptRoot 'jimmy-reference.ps1')
    $jimmyReferenceSkip = @($Files[0]) + @([regex]::Matches("$Check", '[\w.-]+(?:/[\w.-]+)+\.[A-Za-z0-9]+') | ForEach-Object Value)
    try { $jimmyReference = Get-JimmyReference -Dir $Dir -Brief $Brief -Skip $jimmyReferenceSkip } catch { Refuse "$($_.Exception.Message) Use cj." }
    $jimmyCfg = Join-Path $env:LOCALAPPDATA 'AIAgents\jimmy.json'
    $jc = if (Test-Path -LiteralPath $jimmyCfg) { Get-Content -LiteralPath $jimmyCfg -Raw | ConvertFrom-Json } else { $null }
    $jimmyDispatch = if ($env:AIAGENTS_JIMMY_DISPATCH) { $env:AIAGENTS_JIMMY_DISPATCH } elseif ([string]$jc.dispatch) { [string]$jc.dispatch } else { Join-Path $PSScriptRoot 'jimmy-dispatch.py' }  # the toolkit's own dispatcher unless a setting names another
    $jimmyEnvFile = if ($env:AIAGENTS_JIMMY_ENV) { $env:AIAGENTS_JIMMY_ENV } else { [string]$jc.envFile }
    if (-not $jimmyDispatch -or -not (Test-Path -LiteralPath $jimmyDispatch)) { Refuse "jimmy dispatcher not configured: set dispatch and envFile in $jimmyCfg." }
}
$bin = $PSScriptRoot
$pwshExe = (Get-Process -Id $PID).Path

# ---- quota preflight -----------------------------------------------------------
$next = @{ oc = 'cf or cj'; cc = 'cj or cf'; cf = 'cj'; cj = 'cf' }[$To]
# *-free / *-contributor models train on prompts: never for client code. Harness self-tests only.
# Owner 2026-11-26: zero-cost models are to be used for our own (non-client) repos; they do not draw on the Go plan.
$freeTest = $To -eq 'oc' -and $Model -match '(-free|-contributor)' -and ($env:PIECE_ALLOW_FREE_TEST -eq '1' -or $Dir -notmatch '(?i)oac')
if ($To -eq 'oc' -and $Model -match '(-free|-contributor)' -and -not $freeTest) { Refuse "$Model trains on prompts; never send it client code." }
if ($To -eq 'oc') {
    . (Join-Path $bin 'opencode-launch.ps1')
    $plan = if ($freeTest) { @() } else { @(Get-OcPlanUsage) }
    $full = $plan | Where-Object { $_.Status -ne 'ok' -or $_.Percent -ge 95 } | Select-Object -First 1
    if ($full) { Refuse ("oc {0} window is at {1}% ({2}) until {3:ddd h:mm tt}. Use {4}." -f $full.Window, $full.Percent, $full.Status, $full.ResetsAt, $next) }
} elseif ($To -ne 'jimmy') {
    $provMap = Get-AiSetting -Name 'pieceProviders' -Default @{}
    $prov = if ($provMap -is [System.Collections.IDictionary]) { $provMap[$To] } elseif ($null -ne $provMap -and $provMap.PSObject.Properties[$To]) { $provMap.PSObject.Properties[$To].Value } else { $null }
    $rows = @()
    if ($prov) {
        try {
            $env:AIAGENTS_SILENT = '1'
            Import-Module (Join-Path (Split-Path $bin) 'AIAgents.psd1') -DisableNameChecking
            $rows = @(aiagents usage -json | ConvertFrom-Json | Where-Object { $_.Provider -eq $prov -and $_.Left -ne 'now' -and $_.Pct -ge 98 })
        } catch { $rows = @() }
    }
    if ($rows) { Refuse ("$To $($rows[0].What) quota is at $($rows[0].Pct)% (resets in $($rows[0].Left)). Use $next. Do NOT spend a reset credit: owner rule, none within 24 h of an automatic reset, none on cj within 60 h, unless the owner says so (bin
eset-check.ps1).") }
}

Enter-PieceLock -Dir $Dir
try {
# ---- the brief the worker sees ---------------------------------------------------
$executionFile = $env:AIAGENTS_WORKER_EXECUTION_FILE
$executionConfigured = -not [string]::IsNullOrWhiteSpace($executionFile)
if (-not $executionConfigured) {
    $executionFile = Join-Path $env:LOCALAPPDATA 'AIAgents/worker-execution.txt'
}
$executionProse = ''
if (Test-Path -LiteralPath $executionFile -PathType Leaf) {
    $executionProse = Get-Content -LiteralPath $executionFile -Raw
} elseif ($executionConfigured) {
    throw "Configured worker execution instructions file was not found: $executionFile"
}
$prompt = New-PiecePrompt -Dir $Dir -Files $Files -Check $Check -ExecutionProse $executionProse -Brief $Brief

# ---- scope baseline (git repos) --------------------------------------------------
function Get-Dirty {
    # 0.P17 API contract: run only the resolved native git.exe hidden and noninteractively;
    # return porcelain lines for a repository, @() for a non-repository, and surface failures.
    if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git'))) { return @() }

    $git = Get-Command git.exe -CommandType Application -All -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -and (Test-Path -LiteralPath $_.Source -PathType Leaf) } |
        Select-Object -First 1
    if (-not $git) { throw "git.exe was not found while checking repository '$Dir'." }

    $processStartInfo = [Diagnostics.ProcessStartInfo]::new()
    $processStartInfo.FileName = $git.Source
    $processStartInfo.UseShellExecute = $false
    $processStartInfo.CreateNoWindow = $true
    $processStartInfo.RedirectStandardOutput = $true
    $processStartInfo.RedirectStandardError = $true
    $processStartInfo.ArgumentList.Add('-C')
    $processStartInfo.ArgumentList.Add($Dir)
    $processStartInfo.ArgumentList.Add('status')
    $processStartInfo.ArgumentList.Add('--porcelain')

    $gitProcess = [Diagnostics.Process]::new()
    $gitProcess.StartInfo = $processStartInfo
    try {
        if (-not $gitProcess.Start()) { throw "git.exe could not be started while checking repository '$Dir'." }
        $standardOutputTask = $gitProcess.StandardOutput.ReadToEndAsync()
        $standardErrorTask = $gitProcess.StandardError.ReadToEndAsync()
        $gitProcess.WaitForExit()
        $gitOutput = $standardOutputTask.GetAwaiter().GetResult()
        $gitError = $standardErrorTask.GetAwaiter().GetResult()
        if ($gitProcess.ExitCode -ne 0) {
            throw "git status failed for repository '$Dir' (exit $($gitProcess.ExitCode)): $($gitError.Trim())"
        }
        return @($gitOutput -split "`r?`n" | Where-Object { $_ })
    }
    finally {
        $gitProcess.Dispose()
    }
}
$before = Get-Dirty
$hashBefore = [ordered]@{}
foreach ($file in $Files) {
    $path = Join-Path $Dir $file
    $hashBefore[$file] = if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { '' }
}

# ---- launch ----------------------------------------------------------------------
$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
$psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
$psi.WorkingDirectory = $Dir
$psi.Environment['PWD'] = $Dir
$psi.Environment['PIECE_GATE'] = "$PID"   # launchers/shims allow a worker start only when this gate is its nearest launcher
$psi.Environment['GIT_TERMINAL_PROMPT'] = '0'; $psi.Environment['GCM_INTERACTIVE'] = 'never'
$codexBaseline = $null; $codexCurrent = $null; $codexUsageBasis = $null; $codexAccount = $null
$codexTranscriptPath = $null; $codexUsageStatus = $null; $codexUsageError = $null
$codexPrelaunchByteOffset = 0L
$promptFile = Join-Path ([IO.Path]::GetTempPath()) ("piece-" + [guid]::NewGuid().ToString('n') + '.md')
switch ($To) {
    'oc' {
        if (-not $Model) { $Model = 'kimi' }
        $m = Resolve-OcModel $Model
        Initialize-OcEnvironment
        # The native exe, never a .cmd wrapper: cmd.exe cuts arguments at the first line break,
# which silently truncated multi-line briefs (found 2026-11-14).
        $psi.FileName = @((Join-Path $env:APPDATA 'npm\node_modules\@opencode\cli\bin\opencode.exe'),
            (Join-Path $env:USERPROFILE 'tools\opencode\opencode.exe')) + @(Get-Command opencode.exe -CommandType Application -All -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -notlike '*\AIAgents\shims\*' } | ForEach-Object Source) |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        if (-not $psi.FileName) { Refuse 'opencode.exe not found.' }
        foreach ($a in @('run', '--standalone', '--archived', '--auto', '--format', 'json', '-m', $m)) { $psi.ArgumentList.Add($a) }
        if ($Session) { $psi.ArgumentList.Add('--session'); $psi.ArgumentList.Add($Session) }
        $psi.ArgumentList.Add($prompt)
        # steps: OpenCode's own cap (last step is forced to text). tool_output: keep tool
        # results small, since every later step re-reads them. compaction: summarize early.
        $psi.Environment['OPENCODE_CONFIG_CONTENT'] = (@{
            # The pay-as-you-go Zen provider stays hidden, except for its zero-cost -free models.
            disabled_providers = @(if ($m -match '^opencode/[a-z0-9][a-z0-9.\-]*-free$') { } else { 'opencode' })
            agents      = @{ build = @{ steps = $MaxSteps } }
            tool_output = @{ max_lines = 300; max_bytes = 16000 }
            compaction  = @{ auto = $true; buffer = '70%'; keep = @{ tokens = 12000 } }
        } | ConvertTo-Json -Depth 5 -Compress)
        if ($env:OPENCODE_API_KEY) { $psi.Environment['OPENCODE_API_KEY'] = $env:OPENCODE_API_KEY }
    }
    { $_ -in 'cj', 'cf' } {
        # Owner rule: every job names its effort level; Codex takes it as a config override.
        . (Join-Path (Split-Path $bin) 'src\accounts.ps1')
        . (Join-Path $bin 'codex-usage.ps1')
        $matchingAccounts = @(Get-AiAccount -NoDiscovery | Where-Object { $_.Kind -eq 'codex' -and ($_.Alias -eq $To -or $To -in $_.Aliases) })
        if ($matchingAccounts.Count -ne 1 -or -not $matchingAccounts[0].ConfigDir) { Refuse "cannot resolve one configured Codex account for alias '$To'." }
        $codexAccount = $matchingAccounts[0]
        $codexHomeVariable = if ($codexAccount.EnvVar) { $codexAccount.EnvVar } else { 'CODEX_HOME' }
        $psi.Environment[$codexHomeVariable] = $codexAccount.ConfigDir
        if ($Session) {
            $sessionRoots = @((Join-Path $codexAccount.ConfigDir 'sessions'), (Join-Path $codexAccount.ConfigDir 'archived_sessions'))
            $sessionFiles = @($sessionRoots | Where-Object { Test-Path -LiteralPath $_ -PathType Container } | ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter '*.jsonl' -File -Recurse } | Where-Object { $_.Name.IndexOf($Session, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
            if ($sessionFiles.Count -gt 1) { Refuse "resume usage baseline requires exactly one transcript for session '$Session'; found $($sessionFiles.Count)." }
            if ($sessionFiles.Count -eq 0) {
                # The earlier attempt ran on another machine, so its transcript is not here: start a fresh session.
                [Console]::Error.WriteLine("piece: session '$Session' has no transcript on this machine; starting a fresh session.")
                $Session = ''
            }
        }
        if ($Session) {
            $codexTranscriptPath = $sessionFiles[0].FullName
            try {
                $codexPrelaunchByteOffset = (Get-Item -LiteralPath $codexTranscriptPath).Length
                $codexBaseline = Get-CodexUsageBaseline -TranscriptPath $codexTranscriptPath
            }
            catch { Refuse "resume usage baseline is invalid for session '$Session': $($_.Exception.Message)" }
            $codexUsageBasis = 'resume-transcript'
        } else {
            $codexBaseline = [ordered]@{ input_tokens = 0L; cached_input_tokens = 0L; output_tokens = 0L; reasoning_output_tokens = 0L; total_tokens = 0L }
            $codexUsageBasis = 'new-session-zero'
        }
        $effortArg = " -c model_reasoning_effort=$Effort"
        $resume = if ($Session) { "resume '$Session' " } else { '' }
        $psi.FileName = $pwshExe
        foreach ($a in @('-NoProfile', '-NonInteractive', '-Command',
            ". '$bin\codex-launch.ps1'; `$p = Get-Content -LiteralPath '$promptFile' -Raw; codex-$To exec $resume--json --skip-git-repo-check -m $Model$effortArg `$p")) { $psi.ArgumentList.Add($a) }
    }
    'jimmy' {
        # One conversation: the dispatcher sends a failed parse or check back to jimmy in the same thread.
        $ext = [IO.Path]::GetExtension($Files[0]).TrimStart('.').ToLowerInvariant()
        $task = [ordered]@{ path = $Files[0]; max_tokens = 4000 }
        if ($ext -in 'md', 'txt') { $task.language = 'markdown' }
        elseif ($ext -ne 'py') {
            $task.language = $ext
            $task.system = "Output ONLY the complete raw contents of ONE file ($($Files[0])). No markdown fences, no commentary, no explanations. ASCII only. Real working content: no TODO stubs, no placeholders. End with a newline."
        }
        if ($Session) { $task.thread = $Session; $task.prompt = $Brief.Trim() }
        else { $task.prompt = $Brief.Trim() + $(if ($jimmyReference) { "`n`n$jimmyReference" }) + $(if ($jimmyOld) { "`n`nCurrent contents of $($Files[0]) (return the complete new file):`n$jimmyOld" } else { "`n`nWrite the complete file $($Files[0])." }) }
        $jimmyTasks = Join-Path ([IO.Path]::GetTempPath()) ("piece-" + [guid]::NewGuid().ToString('n') + '.json')
        if ($Check) {
            $jimmyCheck = [IO.Path]::ChangeExtension($jimmyTasks, '.ps1')
            [IO.File]::WriteAllText($jimmyCheck, "Set-Location -LiteralPath '$Dir'`n$Check`nexit `$LASTEXITCODE`n")
            $task.check = "`"$pwshExe`" -NoProfile -NonInteractive -File `"$jimmyCheck`""
        }
        [IO.File]::WriteAllText($jimmyTasks, (ConvertTo-Json @($task) -Depth 4))
        if ($jimmyEnvFile -and (Test-Path -LiteralPath $jimmyEnvFile)) {
            foreach ($l in Get-Content -LiteralPath $jimmyEnvFile) { if ($l -match '^\s*(?:export\s+)?(JIMMY_\w+)\s*=\s*"?([^"\r\n]*)"?\s*$') { $psi.Environment[$Matches[1]] = $Matches[2] } }
        }
        $psi.FileName = 'python'
        foreach ($a in @('-I', $jimmyDispatch, '--mode', 'converse', '--rounds', "$([Math]::Max(3, [Math]::Min(5, $MaxSteps)))", '--check-timeout', '120', $jimmyTasks, $Dir)) { $psi.ArgumentList.Add($a) }
    }
    'cc' {
        # Claude Code on a CONFIGURED Claude account (alias 'cc' in the accounts settings); nothing about the account is hard-wired.
        . (Join-Path (Split-Path $bin) 'src\accounts.ps1')
        $ccAccounts = @(Get-AiAccount -NoDiscovery | Where-Object { $_.Kind -eq 'claude' -and ($_.Alias -eq 'cc' -or 'cc' -in $_.Aliases) })
        if ($ccAccounts.Count -ne 1) { Refuse "cannot resolve one configured Claude account for alias 'cc'; add it to the accounts settings." }
        if ($ccAccounts[0].ConfigDir) {
            $ccEnvVar = if ($ccAccounts[0].EnvVar) { $ccAccounts[0].EnvVar } else { 'CLAUDE_CONFIG_DIR' }
            $psi.Environment[$ccEnvVar] = $ccAccounts[0].ConfigDir
        }
        # The real claude.exe, never the PATH shim or a .cmd wrapper: no console window, no argument cut at a line break.
        $psi.FileName = @((Get-AiSetting -Name 'claudeExe' -Default (Join-Path $env:APPDATA 'npm\node_modules\@anthropic-ai\claude-code\bin\claude.exe'))) +
            @(Get-Command claude.exe -CommandType Application -All -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -notlike '*\AIAgents\shims\*' } | ForEach-Object Source) |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        if (-not $psi.FileName) { Refuse 'claude.exe not found (set claudeExe in the toolkit settings).' }
        $ccEffort = if ($Effort -eq 'minimal') { 'low' } else { $Effort }
        $cl = @('--dangerously-skip-permissions', '-p', $prompt, '--model', $Model, '--effort', $ccEffort,
                '--max-turns', "$MaxSteps", '--output-format', 'stream-json', '--verbose')
        if ($Session) { $cl += @('--resume', $Session) }
        foreach ($a in $cl) { $psi.ArgumentList.Add($a) }
    }
}

try {
    [IO.File]::WriteAllText($promptFile, $prompt)
    $t0 = Get-Date
    . (Join-Path $PSScriptRoot owned-command.ps1)
    Protect-AiCommand $psi
    $proc = [Diagnostics.Process]::Start($psi)
} catch {
    Remove-Item -LiteralPath $promptFile -Force -ErrorAction SilentlyContinue
    throw
}
$proc.StandardInput.Close()
$errTask = $proc.StandardError.ReadToEndAsync()
$tokens = 0; $tokIn = 0L; $tokCached = 0L; $tokOut = 0L; $tokReasoning = 0L; $steps = 0; $stop = $null; $text = [Collections.Generic.List[string]]::new(); $sid = $Session
$seenMsg = @{}

$pending = $proc.StandardOutput.ReadLineAsync()
$stepFreePattern = [string](Get-AiSetting -Name 'pieceStepFreeFiles' -Default '(^|[\\/])\.tmp[\\/]worker_[^\\/]*\.json$')
while ($true) {
    if (((Get-Date) - $t0).TotalMinutes -ge $TimeoutMin) { $stop = "time cap ($TimeoutMin min)"; break }
    if (-not $pending.Wait(1000)) { continue }
    $line = $pending.Result
    if ($null -eq $line) { break }
    $pending = $proc.StandardOutput.ReadLineAsync()
    if ($line -notmatch '^\s*\{') { continue }
    try { $e = $line | ConvertFrom-Json -Depth 30 } catch { continue }
    switch ($To) {
        'oc' {
            if ($e.sessionID) { $sid = $e.sessionID }
            if ($e.type -eq 'step_finish') {
                $k = $e.part.tokens; $steps++
                $u = Get-UsageParts oc $k; $tokIn += $u.in; $tokCached += $u.cached; $tokOut += $u.out; $tokReasoning += $u.reasoning
                $tokens += $u.in + $u.out + $u.reasoning
            } elseif ($e.type -eq 'text' -and $e.part.text) { $text.Add($e.part.text) }
            elseif ($e.type -eq 'error') { $text.Add("ERROR: $($e.error.message)") }
        }
        { $_ -in 'cj', 'cf' } {
            if ($e.type -eq 'thread.started') { $sid = $e.thread_id }
            elseif ($e.type -eq 'item.completed') {
                if (Test-PieceStepCounts $e.item $stepFreePattern) { $steps++ }
                elseif ($e.item.type -eq 'agent_message') { $text.Add($e.item.text) }
                elseif ($e.item.type -eq 'error' -and $e.item.message -notmatch 'bypass-hook-trust') { $text.Add("ERROR: $($e.item.message)") }
            } elseif ($e.type -eq 'turn.completed') {
                try {
                $rawCurrent = $e.usage
                if ($null -eq $rawCurrent.PSObject.Properties['total_tokens']) {
                    $rawCurrent | Add-Member -NotePropertyName total_tokens -NotePropertyValue ([long]$rawCurrent.input_tokens + [long]$rawCurrent.output_tokens)
                }
                $codexCurrent = $rawCurrent
                $delta = Get-CodexUsageDelta -Baseline $codexBaseline -Current $codexCurrent
                $tokIn = $delta.in; $tokCached = $delta.cached; $tokOut = $delta.out; $tokReasoning = $delta.reasoning
                $tokens = $delta.total
                $codexUsageStatus = 'streamed'
                } catch {
                    $codexUsageStatus = 'stream-invalid'
                    $codexUsageError = $_.Exception.Message
                    $tokIn = $null; $tokCached = $null; $tokOut = $null; $tokReasoning = $null; $tokens = $null
                }
            } elseif ($e.type -in 'turn.failed', 'error') { $text.Add("ERROR: $($e.error.message)$($e.message)") }
        }
        'cc' {
            if ($e.session_id) { $sid = $e.session_id }
            if ($e.type -eq 'assistant' -and $e.message.usage) {
                $u = $e.message.usage
                $parts = Get-UsageParts claude $u
                $n = $parts.in + $parts.out + $parts.reasoning
                # One API message can arrive as several events: count each message once (last value wins).
                if ($seenMsg.ContainsKey($e.message.id)) { $old = $seenMsg[$e.message.id]; $tokens -= ($old.in + $old.out + $old.reasoning); $tokIn -= $old.in; $tokCached -= $old.cached; $tokOut -= $old.out; $tokReasoning -= $old.reasoning } else { $steps++ }
                $seenMsg[$e.message.id] = $parts; $tokens += $n; $tokIn += $parts.in; $tokCached += $parts.cached; $tokOut += $parts.out; $tokReasoning += $parts.reasoning
            } elseif ($e.type -eq 'result') { if ($e.result) { $text.Add($e.result) }; if ($e.is_error) { $text.Add("ERROR: $($e.subtype)") } }
        }
    }
    if ($codexUsageStatus -eq 'stream-invalid') { break }
    if ($tokens -gt $Budget) { $stop = "token cap ($([int]($tokens/1000))k > $([int]($Budget/1000))k)"; break }
    if ($To -in 'cj', 'cf' -and $steps -gt $MaxSteps) { $stop = "step cap ($MaxSteps)"; break }
}
if (($stop -or $codexUsageStatus -eq 'stream-invalid') -and -not $proc.HasExited) { $proc.Kill($true) }
if (-not $proc.WaitForExit(30000)) { $proc.Kill($true); $proc.WaitForExit() }
$code = if ($proc.HasExited) { $proc.ExitCode } else { -1 }
$stderr = try { $errTask.Result } catch { '' }
if ($To -in 'cj', 'cf' -and $null -eq $codexCurrent -and $codexUsageStatus -ne 'stream-invalid') {
    try {
        if (-not $codexTranscriptPath -and $sid) {
            $sessionRoots = @((Join-Path $codexAccount.ConfigDir 'sessions'), (Join-Path $codexAccount.ConfigDir 'archived_sessions'))
            $sessionFiles = @($sessionRoots | Where-Object { Test-Path -LiteralPath $_ -PathType Container } | ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter '*.jsonl' -File -Recurse } | Where-Object { $_.Name.IndexOf($sid, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
            if ($sessionFiles.Count -ne 1) { throw "expected one session transcript, found $($sessionFiles.Count)" }
            $codexTranscriptPath = $sessionFiles[0].FullName
        }
        if (-not $codexTranscriptPath) { throw 'no session transcript path is available' }
        $codexCurrent = Get-CodexUsageBaseline -TranscriptPath $codexTranscriptPath -RequireUsage -AfterByteOffset $codexPrelaunchByteOffset
        $delta = Get-CodexUsageDelta -Baseline $codexBaseline -Current $codexCurrent
        $tokIn = $delta.in; $tokCached = $delta.cached; $tokOut = $delta.out; $tokReasoning = $delta.reasoning
        $tokens = $delta.total
        $codexUsageBasis = 'post-exit-transcript-fallback'
        $codexUsageStatus = 'fallback-recorded'
        if (-not $stop -and $tokens -gt $Budget) { $stop = "token cap ($([int]($tokens/1000))k > $([int]($Budget/1000))k)" }
    } catch {
        $codexUsageStatus = 'fallback-unavailable'
        $codexUsageError = $_.Exception.Message
        $tokIn = $null; $tokCached = $null; $tokOut = $null; $tokReasoning = $null; $tokens = $null
    }
}
Remove-Item -LiteralPath $promptFile -ErrorAction SilentlyContinue
if ($To -eq 'jimmy') {
    # No token counts from this endpoint: steps = replies used, tokens = an estimate from the saved thread.
    try {
        $jr = @(Get-Content -LiteralPath "$jimmyTasks.result.json" -Raw | ConvertFrom-Json)[0]
        $steps = [int]$jr.rounds; $sid = [string]$jr.thread
        $text.Add("jimmy: $($jr.status) after $($jr.rounds) replies. $((([string]$jr.detail) -split "`n")[0])")
        if ($sid -and (Test-Path -LiteralPath $sid)) { $tokIn = [long]((Get-Item -LiteralPath $sid).Length / 4); $tokens = $tokIn }
    } catch {}
    foreach ($tmp in $jimmyTasks, "$jimmyTasks.result.json", $jimmyCheck) { if ($tmp) { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue } }
}if ($To -eq 'oc' -and -not $stop -and $steps -ge $MaxSteps) { $stop = "step cap ($MaxSteps)" }
$secs = [int]((Get-Date) - $t0).TotalSeconds

# ---- the lead's check + scope report --------------------------------------------------
$result = 'done'; $checkOut = ''; $checkLog = $null
$checkExitCode = $stdoutBytes = $stderrBytes = $null
$syntaxMessages = @()
foreach ($file in $Files) {
    $path = Join-Path $Dir $file
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $message = Test-PieceFileSyntax -Path $path
        if ($message) { $syntaxMessages += $message }
    }
}
if ($syntaxMessages.Count) {
    $result = 'fail'
    $checkOut = "piece: syntax:`n" + ($syntaxMessages -join "`n")
} elseif ($Check) {
    $cp = [Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($a in @('-NoProfile', '-NonInteractive', '-Command', $Check)) { $cp.ArgumentList.Add($a) }
    $cp.UseShellExecute = $false; $cp.CreateNoWindow = $true; $cp.WorkingDirectory = $Dir
    $cp.RedirectStandardOutput = $true; $cp.RedirectStandardError = $true
    # Checks written as `bash -c "..."` must work from a slot shell whose PATH has git but not bash:
    # Git for Windows puts git.exe in ...\Git\cmd and bash.exe in ...\Git\bin.
    if (-not (Get-Command bash.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        $gitCmd = Get-Command git.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($gitCmd) {
            $gitBin = Join-Path (Split-Path (Split-Path $gitCmd.Source -Parent) -Parent) 'bin'
            if (Test-Path -LiteralPath (Join-Path $gitBin 'bash.exe')) { $cp.Environment['PATH'] = "$env:PATH;$gitBin" }
        }
    }
    Protect-AiCommand $cp
    $checkDir = if ($CheckLogDirectory) {
        if (-not [IO.Path]::IsPathFullyQualified($CheckLogDirectory)) {
            throw 'CheckLogDirectory must be an absolute path.'
        }
        $CheckLogDirectory
    } else {
        Join-Path $env:LOCALAPPDATA 'AIAgents/checks'
    }
    $null = [IO.Directory]::CreateDirectory($checkDir)
    $checkLog = Join-Path $checkDir "$([guid]::NewGuid().ToString('n')).log"
    $errPath = "$checkLog.stderr.partial"
    $output = $errors = $c = $null
    try {
        # Leave captured bytes readable if the queue must terminate the gate.
        $output = [IO.FileStream]::new($checkLog, 'CreateNew', 'ReadWrite', 'Read', 1)
        $errors = [IO.FileStream]::new($errPath, 'CreateNew', 'ReadWrite', 'Read', 1)
        $c = [Diagnostics.Process]::Start($cp)
        $o = $c.StandardOutput.BaseStream.CopyToAsync($output)
        $r = $c.StandardError.BaseStream.CopyToAsync($errors)
        if (-not $c.WaitForExit($CheckTimeoutMin * 60000)) {
            if (!$c.HasExited) { $c.Kill($true) }
            $c.WaitForExit()
            $result = 'check-timeout'
        } else {
            $result = if ($c.ExitCode -eq 0) { 'pass' } else { 'fail' }
        }
        $checkExitCode = $c.ExitCode
        $null = $o.GetAwaiter().GetResult()
        $null = $r.GetAwaiter().GetResult()
        $stdoutBytes = $output.Length
        $stderrBytes = $errors.Length
        $newline = [Text.Encoding]::UTF8.GetBytes([Environment]::NewLine)
        $output.Write($newline, 0, $newline.Length)
        $errors.Position = 0
        $errors.CopyTo($output)
        $output.Flush()
        $errors.Dispose()
        [IO.File]::Delete($errPath)
        # Preserve the full artifact while bounding the console and retry prompt.
        $output.Position = [Math]::Max(0L, $output.Length - 16384L)
        $reader = [IO.StreamReader]::new($output, [Text.Encoding]::UTF8, $false, 4096, $true)
        try {
            $checkOut = (($reader.ReadToEnd() -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 15) -join "`n")
        } finally { $reader.Dispose() }
    } finally {
        if ($c) {
            try {
                if (!$c.HasExited) { $c.Kill($true); $c.WaitForExit() }
            } finally { $c.Dispose() }
        }
        if ($errors) { $errors.Dispose() }
        if ($output) { $output.Dispose() }
    }
}
$after = Get-Dirty
$hashAfter = [ordered]@{}
foreach ($file in $Files) {
    $path = Join-Path $Dir $file
    $hashAfter[$file] = if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { '' }
}
if (-not $Doc -and $result -eq 'pass' -and -not (@($Files | Where-Object { $hashBefore[$_] -ne $hashAfter[$_] }).Count)) { $result = 'no-change' }
if ((Get-PieceResultForRun -Steps $steps -Tokens $tokens -Changed $true) -eq 'error') { $result = 'error' }
if ($codexUsageStatus -in 'fallback-unavailable', 'stream-invalid') { $result = 'error' }
$norm = { param($l) ($l.Substring([Math]::Min(3, $l.Length)) -replace '^"|"$', '') -replace '/', '\' }
$allowed = $Files | ForEach-Object { $_ -replace '/', '\' }
$outside = @($after | Where-Object { $before -notcontains $_ } | ForEach-Object { & $norm $_ } |
    Where-Object { $_ -notmatch '^\.tmp\\' } |
    # Files the gate or the test runner writes are not edits by the worker.
    Where-Object { $_ -notmatch '(^|\\)(\.piece-run\.log|testResults\.xml)$' } |
    Where-Object { $p = $_; -not ($allowed | Where-Object { $p -eq $_ -or $p.EndsWith("\$_") }) })
$finalResult = Get-PieceFinalResult -Stop $stop -CheckResult $result -OutsideEdits ([bool]$outside.Count) -WorkerCode $code -CheckCode $checkExitCode
$result = $finalResult.Result
$capDecision = $finalResult.CapDecision

# ---- ledger + report ---------------------------------------------------------------------
$ledger = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
New-Item -ItemType Directory -Force -Path (Split-Path $ledger) | Out-Null
$rec = [ordered]@{ at = (Get-Date).ToString('o'); to = $To; model = $Model; effort = $Effort; dir = $Dir; files = $Files; session = $sid; itemId = $ItemId
    in = $tokIn; cached = $tokCached; out = $tokOut; reasoning = $tokReasoning; steps = $steps; tokens = $tokens; secs = $secs; result = $result; stop = $stop; outside = $outside; checkLog = $checkLog
    workerExitCode = $code; checkExitCode = $checkExitCode; checkStdoutBytes = $stdoutBytes; checkStderrBytes = $stderrBytes; briefChars = $Brief.Length }
if ($To -in 'cj', 'cf') { $rec.usage = [ordered]@{ basis = $codexUsageBasis; status = $codexUsageStatus; error = $codexUsageError; transcript = $codexTranscriptPath; prelaunchByteOffset = $codexPrelaunchByteOffset; account = $codexAccount.Alias; configDir = $codexAccount.ConfigDir; baseline = $codexBaseline; current = $codexCurrent } }
$rec.overCap = [bool]($capDecision -and $capDecision.OverCap)
$ledgerLine = $rec | ConvertTo-Json -Compress -Depth 4
for ($ledgerTry = 1; ; $ledgerTry++) {
    try { Add-Content -LiteralPath $ledger -Value $ledgerLine -ErrorAction Stop; break }
    catch [System.IO.IOException] { if ($ledgerTry -ge 40) { throw }; Start-Sleep -Milliseconds (50 * $ledgerTry) }
}
Write-PieceUsage -Agent $To -Model $Model -Effort $Effort -Job $sid -In $tokIn -Cached $tokCached -Out $tokOut -Reasoning $tokReasoning -Steps $steps -Secs $secs -Result $result -CodexTotals:($To -in 'cj', 'cf') -UsageUnavailable:($codexUsageStatus -in 'fallback-unavailable', 'stream-invalid')

if ($text.Count) { ($text | Select-Object -Last 3) -join "`n" | Write-Output }
if ($steps -eq 0 -and $tokens -eq 0) { "piece: worker did not start:"; ($stderr -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 5) -join "`n" }
elseif ($stderr -and $result -in 'error', 'stopped') { "--- worker stderr (tail)"; ($stderr -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 8) -join "`n" }
if ($checkOut) { "--- check: $Check"; $checkOut }
if ($outside) { "--- WARNING: edits outside -Files (review or revert): $($outside -join ', ')" }
$tokenReport = if ($codexUsageStatus -in 'fallback-unavailable', 'stream-invalid') { 'unavailable' } else { "$([int]($tokens/1000))k" }
"piece: to=$To model=$Model steps=$steps tokens=$tokenReport secs=$secs result=$result$(if ($result -eq 'no-change') { ' (the worker changed none of -Files)' } elseif ($stop) { " (${stop}: split the piece)" }) session=$sid"
# Codex sometimes answers without saving its edits. Retry once in the same session (both attempts are logged).
# A failed check is sent back once the same way, with the check output, so the worker fixes its own piece.
if (Test-ShouldAutoRetry -To $To -Result $result -Session $sid -NoAutoRetry:$NoAutoRetry -Stop ([string]$stop) -Outside:([bool]$outside.Count)) {
    "piece: $result, retrying once in the same session"
    $retryBrief = Join-Path ([IO.Path]::GetTempPath()) "piece-retry-$sid.md"
    Get-AutoRetryMessage -Result $result -Files $Files -Check $Check -CheckOut $checkOut | Set-Content -LiteralPath $retryBrief -Encoding utf8
    $retryArgs = @{} + $PSBoundParameters
    [void]$retryArgs.Remove('Brief'); $retryArgs['BriefFile'] = $retryBrief; $retryArgs['Session'] = $sid; $retryArgs['NoAutoRetry'] = $true
    Exit-PieceLock  # the retry is a new piece.ps1 process for the same folder; hand it the lock
    & $PSCommandPath @retryArgs
    $retryCode = $LASTEXITCODE
    Remove-Item -LiteralPath $retryBrief -ErrorAction SilentlyContinue
    exit $retryCode
}
} finally { Exit-PieceLock }
exit $finalResult.ExitCode
