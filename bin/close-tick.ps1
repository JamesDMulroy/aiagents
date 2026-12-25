<#
.SYNOPSIS
Closes reviewed queue work without a person in the loop: one agent commits and
pushes it, a second agent verifies the remote.

.DESCRIPTION
A piece of work has four stages, each done by its own agent: production, QC,
push, verify. The queue workers and qc-tick.ps1 do the first two. This script
is the scheduler for the last two. Run it on a timer, once per queue.

-Step tick (default): collects the files of accepted pieces that are changed in
the repository and belong to no open piece, runs each piece's own check again,
writes a ticket, then starts the push agent and after it the verify agent
through the piece gate. The agent for each stage comes from stageRoutes in the
settings file (first route, then its backups; see stage-route.ps1).
-Step push / verify: the single command the stage agent runs.
-Step check-push / check-verify: the gate's check for that agent's receipt.

Settings (<QueueDir>\close.json):
  repo, branch, remote      where the queue's work lives and where it goes
  gitConfig                 optional list of "key=value" passed to git as -c
  commitTrailer             optional last line of the commit message
  maxPieces                 most pieces per ticket (default 40)
  out                       workers with no quota left (skipped)
  stageRunner               direct to run push and verify stages in this process
  stageRoutes               { push: { default: [ {worker,model,effort}, ... ] }, verify: { ... } }

State lives in <QueueDir>\closing: open\, closed\, stuck\, exclude.txt (paths
never to commit), closed.jsonl (one line per closed ticket), events.log.
#>
param(
    [string]$QueueDir,
    [string]$Settings,
    [string]$PieceScript,
    [string]$RouteScript,
    [ValidateSet('tick', 'push', 'verify', 'check-push', 'check-verify')][string]$Step = 'tick',
    [string]$Ticket
)
$ErrorActionPreference = 'Stop'
$env:GIT_TERMINAL_PROMPT = '0'
$self = $PSCommandPath
$utf8 = [Text.UTF8Encoding]::new($false)

