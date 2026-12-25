#requires -Version 7.0
# remote-gate.ps1 - a gate that runs ONE piece on another machine and brings the result back.
#
# Why: every worker slot is a "queue.ps1 work" loop on the control machine, also the slots whose worker sits on
# another machine. So one machine holds the queue, hands out the work, sees every slot and steers everything.
# A slot for another machine is started with -Machine <name>; queue.ps1 then calls this gate instead of piece.ps1.
#
# What one call does:
#   1. takes a snapshot commit of -Dir as it is now (uncommitted changes included; index and files are not touched)
#   2. sends the snapshot (a git bundle, only what the machine does not have yet), the brief and the runner
#   3. the runner on the machine makes a working tree of the snapshot and runs that machine's own gate in it
#   4. the changes come back as a patch; edits outside -Files are left out and reported
#   5. the patch is applied to -Dir and the check runs HERE: this result is the one that counts
#   6. a failed check takes the patch out again; the working tree on the machine is kept, so a retry continues in it
#
# Parameters are the ones of piece.ps1 (queue.ps1 passes them unchanged), plus:
#   -Machine     name of the machine in the settings (default: env AIAGENTS_REMOTE_MACHINE, set by queue.ps1 -Machine)
#   -ConfigPath  settings file (default: env AIAGENTS_MACHINES, else machines.json in the AIAgents folder under
#                LOCALAPPDATA). See config\machines.example.json.
#
# Exit codes are the gate's: 0 pass | 1 failed check, no change or patch did not apply | 2 refused (bad settings,
# no quota on the machine) | 3 stopped at a cap or timed out | 4 worker, transport or runner error.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$To = '', [string]$Model = '', [string]$Effort = '',
    [Parameter(Mandatory)][string]$Dir,
    [Parameter(Mandatory)][string[]]$Files,
    [string]$Check, [switch]$Doc, [string]$Brief, [string]$BriefFile, [string]$Session, [switch]$NoAutoRetry,
    [int]$MaxSteps = 15, [int]$Budget = 500000, [int]$TimeoutMin = 15, [int]$CheckTimeoutMin = 0, [string]$ItemId = '',
    [string]$Machine = $env:AIAGENTS_REMOTE_MACHINE,
    [string]$ConfigPath = $env:AIAGENTS_MACHINES, [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'repository-lease.ps1')

function Stop-Gate { param([int]$Code, [string]$Text) [Console]::Out.WriteLine("remote-gate: $Text"); exit $Code }
function Invoke-Tool {
    # Runs a program hidden, with a time limit. Returns code, out, err. Code -1 means it ran out of time.
    param([string]$Exe, [string[]]$ToolArgs, [string]$WorkDir, [int]$TimeoutSec = 600, [hashtable]$Environment)
    $info = [Diagnostics.ProcessStartInfo]::new($Exe)
    $info.UseShellExecute = $false; $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.RedirectStandardInput = $true
    if ($WorkDir) { $info.WorkingDirectory = $WorkDir }
    foreach ($a in $ToolArgs) { $info.ArgumentList.Add($a) }
    if ($Environment) { foreach ($k in $Environment.Keys) { $info.Environment[$k] = [string]$Environment[$k] } }
    $p = [Diagnostics.Process]::Start($info)
    $p.StandardInput.Close()
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill($true) } catch { }
        return @{ code = -1; out = ''; err = 'ran out of time' }
    }
    $p.WaitForExit()
    @{ code = $p.ExitCode; out = $o.GetAwaiter().GetResult(); err = $e.GetAwaiter().GetResult() }
}
function Invoke-Git {
    param([string[]]$GitArgs, [hashtable]$Environment, [switch]$Quiet)
    $r = Invoke-Tool -Exe 'git' -ToolArgs $GitArgs -Environment $Environment
    if ($r.code -ne 0 -and -not $Quiet) { throw "git $($GitArgs -join ' '): $($r.err.Trim()) $($r.out.Trim())" }
    $script:GitCode = $r.code
    $r.out.Trim()
}
function Get-Hash { param([string]$Text, [int]$Length = 12)
    $b = [Security.Cryptography.SHA1]::HashData([Text.Encoding]::UTF8.GetBytes($Text))
    ([Convert]::ToHexString($b)).ToLowerInvariant().Substring(0, $Length)
}
function Enter-LeaseWait {
    # Waits for the repository lease; other slots hold it only while they apply a patch and run a check.
    param([string]$Path, [int]$Seconds = 1800)
    if (-not $Path) { return $null }
    $until = [datetime]::UtcNow.AddSeconds($Seconds)
    while ($true) {
        $lease = Enter-RepositoryLease -Path $Path
        if ($lease) { return $lease }
        if ([datetime]::UtcNow -gt $until) { throw 'the repository stayed busy' }
        Start-Sleep -Seconds 3
    }
}

