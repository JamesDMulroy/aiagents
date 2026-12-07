#requires -Version 7.0
# remote-run.ps1 - the part of remote-gate.ps1 that runs on the worker machine (Windows).
#
# remote-gate.ps1 copies a job folder here and starts this script with -Job <folder>. The folder holds
# job.json, brief.md and (when there is something new) snap.bundle. This script:
#   1. fetches the snapshot into a mirror of the repository under <root>\mirror
#   2. makes a working tree of the snapshot under <root>\wt\<key> (kept after a failure, so a retry continues in it)
#   3. runs the machine's own gate there
#   4. writes out\out.patch (everything the worker changed), out\gate.out, out\ledger.json and out\result.json
# It decides nothing: the control machine applies the patch and runs the check that counts.
# Exit code: 0 when result.json was written (the gate's own exit code is inside it), 1 otherwise.
[CmdletBinding(PositionalBinding = $false)]
param([Parameter(Mandatory, Position = 0)][string]$Job)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
$out = Join-Path $Job 'out'
$null = New-Item -ItemType Directory -Force $out
function Write-Result {
    param([int]$Code, [string]$Note, [string]$Base = '')
    $r = [ordered]@{ rc = $Code; note = $Note; base = $Base }
    [IO.File]::WriteAllText((Join-Path $out 'result.json'), ($r | ConvertTo-Json -Compress), $utf8)
}
function Invoke-Git {
    param([string[]]$GitArgs, [switch]$Quiet)
    $text = (& git @GitArgs 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -and -not $Quiet) { throw "git $($GitArgs -join ' '): $text" }
    $text
}
function Remove-PieceWorktree {
    param([string]$Key, [string]$Mirror, [string]$Worktree, [string]$BaseFile)
    if ([string]::IsNullOrWhiteSpace($Key) -or $Key -match '[\\/]|\.\.') { throw 'invalid worktree key' }
    if (Test-Path -LiteralPath $Mirror) { $null = Invoke-Git @('-C', $Mirror, 'worktree', 'remove', '--force', $Worktree) -Quiet }
    if (Test-Path -LiteralPath $Worktree) { Remove-Item -LiteralPath $Worktree -Recurse -Force }
    if (Test-Path -LiteralPath $BaseFile) { Remove-Item -LiteralPath $BaseFile -Force }
    if (Test-Path -LiteralPath $Mirror) { $null = Invoke-Git @('-C', $Mirror, 'worktree', 'prune') -Quiet }
    Write-Result 0 'removed'
    exit 0
}
try {
    $j = Get-Content -Raw -LiteralPath (Join-Path $Job 'job.json') | ConvertFrom-Json
    $root = [string]$j.root
    $keepHours = if ($null -ne $j.keepHours) { [int]$j.keepHours } else { 48 }
    $minFreeGB = if ($null -ne $j.minFreeGB) { [double]$j.minFreeGB } else { 2.0 }
    $mirror = Join-Path $root "mirror\$($j.repo).git"
    $wt = Join-Path $root "wt\$($j.key)"
    $baseFile = Join-Path $root "wt\$($j.key).base"
    if ($j.remove) { Remove-PieceWorktree ([string]$j.key) $mirror $wt $baseFile }
    $now = [datetime]::UtcNow
    Set-ItemProperty -LiteralPath $Job -Name LastWriteTimeUtc -Value $now -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $wt -PathType Container) { Set-ItemProperty -LiteralPath $wt -Name LastWriteTimeUtc -Value $now -ErrorAction SilentlyContinue }
    function Clear-OldJobs {
        param([double]$Hours)
        $cutoff = [datetime]::UtcNow.AddHours(-$Hours)
        # Cleanup of old folders never fails the run (a missing .base used to end it with a runner error),
        # and it stops after a minute so a large backlog is cleared over several runs.
        $cleanUntil = [datetime]::UtcNow.AddSeconds(60)
        $jobFull = [IO.Path]::GetFullPath($Job).TrimEnd('\')
        try {
            foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $root 'wt') -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -ne $j.key -and $_.LastWriteTimeUtc -lt $cutoff })) {
                if ([datetime]::UtcNow -gt $cleanUntil) { break }
                try {
                    Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
                    $oldBase = $d.FullName + '.base'
                    if (Test-Path -LiteralPath $oldBase) { Remove-Item -LiteralPath $oldBase -Force -ErrorAction SilentlyContinue }
                } catch { }
            }
            foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $root 'in') -Directory -ErrorAction SilentlyContinue |
                    Where-Object { [IO.Path]::GetFullPath($_.FullName).TrimEnd('\') -ne $jobFull -and $_.LastWriteTimeUtc -lt $cutoff })) {
                if ([datetime]::UtcNow -gt $cleanUntil) { break }
                try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch { }
            }
        } catch { }
    }
    Clear-OldJobs $keepHours
    if ($minFreeGB -gt 0) {
        try {
            $drive = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($root))
            $freeGB = [IO.DriveInfo]::new($drive).AvailableFreeSpace / 1GB
            if ($freeGB -lt $minFreeGB) {
                # Low disk: clear every folder older than the longest run before refusing the piece.
                $runSeconds = if ($j.runSeconds) { [double]$j.runSeconds } else { 3600 }
                $longest = ($runSeconds + [double]$j.checkMinutes * 60 + 600) / 3600
                Clear-OldJobs ([Math]::Min([double]$keepHours, [Math]::Max(1.0, $longest)))
                $freeGB = [IO.DriveInfo]::new($drive).AvailableFreeSpace / 1GB
            }
            if ($freeGB -lt $minFreeGB) {
                Write-Result 4 ("the machine's disk is low: {0:N1} GB free, {1} needed" -f $freeGB, $minFreeGB)
                exit 0
            }
        } catch { }
    }
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'mirror'), (Join-Path $root 'wt')
    if (-not (Test-Path -LiteralPath $mirror)) {
        $null = Invoke-Git @('init', '-q', '--bare', $mirror)
        [IO.File]::WriteAllText((Join-Path $mirror 'info\exclude'), "testResults.xml`ncoverage.xml`n", $utf8)
    }
    $bundle = Join-Path $Job 'snap.bundle'
    if (Test-Path -LiteralPath $bundle) {
        $null = Invoke-Git @('-C', $mirror, 'fetch', '-q', $bundle, "+$($j.snapRef):$($j.snapRef)") -Quiet
        if ($LASTEXITCODE -ne 0) { Write-Result 5 'need-full'; exit 0 }
    }
    $null = Invoke-Git @('-C', $mirror, 'cat-file', '-e', "$($j.snap)^{commit}") -Quiet
    if ($LASTEXITCODE -ne 0) { Write-Result 5 'need-full'; exit 0 }

    # Continue in the kept tree only when it was built on the snapshot sent now; otherwise start again.
    $resume = [bool]$j.session -and (Test-Path -LiteralPath $wt) -and (Test-Path -LiteralPath $baseFile)
    if ($resume -and (Get-Content -Raw -LiteralPath $baseFile).Trim() -ne [string]$j.snap) { $resume = $false }
    if ($resume) { $base = (Get-Content -Raw -LiteralPath $baseFile).Trim() }
    else {
        if (Test-Path -LiteralPath $wt) {
            $null = Invoke-Git @('-C', $mirror, 'worktree', 'remove', '--force', $wt) -Quiet
            Remove-Item -LiteralPath $wt -Recurse -Force -ErrorAction SilentlyContinue
        }
        $null = Invoke-Git @('-C', $mirror, 'worktree', 'prune')
        $null = Invoke-Git @('-C', $mirror, '-c', 'core.autocrlf=false', 'worktree', 'add', '-q', '--detach', $wt, [string]$j.snap)
        $null = Invoke-Git @('-C', $wt, 'config', 'core.autocrlf', 'false') -Quiet
        $base = [string]$j.snap
        [IO.File]::WriteAllText($baseFile, $base, $utf8)
    }

    $workDir = if ($j.rel) { Join-Path $wt ([string]$j.rel) } else { $wt }
    $gateArgs = @('-NoProfile', '-NonInteractive', '-File', [string]$j.gate, '-Dir', $workDir,
        '-Files', (@($j.files) -join ','), '-BriefFile', (Join-Path $Job 'brief.md'))
    if ($j.to) { $gateArgs += '-To', [string]$j.to }
    if ($j.model) { $gateArgs += '-Model', [string]$j.model }
    if ($j.effort) { $gateArgs += '-Effort', [string]$j.effort }
    if ($j.check) { $gateArgs += '-Check', ([string]$j.check).Replace('@WT@', $wt) }
    if ($j.doc -or -not $j.check) { $gateArgs += '-Doc' }
    if ($resume) { $gateArgs += '-Session', [string]$j.session }
    if ($j.minutes) { $gateArgs += '-TimeoutMin', [string]$j.minutes }
    if ($j.checkMinutes) { $gateArgs += '-CheckTimeoutMin', [string]$j.checkMinutes }
    $shell = if ($j.shell) { [string]$j.shell } else { 'pwsh' }
    $started = [datetime]::Now
    & $shell @gateArgs *> (Join-Path $out 'gate.out')
    $rc = $LASTEXITCODE

    $null = Invoke-Git @('-C', $wt, 'add', '-A')
    $null = Invoke-Git @('-C', $wt, 'diff', '--cached', '--binary', "--output=$(Join-Path $out 'out.patch')", $base)

    # The gate's own ledger line for this run, so the control machine can continue the same session.
    $ledger = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
    if (Test-Path -LiteralPath $ledger) {
        $wanted = [IO.Path]::GetFullPath($workDir).TrimEnd('\')
        $line = Get-Content -LiteralPath $ledger -Tail 40 | Where-Object { $_ } | ForEach-Object {
            try { $o = $_ | ConvertFrom-Json; if ($o.dir -and [IO.Path]::GetFullPath([string]$o.dir).TrimEnd('\') -eq $wanted -and [datetime]$o.at -ge $started.AddSeconds(-5)) { $_ } } catch { }
        } | Select-Object -Last 1
        if ($line) { [IO.File]::WriteAllText((Join-Path $out 'ledger.json'), $line, $utf8) }
    }
    # The working tree stays: the check on the control machine may still fail, and the retry continues here.
    # A new run of the same piece without a session replaces it; anything else goes after keepHours (above).
    Write-Result $rc 'ran' $base
    exit 0
} catch {
    try { Write-Result 4 ("runner error: " + $_.Exception.Message) } catch { }
    exit 1
}