function Read-Json([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
function Save-Json([string]$Path, $Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 6), $utf8) }
function Norm([string]$Path) { $Path.Replace('\', '/').Trim() -replace '^\./', '' }
function Convert-Check([string]$Text) {
    if (-not $IsWindows -or
        $Text -notmatch '(^|&&|[;|])\s*python3(?=\s|$)') { return $Text }
    $exe = $env:AIAGENTS_PYTHON
    if (-not $exe) {
        $exe = Get-Command python.exe -CommandType Application |
            Where-Object Source -NotMatch '\\WindowsApps\\' |
            Select-Object -First 1 -ExpandProperty Source
    }
    if (-not $exe) { return $Text }
    $quoted = if ($exe -match '\s') { '"' + $exe + '"' } else { $exe }
    $result = $Text -replace '(^|&&|[;|])(\s*)python3(?=\s|$)', `
        ('$1$2' + $quoted)
    if ($quoted.StartsWith('"') -and $result -match '^\s*"') {
        $result = $result -replace '^(\s*)', '$1& '
    }
    return $result
}
function Invoke-Git([string]$Repo, [object[]]$Config, [string[]]$GitArgs) {
    $all = @('-C', $Repo)
    foreach ($c in @($Config | Where-Object { $_ })) { $all += @('-c', [string]$c) }
    $out = & git @all @GitArgs 2>&1
    [pscustomobject]@{ code = $LASTEXITCODE; out = @($out | ForEach-Object { "$_" }) }
}
function Get-RemoteSha($t, $cfg) {
    # The git host sometimes times out on connect: one slow answer must not strand a ticket.
    foreach ($try in 1..3) {
        $r = Invoke-Git $t.repo $cfg @('ls-remote', $t.remote, "refs/heads/$($t.branch)")
        if ($r.code -eq 0) { break }
        if ($try -lt 3) { Start-Sleep -Seconds 10 }
    }
    if ($r.code -ne 0) { throw "ls-remote failed: $($r.out -join ' ')" }
    $line = @($r.out | Where-Object { $_ -match '^[0-9a-f]{40}\s' }) | Select-Object -First 1
    $sha = if ($line) { ($line -split '\s+')[0] } else { '' }
    # A remote that moved on past the ticket's commit already holds it: report the ticket's commit as there.
    if ($sha -and $t.sha -and $sha -ne $t.sha) {
        $null = Invoke-Git $t.repo $cfg @('fetch', '-q', $t.remote, "refs/heads/$($t.branch)")
        if ((Invoke-Git $t.repo @() @('merge-base', '--is-ancestor', [string]$t.sha, $sha)).code -eq 0) { return [string]$t.sha }
    }
    $sha
}
# The stage agent works in its own folder, never in the queue worktree: the gate allows one piece per folder and a slot is always busy there.
function Get-WorkDir($t) { if ($t.PSObject.Properties['work'] -and $t.work) { [string]$t.work } else { [string]$t.repo } }
function Get-Receipt($t, [string]$Stage) {
    $p = Join-Path (Get-WorkDir $t) ".closing/$($t.n).$Stage.txt"
    if (Test-Path -LiteralPath $p) { (@(Get-Content -LiteralPath $p) | Select-Object -First 1).Trim() } else { '' }
}
# The stage command writes its own receipt: workers' shells mangle quoting, and a hand-copied line was the one step that kept failing.
function Set-Receipt($t, [string]$Stage, [string]$Line) {
    $p = Join-Path (Get-WorkDir $t) ".closing/$($t.n).$Stage.txt"
    $null = New-Item -ItemType Directory -Force (Split-Path -Parent $p)
    [IO.File]::WriteAllText($p, $Line + "`n", $utf8)
}
function Get-StageHookPieces($t) {
    $pieces = @($t.pieces | Where-Object { $_ })
    if (-not $pieces.Count) { $pieces = @([pscustomobject]@{ id = $t.n; itemId = '' }) }
    $itemIds = @($t.itemIds | Where-Object { $_ })
    for ($i = 0; $i -lt $pieces.Count; $i++) {
        $piece = $pieces[$i]
        $pieceId = if ($piece.PSObject.Properties['id']) { [string]$piece.id } else { [string]$piece }
        $itemId = if ($piece.PSObject.Properties['itemId'] -and $piece.itemId) { [string]$piece.itemId } elseif ($i -lt $itemIds.Count) { [string]$itemIds[$i] } else { '' }
        [pscustomobject]@{ pieceId = $pieceId; itemId = $itemId }
    }
}

# ---- the commands a stage agent runs, and the gate's checks ----
if ($Step -ne 'tick') {
    if (-not $Ticket -or -not (Test-Path -LiteralPath $Ticket)) { 'FAILED no ticket'; exit 1 }
    $t = Read-Json $Ticket
    if (-not $Settings) { $Settings = [string]$t.settings }
    if (-not $QueueDir) { $QueueDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $Ticket)) }
    $cfg = @((Read-Json $t.settings).gitConfig)
    try {
        switch ($Step) {
            'push' {
                $head = (Invoke-Git $t.repo @() @('rev-parse', '--abbrev-ref', 'HEAD')).out[0]
                if ($head -ne $t.branch) { throw "repository is on '$head', ticket wants '$($t.branch)'" }
                if (-not $t.sha) {
                    $spec = [IO.Path]::ChangeExtension($Ticket, '.pathspec')
                    $msg = [IO.Path]::ChangeExtension($Ticket, '.msg')
                    [IO.File]::WriteAllText($spec, (@($t.files) -join "`n") + "`n", $utf8)
                    [IO.File]::WriteAllText($msg, $t.message, $utf8)
                    . (Join-Path $PSScriptRoot 'repo-commit-lock.ps1')
                    $lockSetting = (Read-Json $t.settings).PSObject.Properties['commitLockWaitSeconds']
                    $lockWait = if ($lockSetting) { [int]$lockSetting.Value } else { 600 }
                    $commitLock = Enter-RepoCommitLock -Repo $t.repo -WaitSeconds $lockWait
                    if (-not $commitLock) { throw "reviews still hold the repository after $lockWait s; commit not made" }
                    try {
                        # Another run of this step may have committed while this one waited for the lock: one ticket, one commit.
                        $now = Read-Json $Ticket
                        if ($now.sha) { $t.sha = [string]$now.sha }
                        else {
                            $a = Invoke-Git $t.repo @() @('add', "--pathspec-from-file=$spec")
                            if ($a.code -ne 0) { throw "git add failed: $($a.out -join ' ')" }
                            $c = Invoke-Git $t.repo @() @('commit', '-q', '-F', $msg, "--pathspec-from-file=$spec")
                            if ($c.code -ne 0) { throw "git commit failed: $(($c.out | Select-Object -Last 3) -join ' ')" }
                            $t.sha = (Invoke-Git $t.repo @() @('rev-parse', 'HEAD')).out[0]
                            Save-Json $Ticket $t
                        }
                    } finally { Exit-RepoLock $commitLock }
                }
                $remote = Get-RemoteSha $t $cfg
                if ($remote -and $remote -ne $t.sha) {
                    $null = Invoke-Git $t.repo $cfg @('fetch', '-q', $t.remote, "refs/heads/$($t.branch)")
                    $anc = Invoke-Git $t.repo @() @('merge-base', '--is-ancestor', $remote, $t.sha)
                    if ($anc.code -ne 0) { throw "remote branch is not an ancestor of $($t.sha); not pushing" }
                }
                if ($remote -ne $t.sha) {
                    $p = Invoke-Git $t.repo $cfg @('push', '-q', $t.remote, "$($t.sha):refs/heads/$($t.branch)")
                    if ($p.code -ne 0) { throw "git push refused: $(($p.out | Select-Object -Last 3) -join ' ')" }
                }
                if ((Get-RemoteSha $t $cfg) -ne $t.sha) { throw 'remote does not show the commit after the push' }
                Set-Receipt $t 'push' "PUSHED $($t.sha)"
                foreach ($hookPiece in @(Get-StageHookPieces $t)) {
                    try { & (Join-Path $PSScriptRoot 'stage-hook.ps1') -Settings $Settings -QueueName (Split-Path -Leaf $QueueDir) -Stage 'pushed' -PieceId $hookPiece.pieceId -ItemId $hookPiece.itemId }
                    catch {
                        # Hook failures must not affect the stage result.
                    }
                }
                "PUSHED $($t.sha)"; exit 0
            }
            'check-push' {
                if (-not $t.sha) { 'no commit on the ticket'; exit 1 }
                if ((Get-Receipt $t 'push') -ne "PUSHED $($t.sha)") { 'receipt does not say PUSHED <sha>'; exit 1 }
                if ((Get-RemoteSha $t $cfg) -ne $t.sha) { 'remote is not at the commit'; exit 1 }
                'ok'; exit 0
            }
            'verify' {
                if ((Get-RemoteSha $t $cfg) -ne $t.sha) { throw 'remote branch is not at the ticket commit' }
                $f = Invoke-Git $t.repo $cfg @('fetch', '-q', $t.remote, "refs/heads/$($t.branch)")
                if ($f.code -ne 0) { throw "fetch failed: $($f.out -join ' ')" }
                # The fetched head is the ticket's commit, or a later one that contains it.
                if ((Invoke-Git $t.repo @() @('merge-base', '--is-ancestor', [string]$t.sha, 'FETCH_HEAD')).code -ne 0) { throw 'fetched head does not contain the ticket commit' }
                $inCommit = @((Invoke-Git $t.repo @() @('-c', 'core.quotepath=off', 'show', '--name-only', '--format=', $t.sha)).out | Where-Object { $_ } | ForEach-Object { Norm $_ })
                $missing = @(@($t.files) | Where-Object { $inCommit -notcontains $_ })
                if ($missing.Count -or $inCommit.Count -ne @($t.files).Count) { throw "commit holds $($inCommit.Count) files, ticket lists $(@($t.files).Count); missing $($missing.Count)" }
                $heads = Invoke-Git $t.repo $cfg @('ls-remote', '--heads', $t.remote)
                if ($heads.code -ne 0) { throw "ls-remote failed: $($heads.out -join ' ')" }
                $extra = @($heads.out | Where-Object { $_ -match '\srefs/heads/(.+)$' } | ForEach-Object { $Matches[1] } | Where-Object { $_ -cne $t.branch })
                # Other branches never hold a pushed commit back: they are listed for the status command.
                $extraFile = Join-Path (Join-Path $QueueDir 'closing') 'extra-branches.txt'
                try {
                    if ($extra.Count) { Set-Content -LiteralPath $extraFile -Value $extra -Encoding utf8 }
                    elseif (Test-Path -LiteralPath $extraFile) { Remove-Item -LiteralPath $extraFile -Force }
                } catch { }
                Set-Receipt $t 'verify' "VERIFIED $($t.sha)"
                foreach ($hookPiece in @(Get-StageHookPieces $t)) {
                    try { & (Join-Path $PSScriptRoot 'stage-hook.ps1') -Settings $Settings -QueueName (Split-Path -Leaf $QueueDir) -Stage 'verified' -PieceId $hookPiece.pieceId -ItemId $hookPiece.itemId }
                    catch {
                        # Hook failures must not affect the stage result.
                    }
                }
                "VERIFIED $($t.sha)$(if ($extra.Count) { "; remote holds $($extra.Count) other branches" })"; exit 0
            }
            'check-verify' {
                if ((Get-Receipt $t 'verify') -ne "VERIFIED $($t.sha)") { 'receipt does not say VERIFIED <sha>'; exit 1 }
                if ((Get-RemoteSha $t $cfg) -ne $t.sha) { 'remote is not at the commit'; exit 1 }
                'ok'; exit 0
            }
        }
    }
    catch { "FAILED $($_.Exception.Message)"; exit 1 }
}