# ---- settings ----
if (-not $Machine) { Stop-Gate 2 'no machine named (-Machine or env AIAGENTS_REMOTE_MACHINE)' }
if (-not $ConfigPath) { $ConfigPath = Join-Path $env:LOCALAPPDATA 'AIAgents\machines.json' }
if (-not (Test-Path -LiteralPath $ConfigPath)) { Stop-Gate 2 "settings file not found: $ConfigPath" }
try { $cfg = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json } catch { Stop-Gate 2 "settings file is not JSON: $ConfigPath" }
$mp = if ($cfg.machines) { $cfg.machines.PSObject.Properties[$Machine] } else { $null }
if (-not $mp) { Stop-Gate 2 "Missing setting: machines.$Machine" }
$m = $mp.Value
foreach ($need in 'root', 'gate') { if (-not $m.$need) { Stop-Gate 2 "Missing setting: machines.$Machine.$need" } }
$kind = if ($m.kind) { [string]$m.kind } else { 'windows' }
if ($kind -notin 'windows', 'linux') { Stop-Gate 2 "machines.$Machine.kind must be windows or linux" }
$sshHost = [string]$m.ssh                       # empty: the "machine" is this one (used by the tests)
$root = ([string]$m.root).TrimEnd('/', '\')
$sshOptions = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15') + @($m.sshOptions | Where-Object { $_ })
$connectRetries = if ($null -ne $m.connectRetries) { [int]$m.connectRetries } else { 3 }
$connectRetryDelaySec = if ($null -ne $m.connectRetryDelaySec) { [int]$m.connectRetryDelaySec } else { 20 }
$sshExe = if ($m.sshExe) { [string]$m.sshExe } else { 'ssh' }
$scpExe = if ($m.scpExe) { [string]$m.scpExe } else { 'scp' }
$remoteShell = if ($m.shell) { [string]$m.shell } elseif ($kind -eq 'linux') { 'python3' } else { 'pwsh' }
$runner = if ($kind -eq 'linux') { 'remote-run.py' } else { 'remote-run.ps1' }
# These values are placed inside quoted remote command lines: refuse quote, backtick, dollar,
# semicolon, pipe, ampersand and line-break characters so a settings value can never add a command.
foreach ($pair in @(@('root', $root), @('shell', $remoteShell), @('gate', [string]$m.gate), @('gateShell', [string]$m.gateShell))) {
    if ($pair[1] -match '[''"`$;|&<>
]') { Stop-Gate 2 "machines.$Machine.$($pair[0]) holds a character that is not allowed in a path" }
}

if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $runner))) { Stop-Gate 2 "machines.$Machine.kind=$kind is not available: $runner is not installed" }
$minutes = if ($m.minutes) { [int]$m.minutes } else { $TimeoutMin }
$keepHours = 48
if ($null -ne $m.keepHours -and [string]$m.keepHours -ne '') {
    $parsedKeepHours = 0
    if (-not [int]::TryParse([string]$m.keepHours, [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedKeepHours) -or $parsedKeepHours -lt 1 -or $parsedKeepHours -gt 8760 -or [string]$m.keepHours -notmatch '^\d+$') {
        Stop-Gate 2 "machines.$Machine.keepHours must be a whole number of at least 1"
    }
    $keepHours = $parsedKeepHours
}
if ($keepHours -gt 8760 -or ($keepHours * 60) -le ($minutes + 10)) {
    Stop-Gate 2 "machines.$Machine.keepHours must be longer than the run time"
}
$minFreeGB = 2.0
if ($null -ne $m.minFreeGB -and [string]$m.minFreeGB -ne '') {
    $parsedMinFreeGB = 0.0
    if (-not [double]::TryParse([string]$m.minFreeGB, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsedMinFreeGB) -or [double]::IsNaN($parsedMinFreeGB) -or [double]::IsInfinity($parsedMinFreeGB) -or $parsedMinFreeGB -lt 0) {
        Stop-Gate 2 "machines.$Machine.minFreeGB must be a number of at least 0"
    }
    $minFreeGB = $parsedMinFreeGB
}
# The machine may have its own names for workers and models, or one fixed worker.
$rTo = $To; $rModel = $Model
if ($m.workers -and $To -and $m.workers.PSObject.Properties[$To]) { $rTo = [string]$m.workers.$To }
if ($m.models -and $Model -and $m.models.PSObject.Properties[$Model]) { $rModel = [string]$m.models.$Model }
if ($m.to) { $rTo = [string]$m.to }
if ($m.model) { $rModel = [string]$m.model }

# ---- the piece ----
if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { Stop-Gate 2 "folder not found: $Dir" }
$Dir = (Resolve-Path -LiteralPath $Dir).Path
$Files = @($Files | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $Files.Count) { Stop-Gate 2 'no files named' }
if (-not $BriefFile -and -not $Brief) { Stop-Gate 2 'no brief' }
if ($BriefFile -and -not (Test-Path -LiteralPath $BriefFile)) { Stop-Gate 2 "brief not found: $BriefFile" }
$top = Invoke-Git @('-C', $Dir, 'rev-parse', '--show-toplevel') -Quiet
if ($script:GitCode -ne 0) { Stop-Gate 2 "not a git repository: $Dir" }
$top = [IO.Path]::GetFullPath($top)
$rel = [IO.Path]::GetRelativePath($top, $Dir); if ($rel -eq '.') { $rel = '' }
$relSlash = $rel.Replace('\', '/').Trim('/')
$allowed = @($Files | ForEach-Object { (($relSlash, $_.Replace('\', '/')) | Where-Object { $_ }) -join '/' })
$key = Get-Hash ("$top|" + ($Files -join ',') + "|$BriefFile")
$repo = ((Split-Path $top -Leaf) -replace '[^A-Za-z0-9_.-]', '_') + '-' + (Get-Hash $top.ToLowerInvariant() 8)
$job = Join-Path $env:LOCALAPPDATA "AIAgents\remote-gate\$Machine\$key"
$freshMark = "$job.fresh"
if (Test-Path -LiteralPath $job) { Remove-Item -LiteralPath $job -Recurse -Force }
$null = New-Item -ItemType Directory -Force $job
# Age finds candidates for operator review. It does not authorize deletion.
$oldBefore = [datetime]::UtcNow.AddHours(-$keepHours)
Get-ChildItem -LiteralPath (Split-Path $job -Parent) -Force -ErrorAction SilentlyContinue |
    Where-Object {
        $_.FullName -ne $job -and $_.FullName -ne $freshMark -and $_.LastWriteTimeUtc -lt $oldBefore -and
        -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and ($_.PSIsContainer -or $_.Extension -eq '.fresh')
    } | Select-Object -First 40 | ForEach-Object {
        [Console]::Out.WriteLine("control retention candidate: $($_.FullName)")
    }
$remoteJob = "$root/in/$key"
if ($Remove) {
    $runnerPath = Join-Path $PSScriptRoot $runner
    Copy-Item -LiteralPath $runnerPath -Destination (Join-Path $job $runner)
    $jobData = [ordered]@{ key = $key; root = $root; remove = $true }
    $json = $jobData | ConvertTo-Json
    [IO.File]::WriteAllText((Join-Path $job 'job.json'), $json, $utf8)
    $runSeconds = 600
} else {
$leasePath = Get-RepositoryLeasePath -Directory $Dir
$snapRef = "refs/remote-gate/snap/$key"
$shippedRef = "refs/remote-gate/shipped/$Machine"

# ---- 1. snapshot (under the lease, a second or two) ----
$lease = Enter-LeaseWait $leasePath
try {
    $index = Invoke-Git @('-C', $top, 'rev-parse', '--absolute-git-dir')
    $realIndex = Invoke-Git @('-C', $top, 'rev-parse', '--git-path', 'index')
    if (-not [IO.Path]::IsPathRooted($realIndex)) { $realIndex = Join-Path $top $realIndex }
    $tmpIndex = Join-Path $job 'index.tmp'
    if (Test-Path -LiteralPath $realIndex) { Copy-Item -LiteralPath $realIndex -Destination $tmpIndex }
    $ienv = @{ GIT_INDEX_FILE = $tmpIndex }
    $null = Invoke-Git @('-C', $top, '-c', 'core.autocrlf=false', 'add', '-A') -Environment $ienv
    $tree = Invoke-Git @('-C', $top, 'write-tree') -Environment $ienv
    Remove-Item -LiteralPath $tmpIndex -Force -ErrorAction SilentlyContinue
    $head = Invoke-Git @('-C', $top, 'rev-parse', 'HEAD')
    $headTree = Invoke-Git @('-C', $top, 'rev-parse', 'HEAD^{tree}')
    $snap = if ($tree -eq $headTree) { $head } else {
        Invoke-Git @('-C', $top, '-c', 'user.name=remote-gate', '-c', 'user.email=remote-gate@localhost', 'commit-tree', $tree, '-p', $head, '-m', 'remote gate snapshot')
    }
    $null = Invoke-Git @('-C', $top, 'update-ref', $snapRef, $snap)
} finally { if ($lease) { Exit-RepositoryLease -Lease $lease } }

# ---- 2. send, 3. run ----
if ($BriefFile) { Copy-Item -LiteralPath $BriefFile -Destination (Join-Path $job 'brief.md') }
else { [IO.File]::WriteAllText((Join-Path $job 'brief.md'), $Brief, $utf8) }
Copy-Item -LiteralPath (Join-Path $PSScriptRoot $runner) -Destination (Join-Path $job $runner)
$useSession = if (Test-Path -LiteralPath $freshMark) { '' } else { $Session }
# A check that names files of this repository by full path is pointed at the working tree on the machine.
$rCheck = ''
if ($Check -and -not $Doc -and $m.remoteCheck -ne $false) {
    $rCheck = $Check
    foreach ($form in $top, $top.Replace('\', '/')) { $rCheck = [regex]::Replace($rCheck, [regex]::Escape($form), '@WT@', 'IgnoreCase') }
    if ($rCheck -match '(?i)\b[a-z]:[\\/]' -and $kind -eq 'linux') { $rCheck = '' }
}
# The machine gets the worker time, the check time (5 minutes when none is given) and 10 minutes to move files.
$checkAllow = if ($CheckTimeoutMin -gt 0) { $CheckTimeoutMin } else { 5 }
$runSeconds = ($minutes + $checkAllow + 10) * 60
$jobData = [ordered]@{
    key = $key; repo = $repo; snapRef = $snapRef; snap = $snap; rel = $relSlash; files = @($Files)
    to = $rTo; model = $rModel; effort = $Effort; check = $rCheck; doc = [bool]($Doc -or -not $rCheck)
    session = $useSession; gate = [string]$m.gate; root = $root; minutes = $minutes; shell = [string]$m.gateShell
    user = [string]$m.user; keepHours = $keepHours; minFreeGB = $minFreeGB; checkMinutes = $CheckTimeoutMin; runSeconds = $runSeconds
}
# machines.<name>.env: settings handed to the machine's gate as environment variables (Linux machines).
if ($m.env) { $jobData.env = $m.env }
[IO.File]::WriteAllText((Join-Path $job 'job.json'), ($jobData | ConvertTo-Json -Depth 5), $utf8)
}

function Send-AndRun {
    param([bool]$Full)
    $bundle = Join-Path $job 'snap.bundle'
    if (-not $Remove) {
        Remove-Item -LiteralPath $bundle -Force -ErrorAction SilentlyContinue
        $bundleArgs = @('-C', $top, 'bundle', 'create', $bundle, $snapRef)
        $null = Invoke-Git @('-C', $top, 'rev-parse', '-q', '--verify', $shippedRef) -Quiet
        if (-not $Full -and $script:GitCode -eq 0) { $bundleArgs += "^$shippedRef" }
        $null = Invoke-Git $bundleArgs -Quiet
        if ($script:GitCode -ne 0) { Remove-Item -LiteralPath $bundle -Force -ErrorAction SilentlyContinue }
    }
    $outDir = Join-Path $job 'out'
    if (Test-Path -LiteralPath $outDir) { Remove-Item -LiteralPath $outDir -Recurse -Force }
    if (-not $sshHost) {
        $inDir = Join-Path $root 'in'; $null = New-Item -ItemType Directory -Force $inDir
        $there = Join-Path $inDir $key
        if (Test-Path -LiteralPath $there) { Remove-Item -LiteralPath $there -Recurse -Force }
        Copy-Item -LiteralPath $job -Destination $there -Recurse
        $run = if ($kind -eq 'linux') { Invoke-Tool -Exe $remoteShell -ToolArgs @((Join-Path $there $runner), $there) -TimeoutSec $runSeconds }
        else { Invoke-Tool -Exe $remoteShell -ToolArgs @('-NoProfile', '-NonInteractive', '-File', (Join-Path $there $runner), '-Job', $there) -TimeoutSec $runSeconds }
        if ($run.code -eq -1) { return @{ rc = 3; note = 'the machine ran out of time' } }
        if (Test-Path -LiteralPath (Join-Path $there 'out')) { Copy-Item -LiteralPath (Join-Path $there 'out') -Destination $outDir -Recurse }
    } else {
        # Script overrides need an explicit interpreter, never a file association.
        $sshToolOptions = $sshOptions; $scpToolOptions = $sshOptions
        if ([IO.Path]::GetExtension($sshExe) -eq '.ps1') {
            $sshToolOptions = @('-NoProfile', '-NonInteractive', '-File', $sshExe) + $sshOptions
            $sshExe = Join-Path $PSHOME 'pwsh.exe'
        }
        if ([IO.Path]::GetExtension($scpExe) -eq '.ps1') {
            $scpToolOptions = @('-NoProfile', '-NonInteractive', '-File', $scpExe) + $sshOptions
            $scpExe = Join-Path $PSHOME 'pwsh.exe'
        }
        $prep = if ($kind -eq 'linux') { "rm -rf '$remoteJob'; mkdir -p '$root/in'" }
        else { "powershell -NoProfile -Command `"Remove-Item -Recurse -Force '$remoteJob' -ErrorAction Ignore; if (Test-Path -LiteralPath '$remoteJob') { exit 3 }; New-Item -ItemType Directory -Force -Path '$root/in' | Out-Null`"" }
        for ($attempt = 1; ; $attempt++) {
            $r = Invoke-Tool -Exe $sshExe -ToolArgs ($sshToolOptions + @($sshHost, $prep)) -TimeoutSec 60
            if ($r.code -eq 3) {
                if ($attempt -ge $connectRetries) { return @{ rc = 4; note = "the previous run of this piece is still active on the machine (after $attempt tries)" } }
                [Console]::Out.WriteLine("remote-gate: the previous run is still active on the machine (try $attempt of $connectRetries), waiting $connectRetryDelaySec s")
                Start-Sleep -Seconds $connectRetryDelaySec
                continue
            }
            $failure = 'cannot reach the machine'
            if ($r.code -eq 0) {
                $r = Invoke-Tool -Exe $scpExe -ToolArgs ($scpToolOptions + @('-q', '-r', $job, "${sshHost}:$remoteJob")) -TimeoutSec 600
                $failure = 'cannot send the job'
            }
            if ($r.code -eq 0) { break }
            if ($attempt -ge $connectRetries) { return @{ rc = 4; note = "${failure}: $($r.err.Trim()) (after $attempt tries)" } }
            [Console]::Out.WriteLine("remote-gate: $failure (try $attempt of $connectRetries), waiting $connectRetryDelaySec s")
            Start-Sleep -Seconds $connectRetryDelaySec
        }
        $cmd = if ($kind -eq 'linux') { "$remoteShell '$remoteJob/$runner' '$remoteJob'" }
        else { "powershell -NoProfile -Command `"& '$remoteShell' -NoProfile -NonInteractive -ExecutionPolicy Bypass -File '$remoteJob/$runner' -Job '$remoteJob'; exit `$LASTEXITCODE`"" }
        $run = Invoke-Tool -Exe $sshExe -ToolArgs ($sshToolOptions + @($sshHost, $cmd)) -TimeoutSec $runSeconds
        if ($run.code -eq -1) { return @{ rc = 3; note = 'the machine ran out of time' } }
        for ($attempt = 1; ; $attempt++) {
            $r = Invoke-Tool -Exe $scpExe -ToolArgs ($scpToolOptions + @('-q', '-r', "${sshHost}:$remoteJob/out", $outDir)) -TimeoutSec 600
            if ($r.code -eq 0) { break }
            if ($attempt -ge $connectRetries) { return @{ rc = 4; note = "no result came back: $($r.err.Trim()) $($run.err.Trim()) (after $attempt tries)" } }
            [Console]::Out.WriteLine("remote-gate: no result came back (try $attempt of $connectRetries), waiting $connectRetryDelaySec s")
            Start-Sleep -Seconds $connectRetryDelaySec
        }
    }
    $report = Join-Path $outDir 'retention.txt'
    if (Test-Path -LiteralPath $report -PathType Leaf) {
        Get-Content -LiteralPath $report -TotalCount 40 | ForEach-Object {
            [Console]::Out.WriteLine("remote retention candidate: $_")
        }
    }
    $resultFile = Join-Path $outDir 'result.json'
    if (-not (Test-Path -LiteralPath $resultFile)) { return @{ rc = 4; note = "the runner wrote no result: $($run.err.Trim()) $($run.out.Trim())" } }
    try { $res = Get-Content -Raw -LiteralPath $resultFile | ConvertFrom-Json; return @{ rc = [int]$res.rc; note = [string]$res.note } }
    catch { return @{ rc = 4; note = 'the result that came back cannot be read' } }
}
$res = Send-AndRun $false
if ($Remove) {
    if ($res.rc -ne 0) { Stop-Gate 4 'could not remove remote piece' }
    try {
        if (-not $sshHost) {
            Remove-Item -LiteralPath $remoteJob -Recurse -Force -ErrorAction SilentlyContinue
            foreach ($dir in (Join-Path $root 'in'), (Join-Path $root 'wt'), $root) {
                if ((Test-Path -LiteralPath $dir -PathType Container) -and
                    -not (Get-ChildItem -LiteralPath $dir -Force | Select-Object -First 1)) {
                    Remove-Item -LiteralPath $dir -Force
                }
            }
        } else {
            $sq = [string][char]39; $dq = [string][char]34
            $quoted = $remoteJob.Replace($sq, ($sq + $dq + $sq + $dq + $sq))
            $cmd = if ($kind -eq 'linux') { "rm -rf -- '$quoted'" } else {
                $winPath = $remoteJob.Replace($sq, ($sq + $sq))
                "Remove-Item -LiteralPath '$winPath' -Recurse -Force -ErrorAction SilentlyContinue"
            }
            $r = Invoke-Tool -Exe $sshExe -ToolArgs ($sshOptions + @($sshHost, $cmd)) -TimeoutSec 60
            if ($r.code -ne 0) { Stop-Gate 4 'could not remove remote piece' }
        }
        Remove-Item -LiteralPath $job -Recurse -Force -ErrorAction SilentlyContinue
        $machineJob = Split-Path $job -Parent
        if ((Test-Path -LiteralPath $machineJob -PathType Container) -and
            -not (Get-ChildItem -LiteralPath $machineJob -Force | Select-Object -First 1)) {
            Remove-Item -LiteralPath $machineJob -Force
        }
    } catch { Stop-Gate 4 'could not remove remote piece' }
    Stop-Gate 0 "removed $key"
}
if ($res.rc -eq 5) { $res = Send-AndRun $true }
if ($res.rc -eq 5) { Stop-Gate 4 'the machine cannot read the snapshot' }
if ($res.note -eq 'ran') { $null = Invoke-Git @('-C', $top, 'update-ref', $shippedRef, $snap) -Quiet }
Remove-Item -LiteralPath $freshMark -Force -ErrorAction SilentlyContinue

$outDir = Join-Path $job 'out'
$gateOut = Join-Path $outDir 'gate.out'
[Console]::Out.WriteLine("remote-gate: machine=$Machine to=$rTo model=$rModel effort=$Effort key=$key rc=$($res.rc) $($res.note)")
if (Test-Path -LiteralPath $gateOut) { Get-Content -LiteralPath $gateOut -Tail 150 | ForEach-Object { [Console]::Out.WriteLine($_) } }

# The ledger line of the machine's gate, with this machine's folder, so use counts and session resume work here.
$ledgerIn = Join-Path $outDir 'ledger.json'
$entry = $null
if (Test-Path -LiteralPath $ledgerIn) { try { $entry = Get-Content -Raw -LiteralPath $ledgerIn | ConvertFrom-Json -AsHashtable } catch { } }
if (-not $entry) { $entry = @{ at = (Get-Date).ToString('o'); to = $rTo; model = $rModel; effort = $Effort; files = @($Files) } }
$entry.dir = $Dir; $entry.machine = $Machine; $entry.askedTo = $To; $entry.askedModel = $Model
function Write-Ledger { param([string]$Result)
    $entry.result = $Result
    try { [IO.File]::AppendAllText((Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'), (($entry | ConvertTo-Json -Compress -Depth 6) + "`n"), $utf8) } catch { }
}
if ($res.rc -notin 0, 1) {
    # Only the gate's own codes go back to the caller; anything else (a missing gate script, a crash) is a worker error.
    $back = if ($res.rc -in 2, 3, 4) { $res.rc } else { 4 }
    Write-Ledger "remote-$($res.rc)"; Stop-Gate $back "the machine's gate ended with $($res.rc) ($($res.note))"
}

# ---- 4. the patch ----
$patch = Join-Path $outDir 'out.patch'
if (-not (Test-Path -LiteralPath $patch) -or (Get-Item -LiteralPath $patch).Length -eq 0) {
    Write-Ledger 'no-change'; Stop-Gate 1 'no change came back'
}
$touched = @((Invoke-Git @('-C', $top, 'apply', '--numstat', $patch)) -split "`n" | ForEach-Object { ($_ -split "`t", 3)[2] } | Where-Object { $_ } | ForEach-Object { $_.Trim().Trim('"') })
$outside = @($touched | Where-Object { $allowed -notcontains $_ })
$inside = @($touched | Where-Object { $allowed -contains $_ })
if ($outside.Count) { [Console]::Out.WriteLine("--- WARNING: edits outside -Files were left out: $($outside -join ', ')") }
if (-not $inside.Count) { Write-Ledger 'no-change'; Stop-Gate 1 'no change to the named files came back' }
$applyArgs = @('-C', $top, 'apply', '--whitespace=nowarn') + @($inside | ForEach-Object { "--include=$_" })

# ---- 5. apply and check here (under the lease) ----
$lease = Enter-LeaseWait $leasePath
try {
    $null = Invoke-Git ($applyArgs + $patch) -Quiet
    if ($script:GitCode -ne 0) {
        [IO.File]::WriteAllText($freshMark, 'patch did not apply', $utf8)
        Write-Ledger 'apply-failed'
        Stop-Gate 1 'the patch does not apply to the folder as it is now; the next try starts from a new snapshot'
    }
    if ($Doc -or -not $Check) { Write-Ledger 'pass'; Stop-Gate 0 "pass (no check): $($inside -join ', ')" }
    # machines.<name>.controlCheck false: a check that passed on the machine is not run again here
    # (a check that only runs on that machine's system, or a control machine that runs no test suites).
    if ($rCheck -and $m.controlCheck -eq $false) {
        if ($res.rc -eq 0) { Write-Ledger 'pass'; Stop-Gate 0 "pass (checked on the machine): $($inside -join ', ')" }
        $null = Invoke-Git ($applyArgs + @('-R', $patch)) -Quiet
        if ($script:GitCode -ne 0) { [Console]::Out.WriteLine('--- WARNING: the failed patch could not be taken out again; look at the folder') }
        Write-Ledger 'fail'
        Stop-Gate 1 "check did not pass on the machine (gate code $($res.rc)); the change was taken out again"
    }
    try { $c = Invoke-Tool -Exe 'pwsh' -ToolArgs @('-NoProfile', '-NonInteractive', '-Command', $Check) -WorkDir $Dir -TimeoutSec 1800 }
    catch { $c = @{ code = 4; out = ''; err = "the check could not be started: $($_.Exception.Message)" } }
    [Console]::Out.WriteLine('--- check on the control machine')
    (($c.out + "`n" + $c.err) -split "`r?`n" | Where-Object { $_ } | Select-Object -Last 60) | ForEach-Object { [Console]::Out.WriteLine($_) }
    if ($c.code -eq 0) { Write-Ledger 'pass'; Stop-Gate 0 "pass: $($inside -join ', ')" }
    $null = Invoke-Git ($applyArgs + @('-R', $patch)) -Quiet
    if ($script:GitCode -ne 0) { [Console]::Out.WriteLine('--- WARNING: the failed patch could not be taken out again; look at the folder') }
    Write-Ledger 'fail'
    Stop-Gate 1 "check failed here (exit $($c.code)); the change was taken out again"
} finally { if ($lease) { Exit-RepositoryLease -Lease $lease } }
