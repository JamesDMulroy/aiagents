#requires -Version 7.0
# queue.ps1 - a work queue for worker slots, so no slot ever waits for an orchestrator.
#
# The orchestrator lines up as many small pieces as it likes. Each slot (a "work" loop) takes the next
# piece it is allowed to run, runs it through the gate (piece.ps1) or a plain command, records the result,
# writes an event, and takes the next piece at once. A slot cannot take a new piece until its current one
# has ended. Passed pieces wait in "done" for review: "accept" closes one, "reject" puts it back in the
# queue with the reviewer's note. The number of slots is whatever you start; the queue does not care.
#
#   queue.ps1 add    -Queue Q -Id p1 -ItemId <list-item> -To <worker> -Model <model> -Dir C:\repo -Files src\a.py -Check "pytest -q tests\test_a.py" -CheckTimeoutMin 12 -BriefFile b\p1.md
#   queue.ps1 import -Queue Q -From pieces.jsonl          (one JSON object per line, same field names as "add")
#   queue.ps1 work   -Queue Q -Slot a [-Tags local] [-Wait] [-WorkerErrorPauseSeconds 300]   (the slot loop; start one per slot)
#   queue.ps1 status -Queue Q                              (counts, slots, what is idle and why)
#   queue.ps1 events -Queue Q [-Tail 20] [-Follow]         (one JSON line per start/pass/fail/held/accept/reject)
#   queue.ps1 review -Queue Q                              (pieces that passed and wait for the reviewer)
#   queue.ps1 accept -Queue Q -Id p1        |  reject -Queue Q -Id p1 -Note "test passes but X is wrong"
#   queue.ps1 release -Queue Q -Id p1       (held or failed -> pending)   |  remove -Queue Q -Id p1 (pending only)
#   queue.ps1 stop -Queue Q -Slot a  (finish current piece; add -Cancel to interrupt and hold it)
#   queue.ps1 watch  -Queue Q [-Also Q2,Q3] [-LowWater 6] [-ReviewBatch 5] [-ReviewAgeMinutes 30] [-StallMinutes 30]
#                    [-Ignore low,review,...] [-TimeoutMinutes 120] [-Once]
#       Blocks with no model in the loop and ends (exit 10, one JSON line per queue) only when someone has to
#       decide something: "low" (fewer than LowWater pieces lined up), "starved" (an idle slot and nothing ready),
#       "review" (a batch waits, or the oldest has waited too long), "failed"/"held" (new ones only), "dead"
#       (a slot's process is gone; its piece is put back), "stalled" (a slot's log has not moved), "noslot"
#       (ready pieces and no live slot). The orchestrator runs ONE watch, sleeps, and wakes only for these.
#   queue.ps1 pack   -Queue Q [-Tail 5] [-MaxChars 2500] [-PackState done|accepted]   (a short review pack per passed piece, for a QC agent)
#
# -Queue takes a path, or a bare name: a name is a durable queue under %LOCALAPPDATA%\AIAgents\queues\<name>,
# so any session can add pieces to it.
#
# Piece fields: Id; mandatory canonical ItemId linking new pieces to the work list; To/Model/Effort/Dir/Files/Check/BriefFile (passed to the gate) or Run (a command line run
# in Dir; exit 0 = pass); Tag (only slots started with that tag take it); After (ids that must be done or
# accepted first); AfterAccepted (ids that must be accepted after QC); Lock (pieces with the same lock never run at the same time, e.g. one working tree);
# Priority (lower runs first); Escalate ("to:model" steps tried in order after a failure); MaxAttempts;
# OnPass (a command run in Dir after a pass, e.g. a commit; if it fails the attempt fails).
# AutoAccept (add): only a PLAN piece after a successful OnPass. This never closes a board item.
# Gate exit codes: 0 pass | 1 failed check, 4 worker error -> retry on the next step, then "failed"
#                  2 refused or out of quota -> next step, else "held" | 3 stopped at a cap -> "failed" (split it)
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0, Mandatory)]
    [ValidateSet('add', 'import', 'work', 'status', 'events', 'review', 'accept', 'reject', 'release', 'remove', 'stop', 'watch', 'pack')]
    [string]$Command,
    [Parameter(Mandatory)][string]$Queue,
    [string]$Id, [string]$ItemId, [string]$To, [string]$Model, [string]$Effort, [string]$Dir, [string[]]$Files,
    [string]$Check, [string]$BriefFile, [string]$Run, [string]$Tag, [string[]]$After, [string[]]$AfterAccepted, [string]$Lock,
    [int]$Priority = 50, [string[]]$Escalate, [int]$MaxAttempts = 3, [int]$CheckTimeoutMin = 0, [string]$OnPass,
    [string]$From, [string]$Slot, [string[]]$Tags, [switch]$Wait, [switch]$Cancel, [int]$PollSeconds = 10, [int]$WorkerErrorPauseSeconds = 300, [int]$QuotaWaitSeconds = 120,
    [Alias('Reason')][string]$Note, [switch]$Close, [int]$Tail = 20, [switch]$Follow, [switch]$AllowNonGitAcceptance,
    [string[]]$Also, [int]$LowWater = 6, [int]$ReviewBatch = 5, [int]$ReviewAgeMinutes = 30, [int]$StallMinutes = 30, [int]$OrphanGraceSeconds = 120,
    [string[]]$Ignore, [int]$TimeoutMinutes = 0, [switch]$Once, [int]$MaxChars = 2500, [int]$DiffChars = 4000,
    [switch]$AutoAccept, [switch]$Full, [string]$Backlog,
    [ValidateSet('done', 'accepted')][string]$PackState = 'done',
    [string]$Gate = (Join-Path $PSScriptRoot 'piece.ps1'),
    [string]$Machine
)
$ErrorActionPreference = 'Stop'
# Without a console the output code page is the OEM one; callers read this script's output as UTF-8.
try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
$Ignore = @($Ignore | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$States = 'pending', 'running', 'done', 'accepted', 'failed', 'held'
function Resolve-Queue { param([string]$Name) if ($Name -match '[\\/:]') { [IO.Path]::GetFullPath($Name) } else { Join-Path $env:LOCALAPPDATA "AIAgents\queues\$Name" } }
function Invoke-QueueRepositoryClaim {
    param([hashtable]$Piece, [string]$Slot, [scriptblock]$Producer)
    # A machine slot does not hold the folder for the whole run: remote-gate.ps1 takes the lease itself,
    # only while it reads the folder and while it applies and checks the result.
    $leasePath = if ($Machine -and (Split-Path $Gate -Leaf) -eq 'remote-gate.ps1') { $null } else { Get-RepositoryLeasePath -Directory $Piece.dir }
    if ($null -eq $leasePath) {
        return & $Producer $Piece
    }
    $lease = Enter-RepositoryLease -Path $leasePath
    if ($null -eq $lease) {
        return @{ status = 'busy'; slot = $Slot; reason = 'repository-busy' }
    }
    try { return & $Producer $Piece }
    finally { Exit-RepositoryLease -Lease $lease }
}
$Q = Resolve-Queue $Queue
$script:QueueScriptPath = $PSCommandPath
foreach ($d in $States + 'logs', 'slots', 'locks', 'briefs') { $null = New-Item -ItemType Directory -Force (Join-Path $Q $d) }
$EventFile = Join-Path $Q 'events.jsonl'

function Write-QueueEvent {
    param([hashtable]$Data)
    $line = ([ordered]@{ ts = [DateTime]::UtcNow.ToString('o') } + $Data) | ConvertTo-Json -Compress -Depth 5
    for ($i = 0; $i -lt 50; $i++) {
        try { [IO.File]::AppendAllText($EventFile, $line + "`n"); return } catch [IO.IOException] { Start-Sleep -Milliseconds 40 }
    }
    throw "could not write $EventFile"
}
function Get-Piece { param([string]$State, [string]$PieceId) Get-Content -Raw (Join-Path $Q $State "$PieceId.json") | ConvertFrom-Json -AsHashtable }
function Save-Piece { param([string]$State, [hashtable]$Piece) $Piece | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8 (Join-Path $Q $State "$($Piece.id).json") }
function Write-SlotFile {
    param([string]$Path, [string]$Text)
    for ($i = 0; $i -lt 5; $i++) {
        try {
            $tmp = "$Path.$([guid]::NewGuid().ToString('n')).tmp"
            try {
                [IO.File]::WriteAllText($tmp, $Text, [Text.UTF8Encoding]::new($false))
                [IO.File]::Move($tmp, $Path, $true)
            } finally { [IO.File]::Delete($tmp) }
            return $true
        } catch [IO.IOException], [UnauthorizedAccessException] {
            if ($i -lt 4) { Start-Sleep -Milliseconds 150 }
        }
    }
    return $false
}
function New-AttemptLogPaths {
    param([string]$PieceId)
    while ($true) {
        $identity = [guid]::NewGuid().ToString('N')
        $log = Join-Path $Q 'logs' "$PieceId.$identity.log"
        $productionLog = Join-Path $Q 'logs' "$PieceId.$identity.production.log"
        $stream = $null
        try {
            $stream = [IO.File]::Open($log, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        } catch [IO.IOException] {
            if ([IO.File]::Exists($log)) { continue }
            throw
        }
        $stream.Dispose()

        $stream = $null
        try {
            $stream = [IO.File]::Open($productionLog, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read)
        } catch [IO.IOException] {
            $allocationError = $_.Exception
            if ([IO.File]::Exists($productionLog)) {
                try { [IO.File]::Delete($log) } catch {
                    $cleanupError = $_.Exception
                    throw [AggregateException]::new('Attempt log path collided and its reservation could not be removed.', [Exception[]]@($allocationError, $cleanupError))
                }
                continue
            }
            try { [IO.File]::Delete($log) } catch {
                $cleanupError = $_.Exception
                throw [AggregateException]::new('Attempt log allocation failed and its reservation could not be removed.', [Exception[]]@($allocationError, $cleanupError))
            }
            throw $allocationError
        } catch {
            $allocationError = $_.Exception
            try { [IO.File]::Delete($log) } catch {
                $cleanupError = $_.Exception
                throw [AggregateException]::new('Attempt log allocation failed and its reservation could not be removed.', [Exception[]]@($allocationError, $cleanupError))
            }
            throw $allocationError
        }
        $stream.Dispose()
        return @{ log = $log; productionLog = $productionLog }
    }
}
function Find-State { param([string]$PieceId) foreach ($s in $States) { if (Test-Path (Join-Path $Q $s "$PieceId.json")) { return $s } } }
function Get-Pieces { param([string]$State) Get-ChildItem (Join-Path $Q $State) -Filter *.json | ForEach-Object {
    # A slot may move the file between the listing and the read: skip it, the next pass sees it in its new folder.
    $raw = Get-Content -Raw -LiteralPath $_.FullName -ErrorAction SilentlyContinue
    if ($raw) { $raw | ConvertFrom-Json -AsHashtable }
} }
function Move-Piece {
    # The rename is the claim: only one caller can move a file that exists once.
    param([string]$PieceId, [string]$FromState, [string]$ToState)
    try { [IO.File]::Move((Join-Path $Q $FromState "$PieceId.json"), (Join-Path $Q $ToState "$PieceId.json")); return $true } catch { return $false }
}
function Add-Piece {
    param([hashtable]$P)
    if ($P.id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { throw "bad id '$($P.id)': letters, digits, . _ - only" }
    if (-not $P.ContainsKey('itemId') -or $P.itemId -isnot [string] -or -not [regex]::IsMatch($P.itemId, '\A[A-Za-z0-9][A-Za-z0-9._-]*\z')) { throw 'itemId must be a canonical identifier: letters and digits followed by letters, digits, ., _, or -' }
    if ($P.ContainsKey('afterAccepted')) { foreach ($dependency in @($P.afterAccepted)) {
        if ($dependency -isnot [string] -or -not [regex]::IsMatch($dependency, '\A[A-Za-z0-9][A-Za-z0-9._-]*\z')) {
            throw 'accepted prerequisite must be a safe piece identifier'
        }
    } }
    if (Find-State $P.id) { throw "id '$($P.id)' already exists in the queue ($(Find-State $P.id)); an id is used once" }
    if (-not $P.run -and -not ($P.dir -and $P.files -and $P.briefFile)) { throw "piece '$($P.id)' needs Run, or Dir + Files + BriefFile for the gate" }
    if (-not $P.run -and @($P.files).Count -gt 12) { throw "piece '$($P.id)': a gate piece holds at most 12 files (got $(@($P.files).Count)). Split it." }
    # A Git Bash path (/c/...) is not a path to pwsh or cmd: the check fails every time, whatever the worker wrote.
    foreach ($k in 'check', 'run') {
        if ($IsWindows -and $P[$k] -match '(?<![\w:/.\\-])/[a-zA-Z]/[\w.-]+/') { throw "piece '$($P.id)': $k uses a Git Bash path ($($Matches[0])...). Write it as C:/... so the shell can find it." }
    }
    if (-not [string]::IsNullOrWhiteSpace($P.check)) {
        try {
            . (Join-Path $PSScriptRoot 'check-command.ps1')
            Assert-CheckCommandSafe $P.check
        } catch {
            throw "piece '$($P.id)': unsafe check command: $($_.Exception.Message)"
        }
    }
    if ($P.check -and -not $P.run) {
        $allowed = '_', 'PSItem', 'LASTEXITCODE', 'true', 'false', 'null', 'PSScriptRoot'
        foreach ($m in [regex]::Matches($P.check, '(?<![\w])\$(?<name>[A-Za-z][A-Za-z0-9_]*|\{[^}]+\})')) {
            $name = $m.Groups['name'].Value.Trim('{}')
            if ($name -notin $allowed -and -not $name.StartsWith('env:') -and $P.check -notmatch "\$\{?$([regex]::Escape($name))\}?\s*=") {
                throw "piece '$($P.id)': check uses unset variable `$$name; fix it because an unset variable expands to nothing and the check then points at a wrong path."
            }
        }
    }
    if ($P.dir -and -not (Test-Path -LiteralPath $P.dir -PathType Container)) { throw "piece '$($P.id)': dir does not exist; fix the directory path." }
    if ($P.to -eq 'jimmy' -and -not $P.run) {
        if (@($P.files).Count -gt 1) { throw "piece '$($P.id)': jimmy writes exactly one file per piece (-Files <one file>). Split it, or use cj." }
        $jimmyFileName = [IO.Path]::GetFileName([string]$P.files[0])
        $jimmyBriefName = [IO.Path]::GetFileName([string]$P.briefFile)
        if ("$jimmyFileName $jimmyBriefName" -match '(?i)\b(auth|login|passw|secret|token|credential|crypt|session|oauth|csrf|captcha|privacy)') {
            throw "piece '$($P.id)': jimmy never gets security or privacy pieces. That piece belongs to the lead."
        }
        $jimmyTarget = Join-Path $P.dir $P.files[0]
        if (Test-Path -LiteralPath $jimmyTarget -PathType Leaf) {
            $jimmyLength = (Get-Content -LiteralPath $jimmyTarget -Raw).Length
            if ($jimmyLength -gt 10000) { throw "piece '$($P.id)': $($P.files[0]) is $jimmyLength chars; jimmy rewrites the whole file and handles at most 10000. Use cj." }
        }
    }
    if (-not $P.run) {
        if (-not (Test-Path -LiteralPath $P.briefFile -PathType Leaf)) { throw "piece '$($P.id)': briefFile does not exist; fix the brief file path." }
        $briefLength = (Get-Content -Raw -LiteralPath $P.briefFile).Length
        if ($briefLength -gt 12000) { throw "piece '$($P.id)': briefFile is $briefLength characters; shorten it to 12000 characters or fewer." }
    }
    $P.seq = [DateTime]::UtcNow.Ticks; $P.attempts = 0; $P.step = 0; $P.notes = @(); $P.history = @()
    if (-not $P.ContainsKey('priority')) { $P.priority = 50 }
    if (-not $P.ContainsKey('maxAttempts')) { $P.maxAttempts = 3 }
    if ($P.ContainsKey('checkTimeoutMin')) {
        $timeoutText = [string]$P.checkTimeoutMin
        $timeoutValue = 0L
        $validTimeout = [long]::TryParse($timeoutText, [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$timeoutValue)
        if (-not $validTimeout -or $timeoutText -notmatch '^\d+$' -or $timeoutValue -lt 1 -or $timeoutValue -gt 60) {
            throw "piece '$($P.id)': checkTimeoutMin must be a whole number from 1 to 60."
        }
    }
    Save-Piece pending $P
    Write-QueueEvent @{ event = 'added'; id = $P.id }
}
function Test-Eligible {
    param([hashtable]$P, [string[]]$SlotTags)
    if ($P.tag -and $P.tag -notin $SlotTags) { return 'tag' }
    # A dependency closed with remove -Close (merged by the lead outside the queue) counts as met.
    foreach ($a in @($P.after)) { if ($a -and (Find-State $a) -notin 'done', 'accepted' -and -not (Test-Path (Join-Path $Q 'closed' "$a.json"))) { return "after $a" } }
    if ($P.ContainsKey('afterAccepted')) { foreach ($a in @($P.afterAccepted)) { if ((Find-State $a) -ne 'accepted') { return "afterAccepted $a" } } }
    if ($P.lock -and (Test-Path (Join-Path $Q 'locks' "$($P.lock).lock"))) { return "lock $($P.lock)" }
    $place = Get-Placement
    $why = Get-PlacementBlock -Piece $P -Settings $place.settings -MachineId $place.machine
    if ($why) { return $why }
    # A routed piece waits when none of its workers is on this machine.
    if ($null -ne (Get-MachineWorkers -Settings $place.settings -MachineId $place.machine)) {
        try { Set-Route ([hashtable]$P.Clone()) } catch { if ("$_" -match 'no eligible worker') { return "no worker for this piece is on $($place.machine)" } }
    }
    return $null
}
. (Join-Path $PSScriptRoot 'placement.ps1')
function Get-Placement {
    # The machines settings and this slot's machine id, read again at most every 30 seconds.
    if (-not $script:Placement -or $script:Placement.at -lt (Get-Date).AddSeconds(-30)) {
        $s = Get-PlacementSettings
        $script:Placement = @{ at = Get-Date; settings = $s; machine = (Get-PlacementMachine -Settings $s -Machine $Machine) }
    }
    $script:Placement
}
function Set-Route {
    # Enforced: worker, model and effort come from the piece's task level, cheapest first.
    # The table is config\routing.default.json; your own copy at %LOCALAPPDATA%\AIAgents\routing.json wins.
    # A piece may set "level" (1-3); otherwise it is worked out from its files. "pin": true keeps the piece's own To/Model.
    # Workers listed in %LOCALAPPDATA%\AIAgents\workers-out.txt (one per line) are skipped while their quota is out.
    param([hashtable]$P)
    # A piece queued to cc (Claude) stays on cc: the ladder holds only the Codex and oc workers.
    if ($P.run -or $P.pin -or $P.id -match 'PLAN' -or "$($P.to)" -eq 'cc') { return }
    $own = Join-Path $env:LOCALAPPDATA 'AIAgents\routing.json'
    $cfgFile = if (Test-Path -LiteralPath $own) { $own } else { Join-Path (Split-Path $Gate) '..\config\routing.default.json' }
    if (-not (Test-Path -LiteralPath $cfgFile)) { return }
    $cfg = Get-Content -Raw -LiteralPath $cfgFile | ConvertFrom-Json
    $files = @($P.files)
    if (-not $P.level) {
        $P.level = if ($P.fix -or $files.Count -gt 1) { 3 }
        elseif (-not ($files | Where-Object { $_ -notmatch $cfg.level1Files })) { 1 }
        else { 2 }
    }
    $row = $cfg.levels."$([int]$P.level)"
    if (-not $row) { return }
    if (-not @($row.ladder).Count) { return }
    $outFile = Join-Path $env:LOCALAPPDATA 'AIAgents\workers-out.txt'
    $out = @(if (Test-Path -LiteralPath $outFile) { Get-Content -LiteralPath $outFile | ForEach-Object { $_.Trim() } | Where-Object { $_ } })
    # Security or privacy file names never go to the workers named in noSecurityWork.
    if ($cfg.securityNames -and ($files -join ' ') -match $cfg.securityNames) { $out += @($cfg.noSecurityWork) }
    # Workers that are not on this slot's machine (machines settings, "available") are skipped too.
    $place = Get-Placement
    $here = Get-MachineWorkers -Settings $place.settings -MachineId $place.machine
    if ($null -ne $here) {
        foreach ($w in $cfg.workers.PSObject.Properties) { if ($w.Name -notin $here -and [string]$w.Value -notin $here) { $out += $w.Name, [string]$w.Value } }
    }
    # Resolve and validate the whole ladder before changing the assignment.
    # Exclusions can name either a configured alias or its actual worker.
    $ladder = @(foreach ($entry in @($row.ladder)) {
        $alias = ($entry -split ':', 2)[0]
        $resolved = [string]$cfg.workers.$alias
        if ([string]::IsNullOrWhiteSpace($resolved)) {
            throw "routing configuration '$cfgFile': missing worker mapping for '$alias'"
        }
        if ($alias -notin $out -and $resolved -notin $out) { $entry }
    })
    if (-not $ladder.Count) { throw "routing configuration '$cfgFile': no eligible worker for level $($P.level)" }
    $selected = $ladder[0] -split ':', 2
    $worker = $selected[0]
    $P.to = $cfg.workers.$worker
    if (-not $P.to) { return }
    $P.model = $selected[1]
    $P.escalate = @($ladder | Select-Object -Skip 1 | ForEach-Object {
        $parts = $_ -split ':', 2
        $mappedWorker = $cfg.workers.($parts[0])
        if ($mappedWorker) { "$mappedWorker`:$($parts[1])" }
    })
    $P.effort = if ($P.step -ge 2 -and $row.effort -ne 'low') { 'high' } else { $row.effort }
}
function Get-Step {
    # Step 0 is the piece's own To/Model; later steps come from escalate ("to:model" or "model").
    param([hashtable]$P)
    Set-Route $P
    $to = $P.to; $model = $P.model
    if ($P.step -gt 0 -and $P.escalate) {
        $e = @($P.escalate)[[Math]::Min($P.step, @($P.escalate).Count) - 1]
        if ($e -match ':') { $to, $model = $e -split ':', 2 } else { $model = $e }
    }
    @{ to = $to; model = $model }
}
function Get-FallbackChain {
    # Ordered "worker" or "worker:model" entries. A string may be comma separated. Empty input gives the default chain:
    # cj, cf, oc; then oc's free models (never for confidential pieces); then Claude haiku last.
    param($Chain)
    $items = @(@($Chain) | Where-Object { $_ } | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($items.Count) { return $items }
    # The oc free/preview tier comes only from %LOCALAPPDATA%\AIAgents\config.json "ocFreeModels": [...]; none configured = tier skipped.
    # jimmy is never in the default chain: it only runs pieces that were queued to it.
    $free = @()
    $cfgFile = Join-Path $env:LOCALAPPDATA 'AIAgents\config.json'
    if (Test-Path -LiteralPath $cfgFile) {
        try { $free = @((Get-Content -Raw -LiteralPath $cfgFile | ConvertFrom-Json).ocFreeModels | Where-Object { $_ } | ForEach-Object { "oc:$_" }) } catch { $free = @() }
    }
    @('cj', 'cf', 'oc') + $free + @('cc:haiku')
}
function Get-FallbackModel {
    # Model and effort a substituted worker runs with, so piece.ps1 accepts the piece. Built-in defaults; override per
    # worker in %LOCALAPPDATA%\AIAgents\config.json: "fallbackModels": {"oc": {"model": "kimi", "effort": "medium"}}.
    param([string]$Worker)
    $d = @{ cj = @('gpt-reserve', 'medium'); cf = @('gpt-reserve', 'medium'); oc = @('kimi', 'medium'); cc = @('haiku', 'low'); jimmy = @('llama3.1-8b', 'low') }
    $m, $e = $d[$Worker]
    $cfgFile = Join-Path $env:LOCALAPPDATA 'AIAgents\config.json'
    if (Test-Path -LiteralPath $cfgFile) {
        try {
            $o = (Get-Content -Raw -LiteralPath $cfgFile | ConvertFrom-Json).fallbackModels.$Worker
            if ($o.model) { $m = [string]$o.model }
            if ($o.effort) { $e = [string]$o.effort }
        } catch { }
    }
    @{ model = "$m"; effort = "$e" }
}
function Resolve-PieceWorker {
    # Pure: which worker takes this piece now. action = keep (run as set), substitute (next worker in the chain that
    # has quota) or wait (the whole chain is out: the slot tries other pieces). Chain: the piece's "fallback", else the
    # queue's, else the default. "fallback": "none" pins the piece. Only entries after the piece's own are tried (up a
    # tier, never down). Confidential pieces ("confidential": true, or a folder named oac) never go to a -free or
    # -contributor model, nor to jimmy. -Out and -Tried hold "worker" (the whole worker) or "worker:model" (free models,
    # which are not in the paid pool, so a worker-level entry does not cover them).
    param([hashtable]$Piece, [string[]]$Out = @(), [string[]]$Tried = @(), $QueueChain = $null)
    $cur = [string]$Piece.to; $curModel = "$($Piece.model)"
    $keep = @{ action = 'keep'; to = $cur; model = $Piece.model }
    if ($Piece.run -or -not $cur -or $cur -eq 'cc') { return $keep }  # a cc piece is never moved to another worker
    if ("$($Piece.fallback)".Trim() -eq 'none') { return $keep }
    $unavailable = @(@($Out) + @($Tried) | Where-Object { $_ })
    $isFree = { param([string]$m) $m -match '(-free|-contributor)$' }
    $blocked = { param([string]$w, [string]$m) ("$w`:$m" -in $unavailable) -or ($w -in $unavailable -and -not (& $isFree $m)) }
    if (-not (& $blocked $cur $curModel)) { return $keep }
    $explicit = @(@($Piece.fallback) | Where-Object { $_ }).Count -or @(@($QueueChain) | Where-Object { $_ }).Count
    $source = if (@(@($Piece.fallback) | Where-Object { $_ }).Count) { $Piece.fallback } else { $QueueChain }
    $chain = @(Get-FallbackChain $source)
    $at = -1
    for ($i = 0; $i -lt $chain.Count; $i++) {
        $w, $m = $chain[$i] -split ':', 2
        if ($w -eq $cur -and ((& $isFree "$m") -eq (& $isFree $curModel))) { $at = $i; break }
    }
    # A worker outside the default chain (a test double) keeps its old behaviour unless the piece or queue names a chain.
    if ($at -lt 0 -and -not $explicit) { return $keep }
    $confidential = [bool]$Piece.confidential -or "$($Piece.dir)" -match '(?i)oac'  # includes a directory whose final component names OAC
    # The default chain is an availability order (any entry but the piece's own); an explicit chain only moves on.
    $try = if ($explicit) { @($chain | Select-Object -Skip ($at + 1)) } else { @($chain) }
    foreach ($entry in $try) {
        $w, $m = $entry -split ':', 2
        if ($w -eq 'jimmy') { continue }
        if ($w -eq $cur -and ((& $isFree "$m") -eq (& $isFree $curModel))) { continue }
        if (& $blocked $w "$m") { continue }
        if ($confidential -and (& $isFree "$m")) { continue }
        $fm = Get-FallbackModel $w
        if (-not $m) { $m = $fm.model }
        $why = "$cur out of quota; $w$(if ($m) { ':' + $m }) is next in the chain"
        return @{ action = 'substitute'; from = $cur; to = $w; model = "$m"; effort = $fm.effort; reason = $why }
    }
    @{ action = 'wait'; to = $cur; model = $Piece.model; from = $cur; reason = "$cur out of quota and all later workers in the chain are out or not allowed" }
}
function Get-WorkersOut {
    $f = Join-Path $env:LOCALAPPDATA 'AIAgents\workers-out.txt'
    @(if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f | ForEach-Object { $_.Trim() } | Where-Object { $_ } })
}
function Get-SlotOut {
    # Workers this slot cannot use now: those out of quota, plus, on a remote (server) slot, every worker the server
    # does not run (sf-piece allows only cj and cf by default), so such a piece waits in pending instead of being held.
    $o = @(Get-WorkersOut)
    if ($script:AllowedWorkers) { $o += @('cf','cj','oc','cc','jimmy' | Where-Object { $_ -notin $script:AllowedWorkers }) }
    # Workers that refused for quota at run time, remembered by this slot until their reset (or 30 minutes).
    if ($script:runtimeOut) {
        foreach ($k in @($script:runtimeOut.Keys)) {
            if ([DateTime]::UtcNow -lt $script:runtimeOut[$k]) { $o += $k } else { $script:runtimeOut.Remove($k) }
        }
    }
    if ($Machine -and (Split-Path $Gate -Leaf) -eq 'remote-gate.ps1') { $o += @('oc', 'cc', 'jimmy') }
    $o
}
function Get-QueueFallbackChain {
    # Per-queue chain: {"chain": ["cf","cj","oc","cc:sonnet"]} in <queue>\fallback.json; absent means the default.
    $f = Join-Path $Q 'fallback.json'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { (Get-Content -Raw -LiteralPath $f | ConvertFrom-Json).chain } catch { $null }
}
function Set-PieceSubstitution {
    # Record a substitution on the piece (original, actual, reason) and in the event log; the piece is saved by the caller.
    param([hashtable]$P, [hashtable]$Pick, [string]$SlotName)
    $P.substitutions = @(if ($P.substitutions) { $P.substitutions }) + @(@{ at = [DateTime]::UtcNow.ToString('o'); slot = $SlotName; from = $Pick.from; to = $Pick.to; model = $Pick.model; reason = $Pick.reason })
    Write-QueueEvent @{ event = 'substituted'; id = $P.id; slot = $SlotName; from = $Pick.from; to = $Pick.to; model = $Pick.model; reason = $Pick.reason }
}
function Test-RefillDue {
    # Pure: should the watcher start the refill sub-orchestrator now? One at a time, at most one start per MinMinutes,
    # only when a backlog file is configured and fewer than LowWater pieces are lined up.
    param([int]$Lined, [int]$LowWater, [string]$Backlog, [bool]$BacklogExists = $true, [bool]$RunningAlive = $false, $LastStartUtc = $null, [DateTime]$NowUtc = [DateTime]::UtcNow, [int]$MinMinutes = 15)
    if (-not $Backlog) { return @{ due = $false; reason = 'no backlog configured' } }
    if (-not $BacklogExists) { return @{ due = $false; reason = 'backlog file missing' } }
    if ($Lined -ge $LowWater) { return @{ due = $false; reason = 'queue not low' } }
    if ($RunningAlive) { return @{ due = $false; reason = 'a refill is running' } }
    if ($LastStartUtc -and ($NowUtc - ([DateTime]$LastStartUtc).ToUniversalTime()).TotalMinutes -lt $MinMinutes) { return @{ due = $false; reason = "last refill started under $MinMinutes minutes ago" } }
    @{ due = $true; reason = 'queue low and backlog configured' }
}
function Invoke-QueueRefill {
    # Thin launcher around Test-RefillDue. Returns 'started', 'running' or $null. State: <queue>/refill.json (pid, startedAt,
    # backlog); the backlog is the -Backlog parameter or the "backlog" entry of that same file.
    param([int]$Lined)
    $stateFile = Join-Path $Q 'refill.json'
    $state = @{}
    if (Test-Path -LiteralPath $stateFile) { try { $state = Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json -AsHashtable } catch { $state = @{} } }
    $backlogPath = if ($Backlog) { $Backlog } else { [string]$state.backlog }
    $alive = $false
    if ($state.pid) { $proc = Get-Process -Id ([int]$state.pid) -ErrorAction Ignore; $alive = [bool]($proc -and $proc.ProcessName -match '^(pwsh|powershell)$') }
    $d = Test-RefillDue -Lined $Lined -LowWater $LowWater -Backlog $backlogPath -BacklogExists ([bool]($backlogPath -and (Test-Path -LiteralPath $backlogPath))) -RunningAlive $alive -LastStartUtc $state.startedAt
    if ($alive -and $backlogPath) { return 'running' }
    if (-not $d.due) { return $null }
    # The cheapest capable worker with quota, through the same chain; the piece gate does the launch, hidden.
    $pick = Resolve-PieceWorker -Piece @{ to = 'cf'; model = ''; dir = (Split-Path $backlogPath) } -Out (Get-WorkersOut) -QueueChain (Get-QueueFallbackChain)
    if ($pick.action -eq 'wait') { return 'waiting' }
    $brief = Join-Path $Q 'refill-brief.md'
    "Read the backlog file $backlogPath. For each row that is not yet a piece in queue $Q, write a short brief file and add it with: pwsh -NoProfile -File $PSCommandPath add -Queue $Q -Id <id> ... Add at most 10 pieces, then stop." | Set-Content -Encoding utf8 $brief
    $pieceScript = Join-Path $PSScriptRoot 'piece.ps1'
    $cmd = "# keepalive refill`n& '$pieceScript' -To $($pick.to) $(if ($pick.model) { '-Model ' + $pick.model }) -Effort low -Dir '$(Split-Path $backlogPath)' -Files '$(Split-Path $backlogPath -Leaf)' -Check 'exit 0' -BriefFile '$brief'"
    $exe = (Get-Command pwsh -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    foreach ($arg in @('-NoProfile','-NonInteractive','-Command',$cmd)) { $info.ArgumentList.Add($arg) }
    $proc = [Diagnostics.Process]::Start($info)
    @{ pid = $proc.Id; startedAt = [DateTime]::UtcNow.ToString('o'); backlog = $backlogPath; to = $pick.to } | ConvertTo-Json | Set-Content -Encoding utf8 $stateFile
    Write-QueueEvent @{ event = 'refill'; pid = $proc.Id; backlog = $backlogPath; to = $pick.to }
    'started'
}
function Get-PieceResumeSession {
    param([hashtable]$P, [hashtable]$Route)
    # A continuation seed is separate from actual attempt history. It is consulted
    # only after newer attempts/refusals, and must carry a real gate log.
    $history = @($P.history)
    $hasSeed = $P.ContainsKey('resumeFrom')
    if ($hasSeed) { $history = @($P.resumeFrom) + $history }
    for ($i = $history.Count - 1; $i -ge 0; $i--) {
        if ($hasSeed -and $i -eq 0) {
            $seed = $history[0]
            if ($seed -isnot [hashtable] -or $seed.to -isnot [string] -or -not $seed.to -or $seed.log -isnot [string] -or -not $seed.log) {
                throw "Cannot resume '$($P.id)': continuation session evidence must name an account and gate log."
            }
        }
        $entry = $history[$i]
        if (-not $entry -or $entry.to -ne $Route.to) { return $null }
        if ([int]$entry.rc -eq 2) { continue }
        if (-not $entry.log -or -not (Test-Path -LiteralPath $entry.log -PathType Leaf)) { throw "Cannot resume '$($P.id)': prior session evidence is missing." }
        $pattern = '^piece: to=' + [regex]::Escape([string]$entry.to) + ' model=\S+ .+ session=([A-Za-z0-9][A-Za-z0-9_-]*)\s*$'
        $sessionId = $null
        $hasFooter = $false
        foreach ($line in [IO.File]::ReadLines([IO.Path]::GetFullPath($entry.log))) {
            if ($line -like 'piece: to=*') { $hasFooter = $true }
            if ($line -match $pattern) {
                $candidate = $Matches[1]
                if ($Route.to -eq 'oc') { $sessionId = $candidate }
                else { $parsed = [guid]::Empty; if ([guid]::TryParse($candidate, [ref]$parsed)) { $sessionId = $parsed.ToString() } }
            }
        }
        if (-not $sessionId) {
            $workerInterrupted = @([IO.File]::ReadLines([IO.Path]::GetFullPath($entry.log)) | Where-Object { $_ -match 'worker interrupted without a gate footer' }).Count -gt 0
            if (-not $hasFooter -and -not $workerInterrupted -and -not ($hasSeed -and $i -eq 0)) { continue }
            # The job never reached the machine, so no session was started: start fresh.
            $neverStarted = @([IO.File]::ReadLines([IO.Path]::GetFullPath($entry.log)) | Where-Object { $_ -match 'rc=4 cannot (reach the machine|send the job):' }).Count -gt 0
            if ($neverStarted) { continue }
            throw "Cannot resume '$($P.id)': prior gate session footer is missing or invalid."
        }
        return $sessionId
    }
    return $null
}
function Invoke-QueueSessionClaim {
    param(
        [hashtable]$Piece,
        [string]$Slot,
        [string]$Account,
        [string]$SessionId,
        [scriptblock]$Producer
    )
    # These identities are already resolved by the caller. Never route again
    # between acquiring the lease and invoking the producer.
    $lease = $null
    try {
        if (-not [string]::IsNullOrEmpty($SessionId)) {
            $lease = Enter-SessionLease -Account $Account -SessionId $SessionId
            if ($null -eq $lease) { return @{ status = 'busy'; slot = $Slot } }
        }
        $exitCode = & $Producer $Piece
        return @{ status = 'invoked'; slot = $Slot; exitCode = $exitCode }
    } finally {
        if ($null -ne $lease) { Exit-SessionLease -Lease $lease }
    }
}
function Invoke-QueueGateProcess {
    param([string[]]$Arguments, [string]$Directory, [string]$Log, [string]$Executable, [switch]$Append)
    $exe = if ($Executable) { $Executable } elseif ($IsWindows) { Join-Path $PSHOME 'pwsh.exe' } else { Join-Path $PSHOME 'pwsh' }
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $info.WorkingDirectory = $Directory
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.RedirectStandardInput = $true
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    . (Join-Path $PSScriptRoot owned-command.ps1)
    if ([IO.Path]::IsPathFullyQualified($exe) -and -not [IO.File]::Exists($exe)) {
        throw "Queue gate executable does not exist: $exe"
    }
    Protect-AiCommand $info
    $errorPath = $Log + '.' + [guid]::NewGuid().ToString('n') + '.stderr'
    $outputMode = if ($Append) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }
    $output = [IO.File]::Open($Log, $outputMode, [IO.FileAccess]::Write, [IO.FileShare]::Read); $errors = $null; $process = $null; $started = $false; $outCopy = $null; $errCopy = $null; $failure = $null; $rc = $null
    try {
        $errors = [IO.File]::Create($errorPath)
        $process = [Diagnostics.Process]::new(); $process.StartInfo = $info
        if (-not $process.Start()) { throw 'Queue gate failed to start.' }
        $started = $true
        $process.StandardInput.Close()
        $outCopy = $process.StandardOutput.BaseStream.CopyToAsync($output)
        $errCopy = $process.StandardError.BaseStream.CopyToAsync($errors)
        while (-not $process.WaitForExit(300)) {
            if ($stopFile -and (Test-Path -LiteralPath $stopFile) -and
                (Get-Content -LiteralPath $stopFile -First 1 -ErrorAction Ignore) -eq 'cancel') {
                if ($IsWindows) { $process.Kill() } else { $process.Kill($true) }
                $process.WaitForExit()
                $script:SlotCancelled = $true
                break
            }
        }
        [void]$outCopy.GetAwaiter().GetResult(); [void]$errCopy.GetAwaiter().GetResult()
        $rc = $process.ExitCode
        if ($script:SlotCancelled) { $script:SlotCancelExitCode = $rc }
    } catch {
        $failure = $_
        if ($started) {
            try { if (-not $process.HasExited) { $process.Kill($true) }; $process.WaitForExit() }
            catch { $failure.Exception.Data['OwnedProcessCleanupError'] = $_.Exception.Message }
        }
    } finally {
        # Finish both readers even when the other reader or WaitForExit failed.
        foreach ($copy in @($outCopy, $errCopy)) {
            if ($copy) {
                try { [void]$copy.GetAwaiter().GetResult() }
                catch {
                    if (-not $failure) { $failure = $_ }
                    else { $failure.Exception.Data['StreamDrainError'] = $_.Exception.Message }
                }
            }
        }
        try {
            if ($errors) { $errors.Dispose(); $errors = $null }
            if ([IO.File]::Exists($errorPath)) {
                $savedErrors = [IO.File]::OpenRead($errorPath)
                try { $savedErrors.CopyTo($output); $output.Flush() }
                finally { $savedErrors.Dispose() }
                # Delete the temporary copy only after its bytes are retained in the log.
                [IO.File]::Delete($errorPath)
            }
        } catch {
            if (-not $failure) { $failure = $_ }
            $failure.Exception.Data['RetainedStderrPath'] = $errorPath
            $failure.Exception.Data['StderrMergeError'] = $_.Exception.Message
        } finally {
            if ($process) { $process.Dispose() }
            if ($errors) { $errors.Dispose() }
            $output.Dispose()
        }
    }
    if ($failure) { throw $failure }
    return $rc
}
function Invoke-QueueGit {
    param([string]$Directory, [string[]]$Arguments, [ref]$ErrorText)
    if ($ErrorText) { $ErrorText.Value = '' }
    $info = [Diagnostics.ProcessStartInfo]::new('git')
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $info.WorkingDirectory = $Directory
    $info.RedirectStandardInput = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $info
    $lines = @()
    try {
        try { $started = $process.Start() } catch { $started = $false }
        if (-not $started) { $global:LASTEXITCODE = -1; return @() }
        $process.StandardInput.Close()
        $errRead = $process.StandardError.ReadToEndAsync()
        $text = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $stderr = $errRead.GetAwaiter().GetResult()
        if ($ErrorText) { $ErrorText.Value = $stderr }
        $global:LASTEXITCODE = $process.ExitCode
        if ($text) { $lines = @($text -split "\r?\n"); if ($lines[-1] -eq '') { $lines = @($lines | Select-Object -SkipLast 1) } }
    } finally {
        $process.Dispose()
    }
    return [string[]]$lines
}
function Save-PieceCommit {
    param([hashtable]$P)
    # Managed closing owns the commit after QC. Committing now hides the diff
    # from close-tick and could publish a rejected change in the next batch.
    if ($Q -and (Test-Path -LiteralPath (Join-Path $Q 'close.json') -PathType Leaf)) { return }
    if (-not $P.dir -or $P.run -or -not $P.files) { return }
    $inside = @(Invoke-QueueGit -Directory $P.dir -Arguments @('rev-parse', '--is-inside-work-tree'))
    # A folder outside Git is a normal case, not a failure: do not leak Git's exit code.
    if ($global:LASTEXITCODE -ne 0 -or $inside[0] -ne 'true') { $global:LASTEXITCODE = 0; return }
    $pieceFiles = @($P.files)
    $changed = @(Invoke-QueueGit -Directory $P.dir -Arguments (@('status', '--porcelain', '--') + $pieceFiles))
    if ($global:LASTEXITCODE -ne 0 -or -not $changed.Count) { return }
    $gitError = ''
    Invoke-QueueGit -Directory $P.dir -Arguments (@('add', '--') + $pieceFiles) -ErrorText ([ref]$gitError) | Out-Null
    if ($global:LASTEXITCODE -ne 0) {
        $firstError = @($gitError -split '\r\n|\n|\r' | Where-Object { $_ })[0]
        if (-not $firstError) { $firstError = 'git add failed' }
        $P.notes = @(if ($P.notes) { $P.notes }) + "commit on pass failed: $firstError"
        return
    }
    $subject = if ($P.commitSubject) { [string]$P.commitSubject } elseif ($P.title) { [string]$P.title } else { "$($P.id): worker change" }
    $subject = ($subject -split '\r\n|\n|\r')[0].Trim()
    $signingKey = @(Invoke-QueueGit -Directory $P.dir -Arguments @('config', '--get', 'user.signingkey'))
    $commitArgs = @('commit', '--only')
    if ($signingKey -and -not [string]::IsNullOrWhiteSpace($signingKey[0])) { $commitArgs += '-S' }
    $commitArgs += @('-m', $subject, '--') + $pieceFiles
    $gitError = ''
    Invoke-QueueGit -Directory $P.dir -Arguments $commitArgs -ErrorText ([ref]$gitError) | Out-Null
    if ($global:LASTEXITCODE -ne 0) {
        $firstError = @($gitError -split '\r\n|\n|\r' | Where-Object { $_ })[0]
        if (-not $firstError) { $firstError = 'git commit failed' }
        $P.notes = @(if ($P.notes) { $P.notes }) + "commit on pass failed: $firstError"
        return
    }
    $head = @(Invoke-QueueGit -Directory $P.dir -Arguments @('rev-parse', 'HEAD'))
    if ($global:LASTEXITCODE -ne 0 -or -not $head.Count) { throw 'git rev-parse HEAD failed after commit' }
    $P.commit = $head[0]
    $P.commitAt = [DateTime]::UtcNow.ToString('o')
}
function Invoke-Piece {
    param([hashtable]$P, [string]$Log, [hashtable]$Route, [string]$CheckLogDirectory)
    if ($P.run) {
        if (@($P.notes).Count) { throw "Custom command retry for '$($P.id)' must be converted to structured gate fields so reviewer feedback and session continuity are preserved." }
        return Invoke-QueueGateProcess -Arguments @('-NoProfile', '-NonInteractive', '-Command', $P.run) -Directory $P.dir -Log $Log
    }
    $step = if ($Route) { $Route } else { Get-Step $P }
    $brief = $P.briefFile
    if (@($P.notes).Count) {
        $brief = Join-Path $Q 'briefs' "$($P.id).$($P.attempts).md"
        (Get-RetryBriefText $P @($P.notes)[-1]) | Set-Content -Encoding utf8 $brief
    }
    $a = @('-NoProfile', '-NonInteractive', '-File', $Gate, '-Dir', $P.dir, '-Files', (@($P.files) -join ','), '-BriefFile', $brief)
    if ($P.itemId -and (Split-Path $Gate -Leaf) -eq "piece.ps1") { $a += "-ItemId", $P.itemId }
    if ($step.to) { $a += '-To', $step.to }
    if ($step.model) { $a += '-Model', $step.model }
    if ($P.effort) { $a += '-Effort', $P.effort }
    if ($P.check) { $a += '-Check', $P.check }
    if ($CheckLogDirectory) { $a += '-CheckLogDirectory', $CheckLogDirectory }
    if ($P.check -and -not $P.run -and $P.ContainsKey('checkTimeoutMin')) { $a += '-CheckTimeoutMin', $P.checkTimeoutMin }
    if ($P.doc -or -not $P.check) { $a += '-Doc' }
    if ($step.to -in @('cj','cf','oc')) {
        $resume = if ($step.ContainsKey('resumeSession')) { $step.resumeSession } else { Get-PieceResumeSession $P $step }
        if ($resume) { $a += '-Session', $resume }
    }
    return Invoke-QueueGateProcess -Arguments $a -Directory $P.dir -Log $Log
}
function Get-RetryBriefText {
    param([hashtable]$Piece, [string]$Note)
    $nl = [Environment]::NewLine
    (Get-Content -Raw -LiteralPath $Piece.briefFile).TrimEnd() + $nl + $nl + 'Reviewer note on the last attempt (fix this):' + $nl + $Note + $nl
}
function Get-FailureSignature {
    # What a failed attempt's log says, with the parts that differ between two runs of the same failure removed
    # (numbers, times, ids). The check's output is used when the log has one; otherwise the end of the log.
    param([string]$Log)
    if (-not $Log -or -not (Test-Path -LiteralPath $Log)) { return '' }
    $lines = @(Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' })
    if (-not $lines.Count) { return '' }
    $from = -1
    for ($i = $lines.Count - 1; $i -ge 0; $i--) { if ($lines[$i] -like '--- check:*') { $from = $i; break } }
    $part = if ($from -ge 0) { $lines[$from..($lines.Count - 1)] } else { $lines | Select-Object -Last 40 }
    $text = (@($part | Where-Object { $_ -notmatch '^(piece|remote-gate): ' }) -join "`n")
    $text = $text -replace '[0-9a-fA-F]{4,}(-[0-9a-fA-F]{4,})+', '#' -replace '[0-9a-fA-F]{12,}', '#' -replace '\d+', '#'
    if (-not $text.Trim()) { return '' }
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($text))
    [Convert]::ToHexString($hash).Substring(0, 16)
}
function Get-QuotaRefusal {
    # The worker refused for want of quota: its output (before the check's own output) says it hit a usage or
    # rate limit. Returns $null, or @{ resets = <UTC ISO time or $null> }. piece.ps1's preflight refuses before
    # a run (exit 2); this reads what a run printed, which is where a mid-run refusal shows.
    param([string]$Log)
    if (-not $Log -or -not (Test-Path -LiteralPath $Log)) { return $null }
    $lines = @(Get-Content -LiteralPath $Log -ErrorAction SilentlyContinue)
    $stop = [Array]::FindIndex([string[]]$lines, [Predicate[string]]{ param($l) $l -like '--- check:*' })
    if ($stop -ge 0) { $lines = @($lines | Select-Object -First $stop) }
    $text = $lines -join "`n"
    if ($text -notmatch "(?i)hit your (usage )?limit|usage limit|rate[ -]?limit|quota (exceeded|exhausted|reached)|too many requests|insufficient_quota") { return $null }
    $resets = $null
    if ($text -match '(?i)try again (?:at|after)\s+(\d{1,2}):(\d{2})\s*([ap]m)?') {
        $h = [int]$Matches[1]; $m = [int]$Matches[2]; $ap = "$($Matches[3])".ToLower()
        if ($ap -eq 'pm' -and $h -lt 12) { $h += 12 } elseif ($ap -eq 'am' -and $h -eq 12) { $h = 0 }
        if ($h -lt 24 -and $m -lt 60) {
            $at = (Get-Date).Date.AddHours($h).AddMinutes($m)
            if ($at -le (Get-Date)) { $at = $at.AddDays(1) }
            $resets = $at.ToUniversalTime().ToString('o')
        }
    }
    @{ resets = $resets }
}
function Complete-Piece {
    # Decide where a finished attempt goes. Returns the new state.
    param([hashtable]$P, [int]$Rc, [string]$Log, [string]$SlotName, [hashtable]$Route)
    $step = if ($Route) { $Route } else { Get-Step $P }
    $P.attempts++
    $P.history += @{ at = [DateTime]::UtcNow.ToString('o'); slot = $SlotName; rc = $Rc; to = $step.to; model = $step.model; log = $Log }
    $lastSub = @($P.substitutions)[-1]
    if ($lastSub -and $lastSub.to -eq $step.to) { $P.history[-1].substitutedFrom = $lastSub.from; $P.history[-1].substitutionReason = $lastSub.reason }
    $moreSteps = $P.escalate -and $P.step -lt @($P.escalate).Count
    $heldNote = ''
    $state = switch ($Rc) {
        # Enforced: every passed piece waits in "done" for the QC worker. Only planner pieces (no code) may skip it.
        0 { if ($P.autoAccept -and $P.onPass -and $P.id -match '^PLAN(?:[-_.]|$)') { 'accepted' } else { 'done' } }
        2 { if ($moreSteps) { $P.step++; $P.stepFails = 0; $P.attempts--; 'pending' } else { 'held' } }
        3 { 'failed' }
        4 {
            $P.attempts--
            $P.workerErrors = [int]$P.workerErrors + 1
            if ($P.workerErrors -ge 5) { 'held' } else { 'pending' }
        }
        default {
            # The same failure twice stops the piece: a third run, or a dearer model, would only repeat it.
            $signature = Get-FailureSignature $Log
            if ($signature -and $signature -eq [string]$P.lastFailure) {
                $heldNote = 'same failure twice: the lead finds the cause before this piece runs again'
                $P.notes = @(if ($P.notes) { $P.notes }) + $heldNote
                'held'
            } else {
                $P.lastFailure = $signature
                $P.stepFails = [int]$P.stepFails + 1
                if ($P.stepFails -ge 2 -and $moreSteps) { $P.step++; $P.stepFails = 0 }
                if ($P.attempts -lt $P.maxAttempts) { 'pending' } else { 'failed' }
            }
        }
    }
    if ($Rc -eq 0) {
        try { Save-PieceCommit $P }
        catch { $P.notes = @(if ($P.notes) { $P.notes }) + "commit on pass failed: $($_.Exception.Message)" }
    }
    Save-Piece running $P
    $null = Move-Piece $P.id running $state
    $name = @{ done = 'passed'; accepted = 'accepted'; pending = 'requeued'; failed = 'failed'; held = 'held' }[$state]
    $event = @{ event = $name; id = $P.id; slot = $SlotName; rc = $Rc; attempt = $P.attempts; to = $step.to; model = $step.model; log = $Log; auto = ($state -eq 'accepted') }
    if ($name -eq 'passed' -and $P.commit) { $event.commit = $P.commit }
    if ($heldNote) { $event.note = $heldNote }
    Write-QueueEvent $event
    if ($state -in 'done', 'accepted') {
        try {
            & (Join-Path $PSScriptRoot 'stage-hook.ps1') -Settings (Join-Path $Q 'close.json') -QueueName (Split-Path -Leaf $Q) -PieceId $P.id -ItemId ([string]$P.itemId) -Stage 'production'
        } catch { }
    }
    $state
}
function Quote-PowerShellLiteral {
    param([AllowEmptyString()][string]$Value)
    "'" + $Value.Replace("'", "''") + "'"
}
function Set-SlotState {
    param([string]$SlotName, [string]$State, [string]$PieceId)
    if (-not $script:SlotProcessStartedUtc) {
        $script:SlotProcessStartedUtc = (Get-Process -Id $PID -ErrorAction Stop).StartTime.ToUniversalTime().ToString('o')
    }
    if (-not $script:SlotLaunchToken) {
        $script:SlotLaunchToken = [guid]::NewGuid().ToString()
    }
    $stopCommand = "& $(Quote-PowerShellLiteral $script:QueueScriptPath) stop -Queue $(Quote-PowerShellLiteral $Q) -Slot $(Quote-PowerShellLiteral $SlotName)"
    $slotText = @{ purpose = "queue worker"; owner = $Q; stopCommand = $stopCommand; slot = $SlotName; pid = $PID; host = [Environment]::MachineName; state = $State; piece = $PieceId; tags = @($Tags | Where-Object { $_ }); since = [DateTime]::UtcNow.ToString('o'); processStartedUtc = $script:SlotProcessStartedUtc; launchToken = $script:SlotLaunchToken } | ConvertTo-Json
    if (!(Write-SlotFile (Join-Path $Q 'slots' "$SlotName.json") $slotText)) {
        throw "Could not persist slot receipt for $SlotName"
    }
}

function Open-SlotLease([string]$Name) {
    if (!$Name -or $Name -match '[\\/:*?"<>|]' -or $Name -in '.', '..') { throw 'Invalid slot name' }
    try {
        return [IO.File]::Open((Join-Path $Q 'slots' "$Name.lease"), 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] { return $null }
}
function Find-OrphanedPieces {
    # Age only controls when we report an unowned record. It never proves exit.
    param([switch]$ReportOnly)
    $owned = @(Get-ChildItem (Join-Path $Q 'slots') -Filter *.json -ErrorAction Ignore | ForEach-Object {
        try { $s = Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json } catch { return }
        if ($s.state -eq 'running' -and $s.piece) { [string]$s.piece }
    })
    $found = @()
    foreach ($f in @(Get-ChildItem (Join-Path $Q 'running') -Filter *.json -ErrorAction Ignore)) {
        $id = $f.BaseName
        if ($id -in $owned) { continue }
        $p = try { Get-Piece running $id } catch { continue }
        $touched = $f.LastWriteTimeUtc
        $lockFile = if ($p.lock) { Join-Path $Q 'locks' "$($p.lock).lock" }
        if ($lockFile -and (Test-Path $lockFile) -and (Get-Item $lockFile).LastWriteTimeUtc -gt $touched) { $touched = (Get-Item $lockFile).LastWriteTimeUtc }
        $log = Get-ChildItem (Join-Path $Q 'logs') -Filter "$id.*.log" -ErrorAction Ignore | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
        if ($log -and $log.LastWriteTimeUtc -gt $touched) { $touched = $log.LastWriteTimeUtc }
        if (([DateTime]::UtcNow - $touched).TotalSeconds -lt $OrphanGraceSeconds) { continue }
        $found += $id
    }
    $found
}

function Get-HarnessShare {
    # Percent of the last day's finished pieces, over every queue, from the harness's own queues.
    $own = Join-Path $env:LOCALAPPDATA 'AIAgents\routing.json'
    if (-not (Test-Path -LiteralPath $own)) { return $null }
    $names = @((Get-Content -Raw -LiteralPath $own | ConvertFrom-Json).harnessQueues | Where-Object { $_ })
    if (-not $names.Count) { return $null }
    $since = [DateTime]::UtcNow.AddHours(-24); $all = 0; $harness = 0
    foreach ($d in Get-ChildItem (Join-Path $env:LOCALAPPDATA 'AIAgents\queues') -Directory -ErrorAction Ignore) {
        $f = Join-Path $d.FullName 'events.jsonl'
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $n = @(Get-Content -LiteralPath $f -Tail 4000 | Where-Object { $_ -match '"event":\s*"(passed|failed|held)"' } |
            ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } |
            Where-Object { $_.ts -and ([DateTime]$_.ts).ToUniversalTime() -ge $since }).Count
        $all += $n; if ($d.Name -in $names) { $harness += $n }
    }
    if ($all -lt 10) { return $null }
    [math]::Round(100.0 * $harness / $all, 1)
}

function Get-Signal {
    # What needs a decision in queue $Q right now. Puts a dead slot's piece back; reports a failure once.
    $now = [DateTime]::UtcNow
    $slots = @(Get-ChildItem (Join-Path $Q 'slots') -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json })
    $dead = @(); $live = @(); $stalled = @()
    $uncertain = @(Find-OrphanedPieces -ReportOnly)
    foreach ($s in $slots) {
        if ($s.state -eq 'stopped') { continue }
        $proc = if ($s.host -eq [Environment]::MachineName) { Get-Process -Id $s.pid -ErrorAction Ignore } else { $true }
        if ($proc -and $proc -ne $true -and $s.processStartedUtc) {
            if ($proc.StartTime.ToUniversalTime().Ticks -ne ([datetime]$s.processStartedUtc).ToUniversalTime().Ticks) { $proc = $null }
        }
        if ($proc -and ($proc -eq $true -or $proc.ProcessName -match '^(pwsh|powershell)$')) { $live += $s; continue }
        $lease = Open-SlotLease $s.slot
        if (!$lease) { continue }
        try {
            $slotPath = Join-Path $Q 'slots' "$($s.slot).json"
            $current = Get-Content -Raw -LiteralPath $slotPath | ConvertFrom-Json
            if (!$s.processStartedUtc -or !$s.launchToken -or $s.pid -le 0 -or
                $current.processStartedUtc -ne $s.processStartedUtc -or
                $current.launchToken -ne $s.launchToken -or $current.piece -ne $s.piece -or
                $current.pid -ne $s.pid -or $current.host -ne $s.host -or
                $current.slot -ne $s.slot -or $current.state -ne $s.state) {
                if ($s.piece) { $uncertain += $s.piece }
                Write-QueueEvent @{ event = 'ownership-uncertain'; slot = $s.slot }
                continue
            }
            if ($s.piece -and (Test-Path -LiteralPath (Join-Path $Q 'running' "$($s.piece).json"))) {
                $p = Get-Piece running $s.piece
                $owner = $p.claimOwner
                if (!$owner -or $s.state -ne 'running' -or $p.id -ne $s.piece -or
                    $owner.slot -ne $s.slot -or $owner.host -ne $s.host -or
                    $owner.pid -ne $s.pid -or $owner.processStartedUtc -ne $s.processStartedUtc -or
                    $owner.launchToken -ne $s.launchToken) {
                    $uncertain += $s.piece
                    Write-QueueEvent @{ event = 'ownership-uncertain'; slot = $s.slot; id = $s.piece }
                    continue
                }
                if (!(Move-Piece $s.piece running pending)) { continue }
                if ($p.lock) { Remove-Item -LiteralPath (Join-Path $Q 'locks' "$($p.lock).lock") -ErrorAction Ignore }
                Write-QueueEvent @{ event = 'recovered'; id = $s.piece; slot = $s.slot }
            }
            $dead += $s.slot
            $s.state = 'stopped'
            if (!(Write-SlotFile $slotPath ($s | ConvertTo-Json))) { throw 'Could not record stopped slot' }
            Write-QueueEvent @{ event = 'slot-dead'; slot = $s.slot; pid = $s.pid }
        } finally { $lease.Dispose() }
    }
    foreach ($s in $live | Where-Object state -eq 'running') {
        $log = Get-ChildItem (Join-Path $Q 'logs') -Filter "$($s.piece).*.log" | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
        $moved = if ($log) { $log.LastWriteTimeUtc } else { ([DateTime]$s.since).ToUniversalTime() }
        if (($now - $moved).TotalMinutes -ge $StallMinutes) { $stalled += "$($s.slot):$($s.piece)" }
    }
    $tags = @($live | ForEach-Object { $_.tags } | Where-Object { $_ } | Select-Object -Unique)
    $pending = @(Get-Pieces pending)
    $lined = @($pending | Where-Object { -not $_.tag -or $_.tag -in $tags })
    $ready = @($lined | Where-Object { -not (Test-Eligible $_ $tags) })
    $done = @(Get-Pieces done)
    $oldest = $done | ForEach-Object { ([DateTime]@($_.history)[-1].at).ToUniversalTime() } | Sort-Object | Select-Object -First 1
    $seenFile = Join-Path $Q 'watch.seen'
    $seen = @(if (Test-Path $seenFile) { Get-Content $seenFile })
    $fresh = @{}
    foreach ($st in 'failed', 'held') {
        $fresh[$st] = @(Get-ChildItem (Join-Path $Q $st) -Filter *.json | ForEach-Object {
            $p = Get-Content -Raw $_.FullName | ConvertFrom-Json
            if (-not $p.removed) { $_.BaseName }
        } | Where-Object { "$st/$_" -notin $seen })
        foreach ($i in $fresh[$st]) { Add-Content $seenFile "$st/$i" }
    }
    $r = @()
    if ($lined.Count -lt $LowWater) { $r += 'low' }
    if (-not $ready.Count -and @($live | Where-Object state -eq 'idle').Count) { $r += 'starved' }
    if ($ready.Count -and -not $live.Count) { $r += 'noslot' }
    if ($done.Count -ge $ReviewBatch -or ($oldest -and ($now - $oldest).TotalMinutes -ge $ReviewAgeMinutes)) { $r += 'review' }
    if ($fresh.failed.Count) { $r += 'failed' }
    if ($fresh.held.Count) { $r += 'held' }
    if ($dead.Count) { $r += 'dead' }
    if ($uncertain.Count) { $r += 'ownership-uncertain' }
    if ($stalled.Count) { $r += 'stalled' }
    $share = Get-HarnessShare
    $shareMark = "harness/$($now.ToString('yyyy-MM-dd'))"
    if ($null -ne $share -and $share -gt 10 -and 'harness' -notin $Ignore -and $shareMark -notin $seen) { $r += 'harness'; Add-Content $seenFile $shareMark }
    [ordered]@{
        queue = $Q; reasons = @($r | Where-Object { $_ -notin $Ignore }); lined = $lined.Count; ready = $ready.Count
        unbriefed = $pending.Count - $lined.Count; running = @(Get-ChildItem (Join-Path $Q 'running') -Filter *.json).Count
        review = $done.Count; slots = @($live | ForEach-Object { "$($_.slot):$($_.state)" }); failed = $fresh.failed; held = $fresh.held
        uncertain = $uncertain; dead = $dead; stalled = $stalled; harnessShare = $share
    }
}

switch ($Command) {
    'add' {
        $p = @{ id = $Id; itemId = $ItemId; priority = $Priority; maxAttempts = $MaxAttempts }
        foreach ($k in 'To', 'Model', 'Effort', 'Dir', 'Check', 'BriefFile', 'Run', 'Tag', 'Lock', 'OnPass') {
            $v = Get-Variable $k -ValueOnly; if ($v) { $p[$k.Substring(0, 1).ToLower() + $k.Substring(1)] = $v }
        }
        if ($CheckTimeoutMin -gt 0) { $p.checkTimeoutMin = $CheckTimeoutMin }
        if ($AutoAccept) { $p.autoAccept = $true }
        foreach ($k in 'Files', 'After', 'Escalate') { $v = Get-Variable $k -ValueOnly; if ($v) { $p[$k.ToLower()] = @($v | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) } }
        if ($AfterAccepted) { $p.afterAccepted = @($AfterAccepted | ForEach-Object { $_ -split ',' }) }
        Add-Piece $p; "added $Id"
    }
    'import' {
        $n = 0
        foreach ($line in Get-Content $From) {
            if (-not $line.Trim()) { continue }
            $src = $line | ConvertFrom-Json -AsHashtable; $p = @{}
            foreach ($k in $src.Keys) { $p[$k.Substring(0, 1).ToLower() + $k.Substring(1)] = $src[$k] }
            Add-Piece $p; $n++
        }
        "imported $n"
    }
    'work' {
        if (-not $Slot) { throw '-Slot is required' }
        if ($Machine) {
            # Every piece of this slot is produced on that machine; the folder, the check and the queue stay here.
            $env:AIAGENTS_REMOTE_MACHINE = $Machine
            if (-not $PSBoundParameters.ContainsKey('Gate')) { $Gate = Join-Path $PSScriptRoot 'remote-gate.ps1' }
        }
        . (Join-Path $PSScriptRoot 'session-lease.ps1')
        $sessionDeferredUntil = @{}
        $script:runtimeOut = @{}
        $script:SlotCancelled = $false
        $policy = Join-Path $env:LOCALAPPDATA 'AIAgents/worker-policy.json'
        if (Test-Path -LiteralPath $policy) {
            $script:AllowedWorkers = @((Get-Content -Raw -LiteralPath $policy | ConvertFrom-Json).allowed)
            if (!$script:AllowedWorkers.Count) { throw 'Empty worker policy' }
        }
        $stopFile = Join-Path $Q 'slots' "$Slot.stop"
        $slotLease = Open-SlotLease $Slot
        if (!$slotLease) { throw "Slot $Slot already reserved or unavailable" }
        $registered = $false
        try {
            $slotRecord = Join-Path $Q 'slots' "$Slot.json"
            if (Test-Path -LiteralPath $slotRecord) {
                $prior = Get-Content -Raw -LiteralPath $slotRecord | ConvertFrom-Json
                if ($prior.state -ne 'stopped') { throw "Run watch before reusing unresolved slot $Slot" }
            }
            Remove-Item $stopFile -ErrorAction Ignore
            Set-SlotState $Slot 'idle' $null
            $registered = $true
            $workerErrorsInRow = 0; $quotaAnnounced = $false
            Write-QueueEvent @{ event = 'slot-start'; slot = $Slot; pid = $PID }
            $outStamp = (Get-WorkersOut) -join ','
            while (-not (Test-Path $stopFile)) {
                $claimed = $null; $allOut = $null
                $nowOut = (Get-WorkersOut) -join ','
                if ($nowOut -ne $outStamp) { $outStamp = $nowOut; $sessionDeferredUntil = @{}; $quotaAnnounced = $false }
                foreach ($p in Get-Pieces pending | Sort-Object { $_.priority }, { $_.seq }) {
                    if ($sessionDeferredUntil.ContainsKey($p.id)) {
                        if ([DateTime]::UtcNow -lt $sessionDeferredUntil[$p.id]) { continue }
                        $sessionDeferredUntil.Remove($p.id)
                    }
                    if (Test-Eligible $p $Tags) { continue }
                    if ($p.lock) {
                        try { [IO.File]::Open((Join-Path $Q 'locks' "$($p.lock).lock"), 'CreateNew').Dispose() } catch { continue }
                    }
                    if (Move-Piece $p.id pending running) { $claimed = Get-Piece running $p.id; break }
                    if ($p.lock) { Remove-Item (Join-Path $Q 'locks' "$($p.lock).lock") -ErrorAction Ignore }
                }
                if (-not $claimed) {
                    Set-SlotState $Slot 'idle' $null
                    if (-not $Wait) { break }
                    Start-Sleep -Seconds $PollSeconds; continue
                }
                $claimed.claimOwner = @{
                    slot = $Slot; host = [Environment]::MachineName; pid = $PID
                    processStartedUtc = $script:SlotProcessStartedUtc; launchToken = $script:SlotLaunchToken
                }
                Save-Piece running $claimed
                Set-SlotState $Slot 'running' $claimed.id
                $attemptLogs = New-AttemptLogPaths $claimed.id
                $log = $attemptLogs.log
                $productionLog = $attemptLogs.productionLog
                $checkLogDirectory = $null
                if ($claimed.check -and -not $claimed.run -and (Split-Path $Gate -Leaf) -eq 'piece.ps1') {
                    $checkLogDirectory = "$productionLog.checks"
                }
                $attemptStart = [DateTime]::UtcNow
                try {
                    $step = Get-Step $claimed
                    # Fall through: a worker that is out of quota hands the piece to the next worker in its chain.
                    $view = [hashtable]$claimed.Clone(); $view.to = $step.to; $view.model = $step.model
                    $pick = Resolve-PieceWorker -Piece $view -Out (Get-SlotOut) -Tried @($claimed.fallbackTried) -QueueChain (Get-QueueFallbackChain)
                    if ($pick.action -eq 'substitute') {
                        $step.to = $pick.to; $step.model = $pick.model; if ($pick.effort) { $step.effort = $pick.effort }
                        Set-PieceSubstitution $claimed $pick $Slot
                        Save-Piece running $claimed
                    } elseif ($pick.action -eq 'wait') { $allOut = $pick }
                    if (!$claimed.run -and $script:AllowedWorkers -and $step.to -notin $script:AllowedWorkers) {
                        throw "worker $($step.to) is disabled by worker policy"
                    }
                    # Resolve continuation before recording an attempt or starting the gate.
                    if (-not $claimed.run -and $step.to -in @('cj','cf','oc')) {
                        $step.resumeSession = Get-PieceResumeSession $claimed $step
                    }
                }
                catch {
                    $routeError = "routing error for piece '$($claimed.id)': $($_.Exception.Message)"
                    $routeError | Set-Content -Encoding utf8 $log
                    $claimed.routingError = $routeError
                    Save-Piece running $claimed
                    $null = Move-Piece $claimed.id running held
                    Write-QueueEvent @{ event = 'held'; id = $claimed.id; slot = $Slot; error = $routeError; log = $log }
                    if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                    continue
                }
                if ($allOut) {
                    # The whole chain is out: back to pending untouched, try other pieces, one event per wait.
                    $null = Move-Piece $claimed.id running pending
                    if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                    $sessionDeferredUntil[$claimed.id] = [DateTime]::UtcNow.AddSeconds($PollSeconds)
                    if (-not $quotaAnnounced) {
                        $quotaAnnounced = $true
                        Write-QueueEvent @{ event = 'quota'; slot = $Slot; id = $claimed.id; to = $allOut.to; reason = $allOut.reason }
                    }
                    Set-SlotState $Slot 'idle' $null
                    if (-not $Wait) { break }
                    continue
                }
                . (Join-Path $PSScriptRoot 'repository-lease.ps1')
                $sessionClaim = $null
                try {
                    $repositoryClaim = Invoke-QueueRepositoryClaim -Piece $claimed -Slot $Slot -Producer {
                        param([hashtable]$claimed)
                        $sessionClaim = Invoke-QueueSessionClaim -Piece $claimed -Slot $Slot -Account $step.to -SessionId $step.resumeSession -Producer {
                            param([hashtable]$producerPiece)
                            Write-QueueEvent @{ event = 'started'; id = $producerPiece.id; slot = $Slot; to = $step.to; model = $step.model }
                            Invoke-Piece $producerPiece $log $step $checkLogDirectory
                        }
                        $rc = $sessionClaim.exitCode
                        if ($sessionClaim.status -eq 'invoked' -and $rc -eq 0 -and $claimed.onPass) {
                            Push-Location $claimed.dir; try {
                            $onPassLease = $null
                            $onPassLeasePath = $null
                            if ($Machine -and (Split-Path $Gate -Leaf) -eq 'remote-gate.ps1') {
                                $onPassLeasePath = Get-RepositoryLeasePath -Directory $claimed.dir
                                for ($try = 0; $onPassLeasePath -and -not $onPassLease -and $try -lt 360; $try++) {
                                    $onPassLease = Enter-RepositoryLease -Path $onPassLeasePath
                                    if (-not $onPassLease) { Start-Sleep -Seconds 5 }
                                }
                            }
                            if ($onPassLeasePath -and -not $onPassLease) {
                                [IO.File]::AppendAllText($log, "OnPass follow-up not run: the folder stayed in use by another slot for 30 minutes`r`n", [Text.UTF8Encoding]::new($false))
                                $rc = 1
                            } else { try {
                                $onPassArgs = @('-NoProfile', '-NonInteractive', '-Command', $claimed.onPass)
                                $onPassRc = Invoke-QueueGateProcess -Executable (Get-Command pwsh -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source -Arguments $onPassArgs -Directory $claimed.dir -Log $log -Append
                                if ($onPassRc -ne 0) {
                                    [IO.File]::AppendAllText($log, "OnPass follow-up exited with code $onPassRc`r`n", [Text.UTF8Encoding]::new($false))
                                    $rc = 1
                                }
                            } finally { if ($onPassLease) { Exit-RepositoryLease -Lease $onPassLease } } }
                            } finally { Pop-Location }
                        }
                        $sessionClaim.exitCode = $rc
                        return $sessionClaim
                    }
                    $sessionClaim = $repositoryClaim
                    $rc = $sessionClaim.exitCode
                } catch { $_ | Out-String | Add-Content $log; $rc = 4 }
                if ($sessionClaim -and $sessionClaim.status -eq 'busy') {
                    # Rename the untouched durable record back: deferral is
                    # not an attempt and cannot rewrite continuation evidence.
                    # Keep this outside producer error handling so a failed
                    # deferral cannot fall through into completion history.
                    try {
                        if (-not (Move-Piece $claimed.id running pending)) {
                            throw "Could not defer session-busy piece '$($claimed.id)' back to pending."
                        }
                        $sessionDeferredUntil[$claimed.id] = [DateTime]::UtcNow.AddSeconds($PollSeconds)
                    } finally {
                        if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                    }
                    $busyReason = if ($sessionClaim.reason) { $sessionClaim.reason } else { 'session-busy' }
                    Write-QueueEvent @{ event = 'deferred'; reason = $busyReason; id = $claimed.id; slot = $sessionClaim.slot; to = $step.to; session = $step.resumeSession }
                    continue
                }
                # Freeze all attempt/check output before completion history is written. QC output
                # continues in the orchestration log below and cannot change review evidence.
                $source = [IO.File]::OpenRead($log)
                try {
                    $destination = [IO.File]::Open($productionLog, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::Read)
                    try { $destination.SetLength(0); $source.CopyTo($destination) } finally { $destination.Dispose() }
                } finally { $source.Dispose() }
                if ($script:SlotCancelled) {
                    $cancelled = @{
                        at = [datetime]::UtcNow.ToString('o'); slot = $Slot; failure = 'cancelled'
                        log = $productionLog; gateExitCode = $script:SlotCancelExitCode
                    }
                    if ($checkLogDirectory) {
                        $cancelled.checkLogDirectory = $checkLogDirectory
                        try {
                            $cancelled.checkArtifacts = @(
                                if ([IO.Directory]::Exists($checkLogDirectory)) {
                                    Get-ChildItem -LiteralPath $checkLogDirectory -File |
                                        Sort-Object Name | ForEach-Object FullName
                                }
                            )
                        } catch {
                            $cancelled.checkArtifactError = $_.Exception.Message
                        }
                    }
                    $claimed.history = @($claimed.history | Where-Object { $_ }) + @($cancelled)
                    Save-Piece running $claimed
                    if (Move-Piece $claimed.id running held) {
                        if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                        Write-QueueEvent @{ event = 'cancelled'; slot = $Slot; id = $claimed.id; log = $productionLog }
                    }
                    break
                }
                $quota = if ($rc -ne 0) { Get-QuotaRefusal $productionLog }
                # A quick no-change from a worker listed as out (zero tokens, quota at 100%) is a quota-out, not a failed attempt.
                if (-not $quota -and $rc -eq 1 -and ([DateTime]::UtcNow - $attemptStart).TotalSeconds -lt 60 -and $step.to -in @(Get-WorkersOut) -and (Get-Content -LiteralPath $productionLog -Raw -ErrorAction Ignore) -match 'result=no-change') { $quota = @{ resets = $null } }
                if ($quota) {
                    # Another worker in the chain may still have quota: mark this one tried and go on at once.
                    $triedKey = if ($step.model -match '(-free|-contributor)$') { "$($step.to):$($step.model)" } else { $step.to }
                    $tried = @(@($claimed.fallbackTried) + $triedKey | Where-Object { $_ } | Select-Object -Unique)
                    # Remember it: later pieces skip this worker without trying it again until its reset or 30 minutes.
                    $outUntil = [DateTime]::UtcNow.AddMinutes(30)
                    if ($quota.resets) { try { $outUntil = [DateTime]::Parse($quota.resets).ToUniversalTime().AddSeconds(30) } catch { } }
                    $script:runtimeOut[$triedKey] = $outUntil
                    $view = [hashtable]$claimed.Clone(); $view.to = $step.to; $view.model = $step.model
                    $next = Resolve-PieceWorker -Piece $view -Out (Get-SlotOut) -Tried $tried -QueueChain (Get-QueueFallbackChain)
                    if ($next.action -eq 'substitute') {
                        $claimed.fallbackTried = $tried
                        Save-Piece running $claimed
                        $null = Move-Piece $claimed.id running pending
                        if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                        Set-SlotState $Slot 'idle' $null
                        continue
                    }
                    # Not an attempt: the piece goes back to pending exactly as it was claimed. One event per wait.
                    if ($claimed.fallbackTried) { $claimed.fallbackTried = @(); Save-Piece running $claimed }
                    $null = Move-Piece $claimed.id running pending
                    if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                    if (-not $quotaAnnounced) {
                        $quotaAnnounced = $true
                        $qe = @{ event = 'quota'; slot = $Slot; id = $claimed.id; to = $step.to; model = $step.model; log = $productionLog }
                        if ($quota.resets) { $qe.resets = $quota.resets }
                        Write-QueueEvent $qe
                    }
                    Set-SlotState $Slot 'idle' $null
                    if (-not $Wait) { break }
                    $until = [DateTime]::UtcNow.AddSeconds($QuotaWaitSeconds)
                    if ($quota.resets) { $until = [DateTime]::Parse($quota.resets).ToUniversalTime().AddSeconds(30) }
                    while ([DateTime]::UtcNow -lt $until -and -not (Test-Path $stopFile) -and ((Get-WorkersOut) -join ',') -eq $outStamp) {
                        Start-Sleep -Seconds ([Math]::Max(1, [Math]::Min($PollSeconds, [int][Math]::Ceiling(($until - [DateTime]::UtcNow).TotalSeconds))))
                    }
                    continue
                }
                $quotaAnnounced = $false
                $null = Complete-Piece $claimed $rc $productionLog $Slot $step
                if ($rc -eq 4) { $workerErrorsInRow++ } else { $workerErrorsInRow = 0 }
                # Enforced: the slot hands a passed piece to the QC worker at once; QC accepts or rejects it.
                if ($rc -eq 0 -and (Test-Path -LiteralPath (Join-Path $Q 'done' "$($claimed.id).json"))) {
                    $qcArgs = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $PSScriptRoot 'qc-tick.ps1'), '-Queue', $Q, '-Id', $claimed.id, '-Max', '1')
                    try {
                        $qcRc = Invoke-QueueGateProcess -Executable (Get-Command pwsh -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source -Arguments $qcArgs -Directory $Q -Log $log -Append
                        if ($qcRc -ne 0) { [IO.File]::AppendAllText($log, "qc error: qc-tick exited with code $qcRc`r`n", [Text.UTF8Encoding]::new($false)) }
                    } catch {
                        [IO.File]::AppendAllText($log, "qc error: $($_.Exception.Message)`r`n", [Text.UTF8Encoding]::new($false))
                    }
                }
                if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
                if ($workerErrorsInRow -ge 3) {
                    Write-QueueEvent @{ event = 'slot-paused'; slot = $Slot; errors = 3; seconds = $WorkerErrorPauseSeconds }
                    $workerErrorsInRow = 0
                    if (-not $Wait) { break }
                    $remainingPause = $WorkerErrorPauseSeconds
                    while ($remainingPause -gt 0 -and -not (Test-Path $stopFile)) {
                        $pauseStep = [Math]::Min($PollSeconds, $remainingPause)
                        Start-Sleep -Seconds $pauseStep
                        $remainingPause -= $pauseStep
                    }
                }
            }
        } finally {
            try {
                if ($registered) {
                    # Keep the last running receipt if an exception left work behind.
                    if (!$claimed -or !(Test-Path -LiteralPath (Join-Path $Q 'running' "$($claimed.id).json"))) {
                        Set-SlotState $Slot 'stopped' $null
                    }
                    Remove-Item $stopFile -ErrorAction Ignore
                    Write-QueueEvent @{ event = 'slot-stop'; slot = $Slot; pid = $PID }
                }
            } finally { $slotLease.Dispose() }
        }
    }
    'status' {
        function Get-HeldPushes {
            $closing = Join-Path $Q 'closing'; if (-not (Test-Path $closing)) { return }
            $settings = Join-Path $Q 'close.json'; $config = if (Test-Path $settings) { Get-Content -Raw $settings | ConvertFrom-Json -AsHashtable } else { @{} }
            $repo = if ($config.repo) { [string]$config.repo } else { Split-Path $Q -Leaf }
            $causes = @(); $excluded = @((Get-Content (Join-Path $closing 'exclude.txt') -ErrorAction Ignore) | Where-Object { $_.Trim() })
            foreach ($f in $excluded) { $causes += "  held push excluded: $($f.Trim())" }
            $stuck = @(Get-ChildItem (Join-Path $closing 'stuck') -File -Filter '*.json' -ErrorAction Ignore)
            foreach ($f in $stuck) { $causes += "  held push stuck: $($f.Name)" }
            $hours = if ($config.failedOwnsHours) { [double]$config.failedOwnsHours } else { 24 }
            $since = [DateTime]::UtcNow.AddHours(-$hours); $failed = @()
            foreach ($f in Get-ChildItem (Join-Path $Q 'failed') -Filter '*.json' -ErrorAction Ignore) {
                if ($f.LastWriteTimeUtc -le $since) { continue }; try { $r = Get-Content -Raw $f.FullName | ConvertFrom-Json } catch { continue }
                if ($r.removed -eq $true) { continue }; $files = @($r.files | Where-Object { $_ }); if ($files.Count) { $failed += "  held push blocked-by-failed: $($r.id) files=$($files -join ',')" }
            }
            $held = @{}; foreach ($line in Get-Content (Join-Path $closing 'events.log') -ErrorAction Ignore) {
                if ($line -match '^(\S+) held piece (.+?): its check fails now(?:; files kept out of the commit: (.*))?') { $at = [DateTimeOffset]::MinValue; if ([DateTimeOffset]::TryParse($Matches[1], [ref]$at) -and $at.UtcDateTime -gt $since) { $held[$Matches[2]] = [string]$Matches[3] } }
            }
            # A hold ends when its files are no longer uncommitted (pushed by a later close or discarded).
            foreach ($id in @($held.Keys)) {
                $kept = @($held[$id] -split ',\s*' | Where-Object { $_ }); if (-not $kept.Count -or -not (Test-Path -LiteralPath $repo)) { continue }
                if (-not @(Invoke-QueueGit -Directory $repo -Arguments (@('status', '--porcelain', '--') + @($kept))).Count) { $held.Remove($id) }
            }
            foreach ($id in $held.Keys) { $causes += "  held push held-check: $id" }; $causes += $failed
            $extra = @((Get-Content (Join-Path $closing 'extra-branches.txt') -ErrorAction Ignore) | Where-Object { $_.Trim() })
            if ($extra.Count) { "EXTRA BRANCHES ${repo}: $($extra.Count) ($((@($extra | Select-Object -First 5) -join ', '))$(if ($extra.Count -gt 5) { ', ...' }))" }
            if ($causes.Count) { "HELD PUSHES ${repo}: excluded=$($excluded.Count) stuck=$($stuck.Count) blocked-by-failed=$($failed.Count) held-check=$($held.Count)"; $causes | Select-Object -First 10 }
        }
        $counts = foreach ($s in $States) { "$s=$(@(Get-ChildItem (Join-Path $Q $s) -Filter *.json).Count)" }
        $counts -join '  '
        $slots = Get-ChildItem (Join-Path $Q 'slots') -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json }
        foreach ($s in $slots) {
            $alive = [bool](Get-Process -Id $s.pid -ErrorAction Ignore)
            $state = if ($s.state -ne 'stopped' -and $s.host -eq [Environment]::MachineName -and -not $alive) { 'DEAD (process gone)' } else { $s.state }
            if ($state -eq 'running') {
                $log = Get-ChildItem (Join-Path $Q 'logs') -Filter "$($s.piece).*.log" | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
                $moved = if ($log) { $log.LastWriteTimeUtc } else { ([DateTime]$s.since).ToUniversalTime() }
                if (([DateTime]::UtcNow - $moved).TotalMinutes -ge $StallMinutes) { $state = 'RUNNING (STALLED: log idle)' }
            }
            "slot $($s.slot): $state $($s.piece) since $($s.since) pid $($s.pid) on $($s.host)"
        }
        foreach ($o in @(Find-OrphanedPieces -ReportOnly)) { "orphaned: $o" }
        Get-HeldPushes
        if ($Full) { 'LEFTOVERS'; @(& pwsh -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'leftovers.ps1') -All 2>$null) | ForEach-Object { "  $_" } }
        $pending = @(Get-Pieces pending | Sort-Object { $_.priority }, { $_.seq })
        $slotTags = $Tags
        foreach ($p in $pending | Select-Object -First 15) {
            $why = Test-Eligible $p $(if ($p.tag) { @($p.tag) } else { $slotTags })
            "  next: $($p.id)$(if ($p.tag) { " [$($p.tag)]" })$(if ($why) { " waits: $why" })"
        }
        $idle = @($slots | Where-Object state -eq 'idle')
        $ready = @($pending | Where-Object { -not (Test-Eligible $_ $(if ($_.tag) { @($_.tag) } else { $slotTags })) })
        if (-not $pending.Count) { 'QUEUE EMPTY: line up more pieces' }
        elseif (-not $ready.Count) { 'NOTHING READY: every pending piece waits on a lock or an earlier piece' }
        elseif ($idle.Count) { "IDLE SLOT with $($ready.Count) ready piece(s): check tags" }
    }
    'events' {
        if (-not (Test-Path $EventFile)) { return }
        if ($Follow) { Get-Content $EventFile -Tail $Tail -Wait } else { Get-Content $EventFile -Tail $Tail }
    }
    'review' { Get-Pieces done | Sort-Object { $_.seq } | ForEach-Object { "$($_.id)  attempts=$($_.attempts)  log=$(@($_.history)[-1].log)" } }
    'accept' {
        # The complete durable review is authority; verdict text and legacy overrides are insufficient.
        $ownCfg = Join-Path $env:LOCALAPPDATA 'AIAgents/routing.json'
        $cfgFile = if (Test-Path -LiteralPath $ownCfg) { $ownCfg } else { Join-Path $PSScriptRoot '../config/routing.default.json' }
        $acceptCfg = Get-Content -Raw -LiteralPath $cfgFile | ConvertFrom-Json -ErrorAction Stop
        $pythonExe = [string]$acceptCfg.qc.pythonExecutable
        if (-not $pythonExe -and -not $IsWindows) { $pythonExe = (Get-Command python3 -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source }
        if (-not $pythonExe) { $pythonExe = (Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source }
        $acceptShell = if ($IsWindows) { Join-Path $PSHOME 'pwsh.exe' } else { Join-Path $PSHOME 'pwsh' }
        $acceptArgs = @('-X','utf8',(Join-Path $PSScriptRoot 'accept-piece.py'),'--queue',$Q,'--id',$Id,'--config',$cfgFile,'--pwsh',$acceptShell)
        if ($AllowNonGitAcceptance) { $acceptArgs += '--allow-non-git' }
        $acceptLog = Join-Path $Q 'logs' ("accept-" + [guid]::NewGuid().ToString('n') + '.log')
        $acceptRc = Invoke-QueueGateProcess -Executable $pythonExe -Arguments $acceptArgs -Directory $Q -Log $acceptLog
        if ($acceptRc -ne 0) { throw "Acceptance validation failed (exit $acceptRc); complete diagnostics: $acceptLog" }
        Write-QueueEvent @{ event = 'accepted'; id = $Id; log = $acceptLog }; "accepted $Id"
    }
    'reject' {
        if (-not $Note) { throw 'reject needs -Note: say what is wrong' }
        # An accepted piece comes back only when a browser review that names it says reject: its record
        # returns to done and both receipts are set aside, so the next acceptance needs a new review.
        if (-not (Test-Path -LiteralPath (Join-Path $Q 'done' "$Id.json") -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $Q 'accepted' "$Id.json") -PathType Leaf)) {
            $verdict = ''
            $browserReceipt = Join-Path $Q 'browser' "$Id.json"
            if (Test-Path -LiteralPath $browserReceipt -PathType Leaf) {
                try { $b = Get-Content -Raw -LiteralPath $browserReceipt | ConvertFrom-Json; if ([string]$b.piece_id -eq $Id) { $verdict = [string]$b.verdict } } catch { $verdict = '' }
            }
            if ($verdict -ne 'reject') { throw "'$Id' is accepted; it is rejected only with a browser review receipt for it whose verdict is reject" }
            if (-not (Move-Piece $Id accepted done)) { throw "'$Id' could not be moved from accepted to done" }
            $stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
            foreach ($kind in 'acceptance', 'browser') {
                $f = Join-Path $Q $kind "$Id.json"
                if (Test-Path -LiteralPath $f -PathType Leaf) { Move-Item -LiteralPath $f -Destination "$f.rejected-$stamp" }
            }
            Write-QueueEvent @{ event = 'browser-rejected'; id = $Id; note = $Note }
        }
        # Only a piece waiting in done is rejected; check before anything is written.
        if (-not (Test-Path -LiteralPath (Join-Path $Q 'done' "$Id.json") -PathType Leaf)) { throw "'$Id' is not in done" }
        $p = Get-Piece done $Id
        if ($p -isnot [hashtable] -or [string]$p.id -ne $Id) { throw "malformed piece data for '$Id' in done" }
        $retryBriefLimit = 12000
        if (-not $Close -and $p.briefFile -and (Test-Path -LiteralPath $p.briefFile -PathType Leaf)) {
            $composedLength = (Get-RetryBriefText $p $Note).Length
            if ($composedLength -gt $retryBriefLimit) {
                $largestNoteLength = [Math]::Max(0, $Note.Length - ($composedLength - $retryBriefLimit))
                throw "Retry brief is $composedLength characters; limit is $retryBriefLimit. Largest note length that fits is $largestNoteLength characters; use a shorter note, or -Close and add a new piece with its own short brief."
            }
        }
        if ($Close) {
            # Closed for good: straight to failed, never back to pending, no retry and no slot.
            $p.closed = $true; $p.reason = $Note
            $p.notes = @(if ($p.notes) { $p.notes }) + $Note
            $p.history = @(if ($p.history) { $p.history }) + @(@{ at = [DateTime]::UtcNow.ToString('o'); state = 'failed'; closed = $true; reason = $Note })
            if ($p.ContainsKey('status')) { $p.status = 'failed' }
            Save-Piece done $p
            if (-not (Move-Piece $Id done failed)) { throw "'$Id' is not in done" }
            Write-QueueEvent @{ event = 'rejected'; id = $Id; note = $Note; destination = 'failed'; closed = $true }; "rejected $Id; state=failed (closed)"
            break
        }
        $p.notes = @(if ($p.notes) { $p.notes }) + $Note
        $p.stepFails = [int]$p.stepFails + 1
        if ($p.stepFails -ge 2 -and $p.escalate -and $p.step -lt @($p.escalate).Count) {
            $p.step++
            $p.stepFails = 0
        }
        # QC cannot increase the owner's declared retry allowance. Preserve exhausted work.
        $destination = if ($p.attempts -ge $p.maxAttempts) { 'failed' } else { 'pending' }
        Save-Piece done $p
        if (-not (Move-Piece $Id done $destination)) { throw "'$Id' is not in done" }
        Write-QueueEvent @{ event = 'rejected'; id = $Id; note = $Note; destination = $destination }; "rejected $Id; state=$destination"
    }
    'release' {
        $s = Find-State $Id
        if (-not $s) { throw "piece '$Id' not found in $Q" }
        if ($s -notin 'held', 'failed') { throw "'$Id' is in '$s'; only held or failed pieces are released" }
        # Validate before any write: a record that is not a well-formed piece is never released.
        try { $p = Get-Piece $s $Id } catch { throw "malformed piece data for '$Id': $($_.Exception.Message)" }
        if ($p -isnot [hashtable] -or [string]$p.id -ne $Id) { throw "malformed piece data for '$Id': id is missing or does not match" }
        if ($p.attempts -isnot [int] -and $p.attempts -isnot [long]) { throw "malformed piece data for '$Id': attempts is not an integer" }
        if ($p.ContainsKey('history') -and $null -ne $p.history -and $p.history -isnot [array]) { throw "malformed piece data for '$Id': history is not a list" }
        if ($p.closed) { throw "'$Id' was closed by a reject -Close ($($p.reason)); a closed piece is not released" }
        $last = @($p.history)[-1]
        if ($last -is [hashtable] -and $last.ContainsKey('failure')) {
            # A classified failure: only a test-first failure is released automatically, and only once per piece.
            # Anything else waits for a person, and the piece stays where it is.
            if ([string]$last.failure -ne 'test-first' -or $p.autoReleased) {
                Write-QueueEvent @{ event = 'review'; id = $Id; note = $Note; failure = [string]$last.failure }
                throw "'$Id' failed with '$($last.failure)'$(if ($p.autoReleased) { ' after its one automatic release' }); it needs a review, not a release"
            }
            $p.autoReleased = $true
        }
        $p.attempts = 0; $p.step = 0
        # The lead has looked: the last failure is forgotten, and its stop note does not go to the worker.
        $p.Remove('lastFailure')
        $p.notes = @(@($p.notes) | Where-Object { $_ -and $_ -notlike 'same failure twice:*' })
        if ($p.ContainsKey('status')) { $p.status = 'pending' }
        if ($Note) { $p.notes = @(if ($p.notes) { $p.notes }) + $Note }
        Save-Piece $s $p
        if (-not (Move-Piece $Id $s pending)) { throw "'$Id' could not be moved from $s to pending" }
        Write-QueueEvent @{ event = 'released'; id = $Id; note = $Note }; "released $Id"
    }
    'remove' {
        # A piece that is not running can be dropped: it is marked removed and its record stays in failed.
        $s = 'pending', 'done', 'held', 'failed' | Where-Object { Test-Path (Join-Path $Q $_ "$Id.json") } | Select-Object -First 1
        if (-not $s) { throw "'$Id' is not pending, done, held or failed" }
        $p = Get-Piece $s $Id
        if ($Close) {
            # Honest closure of a superseded failed piece, or a held or done piece the lead merged by hand: needs a note, the record moves to closed (never deleted).
            if ($s -notin 'failed', 'done', 'held') { throw "'$Id' is in '$s'; only a failed, held or done piece is closed with remove -Close" }
            if (-not $Note) { throw 'remove -Close needs -Note: say why the piece is closed' }
            $p.removed = $true; $p.closed = $true; $p.reason = $Note
            $p.notes = @(if ($p.notes) { $p.notes }) + $Note
            $p.history = @(if ($p.history) { $p.history }) + @(@{ at = [DateTime]::UtcNow.ToString('o'); state = 'closed'; closed = $true; reason = $Note })
            Save-Piece $s $p
            $null = New-Item -ItemType Directory -Force (Join-Path $Q 'closed')
            if (-not (Move-Piece $Id $s closed)) { throw "'$Id' could not be moved from $s to closed" }
            Write-QueueEvent @{ event = 'closed'; id = $Id; note = $Note }; "closed $Id (record kept in closed)"
            break
        }
        $p.removed = $true
        Save-Piece $s $p
        if ($s -ne 'failed' -and -not (Move-Piece $Id $s failed)) { throw "'$Id' is not $s" }
        Write-QueueEvent @{ event = 'removed'; id = $Id }; "removed $Id (kept in failed)"
    }
    'watch' {
        $queues = @($Q) + @($Also | ForEach-Object { $_ -split ',' } | Where-Object { $_ } | ForEach-Object { Resolve-Queue $_ })
        foreach ($qq in $queues) { if (-not (Test-Path (Join-Path $qq 'pending'))) { throw "not a queue: $qq" } }
        $deadline = if ($TimeoutMinutes) { [DateTime]::UtcNow.AddMinutes($TimeoutMinutes) }
        while ($true) {
            $signals = foreach ($qq in $queues) {
                $Q = $qq; $EventFile = Join-Path $Q 'events.jsonl'; $sig = Get-Signal
                # A configured backlog is refilled by one cheap hidden worker; while it runs, 'low' is not an event.
                if ($sig.reasons -contains 'low' -and (Invoke-QueueRefill -Lined $sig.lined)) { $sig.reasons = @($sig.reasons | Where-Object { $_ -ne 'low' }) }
                $sig
            }
            $hits = @($signals | Where-Object { $_.reasons.Count })
            if ($Once) { $signals | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 }; exit 0 }
            if ($hits.Count) { $hits | ForEach-Object { $_ | ConvertTo-Json -Compress -Depth 4 }; exit 10 }
            if ($deadline -and [DateTime]::UtcNow -ge $deadline) { 'quiet'; exit 0 }
            Start-Sleep -Seconds $PollSeconds
        }
    }
    'pack' {
        # The pack is review evidence and is hashed. Without this, redirected output (and the git output read below)
        # goes through the console code page: characters outside ASCII turn into '?' or into bytes that are not UTF-8.
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        function Limit([string]$s, [int]$n) { if ($s.Length -gt $n) { $s.Substring(0, $n) + ' [cut]' } else { $s } }
        $ids = @($Id -split ',' | Where-Object { $_ })
        foreach ($p in Get-Pieces $PackState | Where-Object { -not $ids -or $_.id -in $ids } | Sort-Object { $_.seq } | Select-Object -First $Tail) {
            $h = @($p.history)[-1]
            $out = @("== $($p.id)  by $($h.to):$($h.model)  attempts=$($p.attempts)  dir=$($p.dir)", "files: $(@($p.files) -join ', ')", "check: $($p.check)$($p.run)")
            $briefPath = if ([IO.Path]::IsPathRooted([string]$p.briefFile)) { [string]$p.briefFile } else { Join-Path $p.dir $p.briefFile }
            if ($Full) {
                if (-not $p.briefFile -or -not (Test-Path -LiteralPath $briefPath -PathType Leaf)) { throw "Full pack for '$($p.id)' is missing required brief evidence: $briefPath" }
                $out += "brief ($briefPath):`n" + (Get-Content -Raw -LiteralPath $briefPath)
                foreach ($note in @($p.notes)) { $out += "reviewer note:`n$note" }
            } elseif ($p.briefFile -and (Test-Path -LiteralPath $briefPath)) { $out += 'brief: ' + (Limit ((Get-Content -Raw -LiteralPath $briefPath) -replace '\s+', ' ') 600) }
            if (-not $Full -and @($p.notes).Count) { $out += 'last reviewer note: ' + (Limit @($p.notes)[-1] 300) }
            if ($p.files -and (Test-Path (Join-Path $p.dir '.git'))) {
                $out += 'changes: ' + ((Invoke-QueueGit -Directory $p.dir -Arguments (@('log', '-1', '--format=%h %s', '--stat', '--') + @($p.files))) -join ' | ')
                $dirty = (Invoke-QueueGit -Directory $p.dir -Arguments (@('status', '--short', '--') + @($p.files))) -join ' | '
                if ($dirty) { $out += "uncommitted: $dirty" }
                # The reviewer needs the change itself: uncommitted work first, else the last commit on these files.
                $diff = @(Invoke-QueueGit -Directory $p.dir -Arguments (@('diff', 'HEAD', '--unified=2', '--') + @($p.files)))
                if (-not $diff.Count) { $diff = @(Invoke-QueueGit -Directory $p.dir -Arguments (@('log', '-1', '-p', '--format=', '--unified=2', '--') + @($p.files))) }
                foreach ($f in @($p.files)) {
                    $filePath = Join-Path $p.dir $f
                    if ($Full) {
                        if (Test-Path -LiteralPath $filePath -PathType Leaf) {
                            $out += "file content ($f):`n" + (Get-Content -Raw -LiteralPath $filePath)
                        } else {
                            # Query this exact path independently: the index no longer contains
                            # staged deletions, and another file's diff cannot prove this deletion.
                            $literalPath = ':(literal)' + $f
                            $fileDiff = @(Invoke-QueueGit -Directory $p.dir -Arguments @('diff', 'HEAD', '--no-renames', '--unified=2', '--', $literalPath))
                            if ($LASTEXITCODE -ne 0) { throw "Full pack for '$($p.id)' could not read Git evidence for: $filePath" }
                            if (-not $fileDiff.Count) {
                                $fileDiff = @(Invoke-QueueGit -Directory $p.dir -Arguments @('log', '-1', '-p', '--no-renames', '--format=', '--unified=2', '--', $literalPath))
                                if ($LASTEXITCODE -ne 0) { throw "Full pack for '$($p.id)' could not read Git history for: $filePath" }
                            }
                            if (-not @($fileDiff | Where-Object { $_ -match '^deleted file mode [0-7]+$' }).Count) {
                                # Named, not hidden: the worker never created it (or the work moved elsewhere). The reviewer decides.
                                $out += "absent file ($f): not in the worktree and no deletion in its history ($filePath)"
                            } else { $out += "deletion diff ($f):`n" + ($fileDiff -join "`n") }
                        }
                    } elseif ($dirty -match "\?\? .*$([regex]::Escape((Split-Path $f -Leaf)))" -and (Test-Path $filePath)) { $diff += "+++ new file $f"; $diff += Get-Content $filePath -TotalCount 80 }
                }
                if ($Full -and -not $diff.Count) { $diff = @(Invoke-QueueGit -Directory $p.dir -Arguments (@('diff', 'HEAD', '--cached', '--unified=2', '--') + @($p.files))) }
                if ($diff.Count) { if ($Full) { $out += "diff:`n" + ($diff -join "`n") } else { $out += "diff:`n" + (Limit ($diff -join "`n") $DiffChars) } }
            } elseif ($p.files) {
                # Not a repository (a doc written to a scratch folder): show the files themselves.
                $body = foreach ($f in @($p.files)) { $path = Join-Path $p.dir $f; if (Test-Path $path -PathType Leaf) { "+++ $f"; if ($Full) { Get-Content -Raw -LiteralPath $path } else { Get-Content $path -TotalCount 80 } } elseif ($Full) { "absent file ($f): not in the worktree ($path)" } }
                if ($body) { if ($Full) { $out += "content:`n" + (@($body) -join "`n") } else { $out += "content:`n" + (Limit (@($body) -join "`n") $DiffChars) } }
            }
            if ($Full) {
                if (-not $h.log -or -not (Test-Path -LiteralPath $h.log -PathType Leaf)) { throw "Full pack for '$($p.id)' is missing required check log evidence: $($h.log)" }
                $out += "check log ($($h.log)):`n" + (Get-Content -Raw -LiteralPath $h.log)
                $out -join "`n"
            } else {
                if ($h.log -and (Test-Path $h.log)) { $out += 'log tail: ' + ((Get-Content $h.log -Tail 12) -join ' | ') }
                Limit ($out -join "`n") ($MaxChars + $DiffChars)
            }
        }
    }
    'stop' {
        if (-not $Slot) { throw '-Slot is required' }
        if ($Cancel) {
            Set-Content (Join-Path $Q 'slots' "$Slot.stop") 'cancel'
            "slot $Slot cancellation requested; unfinished work will be held"
        } else {
            Set-Content (Join-Path $Q 'slots' "$Slot.stop") 'stop'
            "slot $Slot ends after its current piece"
        }
    }
}