# ---- the scheduler tick ----
if (-not $QueueDir -or -not (Test-Path -LiteralPath $QueueDir)) { 'close-tick: -QueueDir not found'; exit 2 }
if (-not $Settings) { $Settings = Join-Path $QueueDir 'close.json' }
if (-not (Test-Path -LiteralPath $Settings)) { "close-tick: no settings file $Settings"; exit 2 }
if (-not $PieceScript) { $PieceScript = Join-Path $PSScriptRoot 'piece.ps1' }
if (-not $RouteScript) { $RouteScript = Join-Path $PSScriptRoot 'stage-route.ps1' }
$s = Read-Json $Settings
$queueName = Split-Path $QueueDir -Leaf
$closing = Join-Path $QueueDir 'closing'
foreach ($d in 'open', 'closed', 'stuck') { $null = New-Item -ItemType Directory -Force (Join-Path $closing $d) }
$null = New-Item -ItemType Directory -Force (Join-Path $s.repo '.closing')
function Add-Event([string]$Text) { Add-Content -LiteralPath (Join-Path $closing 'events.log') -Value "$((Get-Date).ToUniversalTime().ToString('s'))Z $Text" }

$lock = Join-Path $closing 'tick.lock'
if ((Test-Path $lock) -and ((Get-Item $lock).LastWriteTimeUtc -gt (Get-Date).ToUniversalTime().AddMinutes(-60))) { "close $queueName : another tick is running"; exit 0 }
Set-Content -LiteralPath $lock -Value $PID
try {
    $recentStuck = @(Get-ChildItem (Join-Path $closing 'stuck') -Filter *.json | Where-Object { $_.LastWriteTimeUtc -gt (Get-Date).ToUniversalTime().AddMinutes(-30) })
    if ($recentStuck.Count) { "close $queueName : ticket $($recentStuck[0].BaseName) is stuck; see closing\events.log"; exit 1 }

    $ticketPath = (Get-ChildItem (Join-Path $closing 'open') -Filter *.json | Where-Object Name -match '^\d+\.json$' | Sort-Object { [int]$_.BaseName } | Select-Object -First 1).FullName
    if (-not $ticketPath) {
        # Build the set: changed files of accepted pieces that no open piece still owns.
        $load = { param($state) @(Get-ChildItem (Join-Path $QueueDir $state) -Filter *.json -ErrorAction SilentlyContinue | ForEach-Object { try { Read-Json $_.FullName } catch { } }) }
        $open = @{}
        foreach ($st in 'pending', 'running', 'done', 'held') { foreach ($r in (& $load $st)) { foreach ($f in @($r.files)) { if ($f) { $open[(Norm $f).ToLowerInvariant()] = 1 } } } }
        $failedOwnsHours = if ($s.PSObject.Properties['failedOwnsHours']) { [double]$s.failedOwnsHours } else { 24 }
        $failedSince = (Get-Date).ToUniversalTime().AddHours(-$failedOwnsHours)
        foreach ($record in Get-ChildItem (Join-Path $QueueDir 'failed') -Filter *.json -ErrorAction SilentlyContinue) {
            if ($record.LastWriteTimeUtc -le $failedSince) { continue }
            try { $r = Read-Json $record.FullName } catch { continue }
            if ($r.removed -eq $true) { continue }
            foreach ($f in @($r.files)) { if ($f) { $open[(Norm $f).ToLowerInvariant()] = 1 } }
        }
        $excludeFile = Join-Path $closing 'exclude.txt'
        $exclude = @{}
        if (Test-Path $excludeFile) { foreach ($f in Get-Content $excludeFile) { if ($f.Trim()) { $exclude[(Norm $f).ToLowerInvariant()] = 1 } } }
        $raw = (Invoke-Git $s.repo @() @('-c', 'core.quotepath=off', 'status', '--porcelain', '--untracked-files=all')).out
        $dirty = @{}
        foreach ($line in $raw) {
            if ($line.Length -lt 4 -or $line[0] -in 'R', 'C' -or $line.Substring(0, 2) -match 'D') { continue }
            $p = Norm $line.Substring(3).Trim('"')
            if (Test-Path -LiteralPath (Join-Path $s.repo $p) -PathType Leaf) { $dirty[$p.ToLowerInvariant()] = $p }
        }
        $max = if ($s.maxPieces) { [int]$s.maxPieces } else { 40 }
        $files = [ordered]@{}; $pieces = @(); $items = @(); $dropped = @{}
        $heldPath = Join-Path $closing 'held.json'
        $held = @{}
        if (Test-Path -LiteralPath $heldPath) {
            $priorHeld = Read-Json $heldPath
            foreach ($property in $priorHeld.PSObject.Properties) { $held[$property.Name] = [string]$property.Value }
        }
        $candidates = @()
        $closedIds = @{}
        $closedLog = Join-Path $closing 'closed.jsonl'
        if (Test-Path -LiteralPath $closedLog) { foreach ($line in Get-Content -LiteralPath $closedLog) {
            try { foreach ($id in @((ConvertFrom-Json $line).pieces)) { if ($id) { $closedIds[[string]$id] = 1 } } } catch { }
        } }
        foreach ($r in (& $load 'accepted')) {
            if ($closedIds.ContainsKey([string]$r.id)) { continue }
            $mine = @(@($r.files) | Where-Object { $_ } | ForEach-Object { (Norm $_).ToLowerInvariant() })
            $want = @($mine | Where-Object { $dirty.ContainsKey($_) -and -not $open.ContainsKey($_) -and -not $exclude.ContainsKey($_) })
            if (-not $want.Count) { continue }
            if (@($mine | Where-Object { $dirty.ContainsKey($_) -and ($open.ContainsKey($_) -or $exclude.ContainsKey($_)) }).Count) { continue }
            $ok = $true
            if ($r.check) {
                Push-Location -LiteralPath $s.repo
                try {
                    $check = Convert-Check ([string]$r.check)
                    $null = & pwsh -NoProfile -NonInteractive -Command $check 2>&1
                    $ok = ($LASTEXITCODE -eq 0)
                } finally { Pop-Location }
            }
            $why = 'its check fails now'
            if ($ok -and $s.PSObject.Properties['browserGate'] -and $s.browserGate) {
                # A page or UI change is taken only with an accepted browser review.
                $ga = @((Join-Path $PSScriptRoot 'browser-review.py'), 'gate', '--record', (Join-Path $QueueDir "accepted/$($r.id).json"),
                    '--acceptance', (Join-Path $QueueDir "acceptance/$($r.id).json"))
                $browserReceipt = Join-Path $QueueDir "browser/$($r.id).json"
                if (Test-Path -LiteralPath $browserReceipt) { $ga += @('--receipt', $browserReceipt) }
                $gateOut = @(& python @ga 2>&1)
                if ($LASTEXITCODE -ne 0) { $ok = $false; $why = "browser review: $([string]($gateOut | Select-Object -First 1))" }
            }
            $candidates += [pscustomobject]@{ record = $r; want = @($want); ok = $ok; why = $why }
            if (-not $ok) { foreach ($f in $want) { $dropped[$f] = 1 } }
        }
        foreach ($candidate in $candidates) {
            if ($candidate.ok) { continue }
            $id = [string]$candidate.record.id
            if (-not $held.ContainsKey($id) -or $held[$id] -cne [string]$candidate.why) {
                Add-Event "held piece $id`: $($candidate.why); files kept out of the commit: $(($candidate.want | ForEach-Object { $dirty[$_] }) -join ', ')"
            }
            $held[$id] = [string]$candidate.why
        }
        $changed = $true
        while ($changed) {
            $changed = $false
            foreach ($candidate in $candidates) {
                if (-not $candidate.ok) { continue }
                if (@($candidate.want | Where-Object { $dropped.ContainsKey($_) }).Count) {
                    foreach ($f in $candidate.want) {
                        if (-not $dropped.ContainsKey($f)) { $dropped[$f] = 1; $changed = $true }
                    }
                }
            }
        }
        $producerHashes = @{}
        foreach ($candidate in $candidates) {
            if (-not $candidate.ok -or @($candidate.want | Where-Object { $dropped.ContainsKey($_) }).Count) { continue }
            if ($pieces.Count -ge $max) { continue }
            foreach ($f in $candidate.want) { $files[$f] = $dirty[$f] }
            $id = [string]$candidate.record.id
            $held.Remove($id)
            $producerHashes[$id] = (Get-FileHash -LiteralPath (Join-Path $QueueDir "accepted/$id.json") -Algorithm SHA256).Hash.ToLowerInvariant()
            $pieces += $id
            if ($candidate.record.itemId -and $items -notcontains [string]$candidate.record.itemId) { $items += [string]$candidate.record.itemId }
        }
        Save-Json $heldPath $held
        if (-not $files.Count) { "close $queueName : nothing to close"; exit 0 }
        $last = @(Get-ChildItem $closing -Recurse -Filter *.json | Where-Object BaseName -match '^\d{1,6}$' | ForEach-Object { [int]$_.BaseName } | Sort-Object) | Select-Object -Last 1
        $n = 1 + [int]$last
        $message = "queue: $($pieces.Count) reviewed pieces, $($files.Count) files" + $(if ($items.Count) { " ($($items -join ', '))" }) + "`n`nPieces: $($pieces -join ', ')`n"
        if ($s.commitTrailer) { $message += "`n$($s.commitTrailer)`n" }
        $ticketPath = Join-Path $closing "open\$n.json"
        Save-Json $ticketPath ([ordered]@{ n = $n; queue = $queueName; repo = $s.repo; branch = $s.branch; remote = $s.remote; settings = $Settings
                files = @($files.Values); producerHashes = $producerHashes; pieces = $pieces; itemIds = $items; message = $message; sha = ''; stage = 'staged'; pushWorker = ''; verifyWorker = ''
                at = (Get-Date).ToUniversalTime().ToString('s') + 'Z' })
    }

    $t = Read-Json $ticketPath
    if (-not $t.PSObject.Properties['work']) { $t | Add-Member -NotePropertyName work -NotePropertyValue (Join-Path $closing 'work'); Save-Json $ticketPath $t }
    $null = New-Item -ItemType Directory -Force (Join-Path $t.work '.closing')
    function Invoke-Stage([string]$Stage, [string[]]$Bar) {
        $out = @($s.out | Where-Object { $_ })
        if ($s.stageRunner -ieq 'direct') {
            $directLog = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.direct.log")
            & pwsh @('-NoProfile', '-NonInteractive', '-File', $self, '-Step', $Stage, '-Ticket', $ticketPath) *> $directLog
            $directCode = $LASTEXITCODE
            if ($directCode -eq 0) {
                & pwsh @('-NoProfile', '-NonInteractive', '-File', $self, '-Step', "check-$Stage", '-Ticket', $ticketPath) *>> $directLog
                $directCode = $LASTEXITCODE
            }
            if ($directCode -eq 0) { return 'direct' }
            Add-Event "ticket $($t.n) $Stage direct failed (exit $directCode)"
            return ''
        }
        foreach ($not in @(($Bar -join ','), '')) {
            while ($true) {
                $ra = @('-NoProfile', '-File', $RouteScript, '-Stage', $Stage, '-Kind', 'default', '-ConfigPath', $Settings)
                if ($out.Count) { $ra += @('-Out', ($out -join ',')) }
                if ($not) { $ra += @('-Not', $not) }
                $reply = & pwsh @ra
                if ($LASTEXITCODE -ne 0) { break }
                $route = $reply | ConvertFrom-Json
                $receipt = ".closing/$($t.n).$Stage.txt"
                Remove-Item -LiteralPath (Join-Path $t.work $receipt) -ErrorAction SilentlyContinue -Confirm:$false
                $word = if ($Stage -eq 'push') { 'PUSHED' } else { 'VERIFIED' }
                $StageWaitSeconds = if ($s.stageWaitSeconds) { [int]$s.stageWaitSeconds } else { 600 }
                # Some workers may only start a command through their own hidden-process runner, which takes a request file: hand them one.
                $stamp = (Get-Date).ToUniversalTime().ToString('HHmmss')
                $req = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.$($route.worker).$stamp.request.json")
                $evidence = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.$($route.worker).$stamp.evidence")
                Save-Json $req ([ordered]@{ executable = (Get-Command pwsh).Source; arguments = @('-NoProfile', '-File', $self, '-Step', $Stage, '-Ticket', $ticketPath)
                        working_directory = $t.repo; evidence_directory = $evidence })
                # That runner refuses an evidence folder that already exists, so a second try needs a request of its own.
                $req2 = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.$($route.worker).$stamp.retry.request.json")
                $evidence2 = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.$($route.worker).$stamp.retry.evidence")
                Save-Json $req2 ([ordered]@{ executable = (Get-Command pwsh).Source; arguments = @('-NoProfile', '-File', $self, '-Step', $Stage, '-Ticket', $ticketPath)
                        working_directory = $t.repo; evidence_directory = $evidence2 })
                $brief = "You are the $Stage agent for closing ticket $($t.n). Run exactly this one command and read its output:`n`n    pwsh -NoProfile -File $self -Step $Stage -Ticket $ticketPath`n`nIf your own rules say a command must go through a hidden-process runner that takes a request file, the request file for this exact command is ready: $req (fields executable, arguments, working_directory, evidence_directory). Pass it to your runner; the command's output is then also in stdout.txt inside $evidence. Do not write a request file of your own.`n`nThe command can take several minutes (it waits for a lock, then talks to a remote). Start it once and wait for it to end in that same call: give the call a wait of at least $StageWaitSeconds seconds. If the call comes back while the command is still running, keep waiting on that same process; never start the command again while it may still be running. Only if it has ended, printed nothing and that evidence folder is still empty did it not run: then pass the second request file $req2 to the runner, once (its output goes to $evidence2). Never pass the same request file twice.`n`nThe command itself writes the receipt file $receipt in your working folder when it succeeds (first line starts with $word). Do not write or edit that file yourself. If the output starts with FAILED, report it. Run no other git command, change no other file, and do not try to repair a FAILED result: report it.`n"
                $bf = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.brief.md")
                [IO.File]::WriteAllText($bf, $brief, $utf8)
                $log = [IO.Path]::ChangeExtension($ticketPath, ".$Stage.$($route.worker).log")
                $pa = @('-NoProfile', '-File', $PieceScript, '-To', $route.worker, '-Model', $route.model, '-Effort', $route.effort, '-Dir', $t.work, '-Files', $receipt,
                    '-Check', "pwsh -NoProfile -File $self -Step check-$Stage -Ticket $ticketPath", '-BriefFile', $bf,
                    '-NoAutoRetry')   # a failed stage gets a fresh request from the next route, never a 'fix your file' turn: the receipt is not the worker's to write
                if (@($t.itemIds).Count) { $pa += @('-ItemId', [string]@($t.itemIds)[0]) }
                & pwsh @pa *> $log
                if ($LASTEXITCODE -eq 0) { return [string]$route.worker }
                Add-Event "ticket $($t.n) $Stage by $($route.worker) failed (gate exit $LASTEXITCODE); trying the next route"
                $out += [string]$route.worker
            }
        }
        return ''
    }
    function Stop-Stuck([string]$Why) {
        Add-Event "ticket $($t.n) STUCK at ${Why}: every route failed; needs the lead"
        Move-Item -LiteralPath $ticketPath -Destination (Join-Path $closing "stuck\$($t.n).json") -Force
        "close $queueName : ticket $($t.n) stuck at $Why"; exit 1
    }

    if ($t.stage -eq 'staged') {
        $w = Invoke-Stage 'push' @()
        $t = Read-Json $ticketPath
        if (-not $w) { Stop-Stuck 'push' }
        $t.pushWorker = $w; $t.stage = 'pushed'; Save-Json $ticketPath $t
    }
    if ($t.stage -eq 'pushed') {
        $w = Invoke-Stage 'verify' @($t.pushWorker)
        if (-not $w) { Stop-Stuck 'verify' }
        $t.verifyWorker = $w; $t.stage = 'verified'; Save-Json $ticketPath $t
    }
    foreach ($st in 'push', 'verify') {
        $r = Join-Path $t.work ".closing/$($t.n).$st.txt"
        if (Test-Path -LiteralPath $r) { Move-Item -LiteralPath $r -Destination (Join-Path $closing "closed\$($t.n).$st.txt") -Force }
    }
    Add-Content -LiteralPath (Join-Path $closing 'closed.jsonl') -Value ([ordered]@{ at = (Get-Date).ToUniversalTime().ToString('s') + 'Z'; n = $t.n; sha = $t.sha; branch = $t.branch
            files = @($t.files).Count; pieces = @($t.pieces); itemIds = @($t.itemIds); push = $t.pushWorker; verify = $t.verifyWorker } | ConvertTo-Json -Compress -Depth 4)
    Move-Item -LiteralPath $ticketPath -Destination (Join-Path $closing "closed\$($t.n).json") -Force
    # Cleanup is part of closing: remove each closed piece's folders on the machine that ran it. A failure never fails the tick.
    $removeScript = if ($s.PSObject.Properties['removeCommand'] -and $s.removeCommand) { [string]$s.removeCommand } else { Join-Path $PSScriptRoot 'remote-gate.ps1' }
    foreach ($id in @($t.pieces)) {
        $recordPath = Join-Path $QueueDir "accepted/$id.json"
        if (-not (Test-Path -LiteralPath $recordPath)) { continue }
        $rec = Read-Json $recordPath
        $ran = @($rec.history | Where-Object { $_ }) | Select-Object -Last 1
        $machine = if ($ran -and $ran.PSObject.Properties['machine']) { [string]$ran.machine } elseif ($ran -and "$($ran.slot)" -match '^(.+)-\d+$') { $Matches[1] } else { '' }
        # The remote folder name comes from the local folder: a piece whose local folder is gone is left to the leftovers report.
        if (-not $machine -or -not $rec.dir -or -not $rec.briefFile -or -not (Test-Path -LiteralPath $rec.dir)) { continue }
        $info = [Diagnostics.ProcessStartInfo]::new($(if ($removeScript -like '*.py') { 'python' } else { 'pwsh' }))
        if ($removeScript -notlike '*.py') { foreach ($a in '-NoProfile', '-NonInteractive', '-File') { $info.ArgumentList.Add($a) } }
        foreach ($a in @($removeScript, '-Remove', '-Dir', [string]$rec.dir, '-Files', (@($rec.files) -join ','), '-BriefFile', [string]$rec.briefFile, '-Machine', $machine)) { $info.ArgumentList.Add($a) }
        $info.CreateNoWindow = $true; $info.UseShellExecute = $false
        $proc = [Diagnostics.Process]::Start($info)
        if (-not $proc.WaitForExit(120000)) { $proc.Kill($true) }
        if (-not $proc.HasExited -or $proc.ExitCode -ne 0) { Add-Event "cleanup failed for $id" }
    }
    "close $queueName : ticket $($t.n) closed,$("$($t.sha)        ".Substring(0, 8).Trim()), $(@($t.files).Count) files, push=$($t.pushWorker) verify=$($t.verifyWorker)"
    try { & (Join-Path $PSScriptRoot 'item-close-hook.ps1') -QueueDir $QueueDir -Settings $Settings } catch { }
}
finally { Remove-Item -LiteralPath $lock -ErrorAction SilentlyContinue -Confirm:$false }
