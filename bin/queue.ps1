#requires -Version 7.0
# queue.ps1 - a work queue for worker slots, so no slot ever waits for an orchestrator.
#
# The orchestrator lines up as many small pieces as it likes. Each slot (a "work" loop) takes the next
# piece it is allowed to run, runs it through the gate (piece.ps1) or a plain command, records the result,
# writes an event, and takes the next piece at once. A slot cannot take a new piece until its current one
# has ended. Passed pieces wait in "done" for review: "accept" closes one, "reject" puts it back in the
# queue with the reviewer's note. The number of slots is whatever you start; the queue does not care.
#
#   queue.ps1 add    -Queue Q -Id p1 -To <worker> -Model <model> -Dir C:\repo -Files src\a.py -Check "pytest -q tests\test_a.py" -BriefFile b\p1.md
#   queue.ps1 import -Queue Q -From pieces.jsonl          (one JSON object per line, same field names as "add")
#   queue.ps1 work   -Queue Q -Slot a [-Tags local] [-Wait]   (the slot loop; start one per slot)
#   queue.ps1 status -Queue Q                              (counts, slots, what is idle and why)
#   queue.ps1 events -Queue Q [-Tail 20] [-Follow]         (one JSON line per start/pass/fail/held/accept/reject)
#   queue.ps1 review -Queue Q                              (pieces that passed and wait for the reviewer)
#   queue.ps1 accept -Queue Q -Id p1        |  reject -Queue Q -Id p1 -Note "test passes but X is wrong"
#   queue.ps1 release -Queue Q -Id p1       (held or failed -> pending)   |  remove -Queue Q -Id p1 (pending only)
#   queue.ps1 stop   -Queue Q -Slot a       (the slot ends after its current piece; nothing is killed)
#
# Piece fields: Id; To/Model/Effort/Dir/Files/Check/BriefFile (passed to the gate) or Run (a command line run
# in Dir; exit 0 = pass); Tag (only slots started with that tag take it); After (ids that must be done or
# accepted first); Lock (pieces with the same lock never run at the same time, e.g. one working tree);
# Priority (lower runs first); Escalate ("to:model" steps tried in order after a failure); MaxAttempts;
# OnPass (a command run in Dir after a pass, e.g. a commit; if it fails the attempt fails).
# Gate exit codes: 0 pass | 1 failed check, 4 worker error -> retry on the next step, then "failed"
#                  2 refused or out of quota -> next step, else "held" | 3 stopped at a cap -> "failed" (split it)
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0, Mandatory)]
    [ValidateSet('add', 'import', 'work', 'status', 'events', 'review', 'accept', 'reject', 'release', 'remove', 'stop')]
    [string]$Command,
    [Parameter(Mandatory)][string]$Queue,
    [string]$Id, [string]$To, [string]$Model, [string]$Effort, [string]$Dir, [string[]]$Files,
    [string]$Check, [string]$BriefFile, [string]$Run, [string]$Tag, [string[]]$After, [string]$Lock,
    [int]$Priority = 50, [string[]]$Escalate, [int]$MaxAttempts = 3, [string]$OnPass,
    [string]$From, [string]$Slot, [string[]]$Tags, [switch]$Wait, [int]$PollSeconds = 10,
    [string]$Note, [int]$Tail = 20, [switch]$Follow,
    [string]$Gate = (Join-Path $PSScriptRoot 'piece.ps1')
)
$ErrorActionPreference = 'Stop'
$States = 'pending', 'running', 'done', 'accepted', 'failed', 'held'
$Q = [IO.Path]::GetFullPath($Queue)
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
function Find-State { param([string]$PieceId) foreach ($s in $States) { if (Test-Path (Join-Path $Q $s "$PieceId.json")) { return $s } } }
function Get-Pieces { param([string]$State) Get-ChildItem (Join-Path $Q $State) -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json -AsHashtable } }
function Move-Piece {
    # The rename is the claim: only one caller can move a file that exists once.
    param([string]$PieceId, [string]$FromState, [string]$ToState)
    try { [IO.File]::Move((Join-Path $Q $FromState "$PieceId.json"), (Join-Path $Q $ToState "$PieceId.json")); return $true } catch { return $false }
}
function Add-Piece {
    param([hashtable]$P)
    if ($P.id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { throw "bad id '$($P.id)': letters, digits, . _ - only" }
    if (Find-State $P.id) { throw "id '$($P.id)' already exists in the queue ($(Find-State $P.id)); an id is used once" }
    if (-not $P.run -and -not ($P.dir -and $P.files -and $P.briefFile)) { throw "piece '$($P.id)' needs Run, or Dir + Files + BriefFile for the gate" }
    $P.seq = [DateTime]::UtcNow.Ticks; $P.attempts = 0; $P.step = 0; $P.notes = @(); $P.history = @()
    if (-not $P.ContainsKey('priority')) { $P.priority = 50 }
    if (-not $P.ContainsKey('maxAttempts')) { $P.maxAttempts = 3 }
    Save-Piece pending $P
    Write-QueueEvent @{ event = 'added'; id = $P.id }
}
function Test-Eligible {
    param([hashtable]$P, [string[]]$SlotTags)
    if ($P.tag -and $P.tag -notin $SlotTags) { return 'tag' }
    foreach ($a in @($P.after)) { if ($a -and (Find-State $a) -notin 'done', 'accepted') { return "after $a" } }
    if ($P.lock -and (Test-Path (Join-Path $Q 'locks' "$($P.lock).lock"))) { return "lock $($P.lock)" }
    return $null
}
function Get-Step {
    # Step 0 is the piece's own To/Model; later steps come from escalate ("to:model" or "model").
    param([hashtable]$P)
    $to = $P.to; $model = $P.model
    if ($P.step -gt 0 -and $P.escalate) {
        $e = @($P.escalate)[[Math]::Min($P.step, @($P.escalate).Count) - 1]
        if ($e -match ':') { $to, $model = $e -split ':', 2 } else { $model = $e }
    }
    @{ to = $to; model = $model }
}
function Invoke-Piece {
    param([hashtable]$P, [string]$Log)
    if ($P.run) {
        Push-Location $P.dir
        try { & pwsh -NoProfile -Command $P.run *> $Log; return $LASTEXITCODE } finally { Pop-Location }
    }
    $step = Get-Step $P
    $brief = $P.briefFile
    if (@($P.notes).Count) {
        $brief = Join-Path $Q 'briefs' "$($P.id).$($P.attempts).md"
        ((Get-Content -Raw $P.briefFile).TrimEnd() + "`n`nReviewer note on the last attempt (fix this):`n" + @($P.notes)[-1] + "`n") | Set-Content -Encoding utf8 $brief
    }
    $a = @('-NoProfile', '-File', $Gate, '-Dir', $P.dir, '-Files', (@($P.files) -join ','), '-BriefFile', $brief)
    if ($step.to) { $a += '-To', $step.to }
    if ($step.model) { $a += '-Model', $step.model }
    if ($P.effort) { $a += '-Effort', $P.effort }
    if ($P.check) { $a += '-Check', $P.check } else { $a += '-Doc' }
    & pwsh @a *> $Log
    return $LASTEXITCODE
}
function Complete-Piece {
    # Decide where a finished attempt goes. Returns the new state.
    param([hashtable]$P, [int]$Rc, [string]$Log, [string]$SlotName)
    $step = Get-Step $P
    $P.attempts++
    $P.history += @{ at = [DateTime]::UtcNow.ToString('o'); slot = $SlotName; rc = $Rc; to = $step.to; model = $step.model; log = $Log }
    $moreSteps = $P.escalate -and $P.step -lt @($P.escalate).Count
    $state = switch ($Rc) {
        0 { 'done' }
        2 { if ($moreSteps) { $P.step++; $P.attempts--; 'pending' } else { 'held' } }
        3 { 'failed' }
        default { if ($P.attempts -lt $P.maxAttempts) { if ($moreSteps) { $P.step++ }; 'pending' } else { 'failed' } }
    }
    Save-Piece running $P
    $null = Move-Piece $P.id running $state
    $name = @{ done = 'passed'; pending = 'requeued'; failed = 'failed'; held = 'held' }[$state]
    Write-QueueEvent @{ event = $name; id = $P.id; slot = $SlotName; rc = $Rc; attempt = $P.attempts; to = $step.to; model = $step.model; log = $Log }
    $state
}
function Set-SlotState {
    param([string]$SlotName, [string]$State, [string]$PieceId)
    @{ slot = $SlotName; pid = $PID; host = [Environment]::MachineName; state = $State; piece = $PieceId; since = [DateTime]::UtcNow.ToString('o') } |
        ConvertTo-Json | Set-Content -Encoding utf8 (Join-Path $Q 'slots' "$SlotName.json")
}

switch ($Command) {
    'add' {
        $p = @{ id = $Id; priority = $Priority; maxAttempts = $MaxAttempts }
        foreach ($k in 'To', 'Model', 'Effort', 'Dir', 'Check', 'BriefFile', 'Run', 'Tag', 'Lock', 'OnPass') {
            $v = Get-Variable $k -ValueOnly; if ($v) { $p[$k.Substring(0, 1).ToLower() + $k.Substring(1)] = $v }
        }
        foreach ($k in 'Files', 'After', 'Escalate') { $v = Get-Variable $k -ValueOnly; if ($v) { $p[$k.ToLower()] = @($v | ForEach-Object { $_ -split ',' } | Where-Object { $_ }) } }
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
        $stopFile = Join-Path $Q 'slots' "$Slot.stop"
        Remove-Item $stopFile -ErrorAction Ignore
        Write-QueueEvent @{ event = 'slot-start'; slot = $Slot; pid = $PID }
        try {
            while (-not (Test-Path $stopFile)) {
                $claimed = $null
                foreach ($p in Get-Pieces pending | Sort-Object { $_.priority }, { $_.seq }) {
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
                $log = Join-Path $Q 'logs' "$($claimed.id).$($claimed.attempts + 1).log"
                Set-SlotState $Slot 'running' $claimed.id
                $step = Get-Step $claimed
                Write-QueueEvent @{ event = 'started'; id = $claimed.id; slot = $Slot; to = $step.to; model = $step.model }
                try {
                    $rc = Invoke-Piece $claimed $log
                    if ($rc -eq 0 -and $claimed.onPass) {
                        Push-Location $claimed.dir
                        try { & pwsh -NoProfile -Command $claimed.onPass *>> $log; if ($LASTEXITCODE) { $rc = 1 } } finally { Pop-Location }
                    }
                } catch { $_ | Out-String | Add-Content $log; $rc = 4 }
                $null = Complete-Piece $claimed $rc $log $Slot
                if ($claimed.lock) { Remove-Item (Join-Path $Q 'locks' "$($claimed.lock).lock") -ErrorAction Ignore }
            }
        } finally {
            Set-SlotState $Slot 'stopped' $null
            Remove-Item $stopFile -ErrorAction Ignore
            Write-QueueEvent @{ event = 'slot-stop'; slot = $Slot; pid = $PID }
        }
    }
    'status' {
        $counts = foreach ($s in $States) { "$s=$(@(Get-ChildItem (Join-Path $Q $s) -Filter *.json).Count)" }
        $counts -join '  '
        $slots = Get-ChildItem (Join-Path $Q 'slots') -Filter *.json | ForEach-Object { Get-Content -Raw $_.FullName | ConvertFrom-Json }
        foreach ($s in $slots) {
            $alive = [bool](Get-Process -Id $s.pid -ErrorAction Ignore)
            $state = if ($s.state -ne 'stopped' -and $s.host -eq [Environment]::MachineName -and -not $alive) { 'DEAD (process gone)' } else { $s.state }
            "slot $($s.slot): $state $($s.piece) since $($s.since) pid $($s.pid) on $($s.host)"
        }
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
        if (-not (Move-Piece $Id done accepted)) { throw "'$Id' is not in done" }
        Write-QueueEvent @{ event = 'accepted'; id = $Id }; "accepted $Id"
    }
    'reject' {
        if (-not $Note) { throw 'reject needs -Note: say what is wrong' }
        $p = Get-Piece done $Id; $p.notes += $Note
        if ($p.attempts -ge $p.maxAttempts) { $p.maxAttempts = $p.attempts + 1 }
        Save-Piece done $p
        if (-not (Move-Piece $Id done pending)) { throw "'$Id' is not in done" }
        Write-QueueEvent @{ event = 'rejected'; id = $Id; note = $Note }; "rejected $Id; back in the queue"
    }
    'release' {
        $s = Find-State $Id
        if ($s -notin 'held', 'failed') { throw "'$Id' is in '$s'; only held or failed pieces are released" }
        $p = Get-Piece $s $Id; $p.attempts = 0; $p.step = 0; if ($Note) { $p.notes += $Note }
        Save-Piece $s $p; $null = Move-Piece $Id $s pending
        Write-QueueEvent @{ event = 'released'; id = $Id }; "released $Id"
    }
    'remove' {
        if (-not (Move-Piece $Id pending failed)) { throw "'$Id' is not pending" }
        Write-QueueEvent @{ event = 'removed'; id = $Id }; "removed $Id (kept in failed)"
    }
    'stop' {
        if (-not $Slot) { throw '-Slot is required' }
        Set-Content (Join-Path $Q 'slots' "$Slot.stop") 'stop'; "slot $Slot ends after its current piece"
    }
}
