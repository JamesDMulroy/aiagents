#requires -Version 7.0
# Tests of bin/remote-gate.ps1 with the local transport (ssh empty) and a fake gate, so no network is needed.
Describe 'remote-gate' {
    BeforeAll {
        $script:Gate = Join-Path $PSScriptRoot '..\bin\remote-gate.ps1'
        $script:Runner = Join-Path $PSScriptRoot '..\bin\remote-run.ps1'
        $script:OldLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $null = New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'AIAgents')
        $script:Ledger = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
        # The fake gate does what the brief says: every line "SET file=text" writes that file in -Dir.
        $script:Fake = Join-Path $TestDrive 'fake-gate.ps1'
        Set-Content -LiteralPath $script:Fake -Value @'
param([string]$To, [string]$Model, [string]$Effort, [string]$Dir, [string[]]$Files, [string]$Check, [switch]$Doc,
    [string]$BriefFile, [string]$Session, [int]$TimeoutMin, [int]$CheckTimeoutMin)
"fake gate to=$To model=$Model effort=$Effort session=[$Session] doc=$Doc checkmin=$CheckTimeoutMin"
foreach ($line in Get-Content -LiteralPath $BriefFile) {
    if ($line -match '^SET (.+?)=(.*)$') { [IO.File]::WriteAllText((Join-Path $Dir $Matches[1]), $Matches[2] + "`n") }
    if ($line -match '^ADD (.+?)=(.*)$') { [IO.File]::AppendAllText((Join-Path $Dir $Matches[1]), $Matches[2] + "`n") }
    if ($line -match '^EXIT (\d+)$') { exit [int]$Matches[1] }
}
exit 0
'@
        $script:Count = 0
        function New-Case {
            # A new repository with one committed file, a settings file and a brief. Returns the paths.
            param([string[]]$BriefLines, [hashtable]$Extra = @{})
            $script:Count++
            $base = Join-Path $TestDrive "case$($script:Count)"
            $repo = Join-Path $base 'repo'
            $null = New-Item -ItemType Directory -Force $repo
            [IO.File]::WriteAllText((Join-Path $repo 'a.txt'), "one`n")
            [IO.File]::WriteAllText((Join-Path $repo 'b.txt'), "bee`n")
            $null = git -C $repo init -q 2>&1
            $null = git -C $repo config core.autocrlf false
            $null = git -C $repo -c user.name=t -c user.email=t@localhost add -A 2>&1
            $null = git -C $repo -c user.name=t -c user.email=t@localhost commit -q -m first 2>&1
            $machine = @{ ssh = ''; kind = 'windows'; root = (Join-Path $base 'remote'); gate = $script:Fake }
            foreach ($k in $Extra.Keys) { $machine[$k] = $Extra[$k] }
            $cfg = Join-Path $base 'machines.json'
            @{ machines = @{ 'box-a' = $machine } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $cfg
            $brief = Join-Path $base 'brief.md'
            Set-Content -LiteralPath $brief -Value $BriefLines
            @{ repo = $repo; cfg = $cfg; brief = $brief; base = $base }
        }
        function Invoke-Gate {
            param([hashtable]$Case, [string]$Files = 'a.txt', [string]$Check = 'exit 0', [string]$Machine = 'box-a', [string[]]$More = @())
            $text = (& pwsh -NoProfile -NonInteractive -File $script:Gate -To worker-a -Model model-a -Effort low -Dir $Case.repo -Files $Files -Check $Check -BriefFile $Case.brief -Machine $Machine -ConfigPath $Case.cfg @More 2>&1 | Out-String)
            @{ code = $LASTEXITCODE; text = $text }
        }
    }
    AfterAll { $env:LOCALAPPDATA = $script:OldLocal }

    It 'brings the change back and passes when the check passes here' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $run = Invoke-Gate $c -Check "if ((Get-Content a.txt -Raw).Trim() -ne 'two') { exit 1 }"
        $run.text | Should -Match 'pass'
        $run.code | Should -Be 0
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'two'
    }
    It 'leaves the index and the commit of the folder alone' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $head = git -C $c.repo rev-parse HEAD
        $null = Invoke-Gate $c
        git -C $c.repo rev-parse HEAD | Should -Be $head
        (git -C $c.repo diff --cached --name-only | Out-String).Trim() | Should -BeNullOrEmpty
    }
    It 'takes the change out again when the check fails here' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $run = Invoke-Gate $c -Check 'exit 7'
        $run.code | Should -Be 1
        $run.text | Should -Match 'check failed here'
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'one'
    }
    It 'trusts the check on the machine when controlCheck is false' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ controlCheck = $false }
        $run = Invoke-Gate $c -Check 'exit 7'
        $run.code | Should -Be 0
        $run.text | Should -Match 'pass \(checked on the machine\)'
        $run.text | Should -Not -Match 'check on the control machine'
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'two'
    }
    It 'fails with controlCheck false when the check did not pass on the machine' {
        $c = New-Case -BriefLines 'SET a.txt=two', 'EXIT 1' -Extra @{ controlCheck = $false }
        $run = Invoke-Gate $c -Check 'exit 0'
        $run.code | Should -Be 1
        $run.text | Should -Match 'check did not pass on the machine'
        $run.text | Should -Not -Match 'pass \(checked on the machine\)'
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'one'
        (Get-Content -LiteralPath $script:Ledger | Select-Object -Last 1 | ConvertFrom-Json).result | Should -Be 'fail'
    }
    It 'still checks here with controlCheck false when the machine ran no check' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ controlCheck = $false; remoteCheck = $false }
        $run = Invoke-Gate $c -Check 'exit 7'
        $run.code | Should -Be 1
        $run.text | Should -Match 'check failed here'
    }
    It 'sends uncommitted changes of the folder along' {
        $c = New-Case -BriefLines 'ADD a.txt=three'
        [IO.File]::WriteAllText((Join-Path $c.repo 'a.txt'), "one`nlocal`n")
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        (Get-Content (Join-Path $c.repo 'a.txt')) -join ',' | Should -Be 'one,local,three'
    }
    It 'leaves out edits outside the named files and says so' {
        $c = New-Case -BriefLines 'SET a.txt=two', 'SET b.txt=changed'
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        $run.text | Should -Match 'WARNING: edits outside -Files were left out: b.txt'
        (Get-Content -Raw (Join-Path $c.repo 'b.txt')).Trim() | Should -Be 'bee'
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'two'
    }
    It 'brings back a new file' {
        $c = New-Case -BriefLines 'SET new.txt=fresh'
        $run = Invoke-Gate $c -Files 'new.txt'
        $run.code | Should -Be 0
        (Get-Content -Raw (Join-Path $c.repo 'new.txt')).Trim() | Should -Be 'fresh'
    }
    It 'ends with 1 when nothing changed' {
        $c = New-Case -BriefLines 'nothing to do'
        $run = Invoke-Gate $c
        $run.code | Should -Be 1
        $run.text | Should -Match 'no change'
    }
    It 'hands on the exit code of the machine''s gate when it refuses' {
        $c = New-Case -BriefLines 'EXIT 2'
        (Invoke-Gate $c).code | Should -Be 2
    }
    It 'hands on a stop at a cap' {
        $c = New-Case -BriefLines 'EXIT 3'
        (Invoke-Gate $c).code | Should -Be 3
    }
    It 'uses the fixed worker and model of the machine' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ to = 'worker-b'; model = 'model-b' }
        $run = Invoke-Gate $c
        $run.text | Should -Match 'fake gate to=worker-b model=model-b effort=low'
    }
    It 'hands the check time limit on to the machine''s gate' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        (Invoke-Gate $c -More @('-CheckTimeoutMin', '12')).text | Should -Match 'checkmin=12'
        (Invoke-Gate (New-Case -BriefLines 'SET a.txt=two')).text | Should -Match 'checkmin=0'
    }
    It 'gives the machine the worker time, the check time and ten minutes' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $null = Invoke-Gate $c -More @('-TimeoutMin', '15', '-CheckTimeoutMin', '20')
        $job = Get-ChildItem (Join-Path $c.base 'remote\in') -Directory | Select-Object -First 1
        (Get-Content -Raw (Join-Path $job.FullName 'job.json') | ConvertFrom-Json).runSeconds | Should -Be 2700
    }
    It 'translates worker names with the workers table' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ workers = @{ 'worker-a' = 'account-1' } }
        (Invoke-Gate $c).text | Should -Match 'fake gate to=account-1 model=model-a'
    }
    It 'points a check with full paths at the working tree on the machine' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $marker = Join-Path $c.base 'seen.txt'
        $null = Invoke-Gate $c -Check "Set-Content -LiteralPath '$marker' -Value ok; if (-not (Test-Path '$($c.repo)\a.txt')) { exit 1 }"
        Test-Path $marker | Should -BeTrue
    }
    It 'continues in the kept working tree after a failed check' {
        $c = New-Case -BriefLines 'ADD a.txt=more'
        $first = Invoke-Gate $c -Check 'exit 1'
        $first.code | Should -Be 1
        $second = Invoke-Gate $c -More @('-Session', 'abc')
        $second.text | Should -Match 'session=\[abc\]'
        $second.code | Should -Be 0
        (Get-Content (Join-Path $c.repo 'a.txt')) -join ',' | Should -Be 'one,more,more'
    }
    It 'starts fresh without a session' {
        $c = New-Case -BriefLines 'ADD a.txt=more'
        $null = Invoke-Gate $c -Check 'exit 1'
        $second = Invoke-Gate $c
        $second.code | Should -Be 0
        (Get-Content (Join-Path $c.repo 'a.txt')) -join ',' | Should -Be 'one,more'
    }
    It 'starts again from the folder as it is now when the folder changed' {
        $c = New-Case -BriefLines 'ADD a.txt=more'
        $null = Invoke-Gate $c -Check 'exit 1'
        Set-Content -LiteralPath (Join-Path $c.repo 'a.txt') -Value 'new'
        $second = Invoke-Gate $c -More @('-Session', 'abc')
        $second.code | Should -Be 0
        $second.text | Should -Match 'session=\[\]'
        (Get-Content (Join-Path $c.repo 'a.txt')) -join ',' | Should -Be 'new,more'
    }
    It 'writes a ledger line with the machine and the folder here' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $null = Invoke-Gate $c
        $last = Get-Content -LiteralPath $script:Ledger -Tail 1 | ConvertFrom-Json
        $last.machine | Should -Be 'box-a'
        $last.result | Should -Be 'pass'
        $last.dir | Should -Be (Resolve-Path $c.repo).Path
    }
    It 'refuses an unknown machine' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $run = Invoke-Gate $c -Machine 'box-z'
        $run.code | Should -Be 2
        $run.text | Should -Match 'Missing setting: machines.box-z'
    }
    It 'refuses a settings path that holds a quote or a command character' {
        foreach ($bad in "C:/x'; calc; '", 'C:/x$(calc)', 'C:/x|calc') {
            $c = New-Case -BriefLines 'SET a.txt=two'
            $j = Get-Content -LiteralPath $c.cfg -Raw | ConvertFrom-Json
            $j.machines.'box-a'.root = $bad
            $j | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $c.cfg
            $run = Invoke-Gate $c
            $run.code | Should -Be 2
            $run.text | Should -Match 'machines.box-a.root holds a character that is not allowed'
        }
    }
    It 'refuses a missing settings file' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        Remove-Item -LiteralPath $c.cfg
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $run.text | Should -Match 'settings file not found'
    }
    It 'refuses a folder that is not a repository' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $plain = Join-Path $c.base 'plain'; $null = New-Item -ItemType Directory $plain
        $c.repo = $plain
        $savedCeiling = $env:GIT_CEILING_DIRECTORIES
        try {
            # The H26 runner keeps TEMP inside its pinned checkout. Stop Git discovery at
            # this fixture so the test remains a non-repository even under that checkout.
            $env:GIT_CEILING_DIRECTORIES = Split-Path $plain -Parent
            (Invoke-Gate $c).code | Should -Be 2
        } finally {
            if ($null -eq $savedCeiling) { Remove-Item Env:GIT_CEILING_DIRECTORIES -ErrorAction SilentlyContinue }
            else { $env:GIT_CEILING_DIRECTORIES = $savedCeiling }
        }
    }
    It 'reports old remote input folders and preserves both ages' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $in = Join-Path $c.base 'remote\in'
        $old = Join-Path $in 'old'; $fresh = Join-Path $in 'fresh'
        $null = New-Item -ItemType Directory -Force $old, $fresh
        (Get-Item $old).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3)
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        Test-Path $old | Should -BeTrue
        $run.text | Should -Match 'remote retention candidate:'
        Test-Path $fresh | Should -BeTrue
    }
    It 'keeps a three-day-old input folder when keepHours is 100' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 100 }
        $old = Join-Path $c.base 'remote\in\old'
        $null = New-Item -ItemType Directory -Force $old
        (Get-Item $old).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3)
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        Test-Path $old | Should -BeTrue
        $run.text | Should -Not -Match 'remote retention candidate:'
    }
    It 'reports an old working tree using keepHours' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 2 }
        $old = Join-Path $c.base 'remote\wt\old'
        $null = New-Item -ItemType Directory -Force $old
        (Get-Item $old).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3)
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        Test-Path $old | Should -BeTrue
        $run.text | Should -Match 'remote retention candidate:'
    }
    It 'preserves unregistered old working trees and base files' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 2 }
        $olds = 'old1', 'old2', 'old3' | ForEach-Object { Join-Path $c.base "remote\wt\$_" }
        foreach ($o in $olds) { $null = New-Item -ItemType Directory -Force $o; (Get-Item $o).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3) }
        [IO.File]::WriteAllText($olds[2] + '.base', 'x')
        $run = Invoke-Gate $c
        $run.code | Should -Be 0
        foreach ($o in $olds) { Test-Path $o | Should -BeTrue }
        $run.text | Should -Match 'remote retention candidate:'
        Test-Path ($olds[2] + '.base') | Should -BeTrue
    }
    It 'refuses to run when the machine disk is below minFreeGB' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ minFreeGB = 99999999 }
        $run = Invoke-Gate $c
        $run.code | Should -Be 4
        $run.text | Should -Match "machine's disk is low: .* GB free"
    }
    It 'allows the disk guard to be disabled with minFreeGB zero' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ minFreeGB = 0 }
        (Invoke-Gate $c).code | Should -Be 0
    }
    It 'refuses keepHours below one' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 0 }
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $run.text | Should -Match 'keepHours'
    }
    It 'refuses a nonnumeric keepHours' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 'x' }
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $run.text | Should -Match 'keepHours'
    }
    It 'runs an older job without retention fields using defaults' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $root = Join-Path $c.base 'direct-remote'; $job = Join-Path $root 'in\current'
        $null = New-Item -ItemType Directory -Force $job
        @{ root = $root; key = 'current'; repo = 'repo'; snapRef = 'refs/snap'; snap = 'deadbeef' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $job 'job.json')
        & pwsh -NoProfile -NonInteractive -File $script:Runner -Job $job
        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $job 'out\result.json') | Should -BeTrue
    }
    It 'keeps the current job folder even when its timestamp is old' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $root = Join-Path $c.base 'direct-remote'; $job = Join-Path $root 'in\current'
        $null = New-Item -ItemType Directory -Force $job
        (Get-Item $job).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3)
        @{ root = $root; key = 'current'; repo = 'repo'; snapRef = 'refs/snap'; snap = 'deadbeef' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $job 'job.json')
        & pwsh -NoProfile -NonInteractive -File $script:Runner -Job $job
        Test-Path $job | Should -BeTrue
    }
    It 'keeps the current working tree when its timestamp is old' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $root = Join-Path $c.base 'direct-remote'; $job = Join-Path $root 'in\current'; $wt = Join-Path $root 'wt\current'
        $null = New-Item -ItemType Directory -Force $job, $wt
        [IO.File]::WriteAllText((Join-Path $wt 'current.base'), 'deadbeef')
        (Get-Item $wt).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-3)
        @{ root = $root; key = 'current'; repo = 'repo'; snapRef = 'refs/snap'; snap = 'deadbeef'; session = 'abc' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $job 'job.json')
        & pwsh -NoProfile -NonInteractive -File $script:Runner -Job $job
        Test-Path $wt | Should -BeTrue
    }
    It 'refuses keepHours above the supported range' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 9000 }
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $run.text | Should -Match 'keepHours'
    }
    It 'refuses keepHours that is too short for the run time' {
        $c = New-Case -BriefLines 'SET a.txt=two' -Extra @{ keepHours = 1; minutes = 60 }
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $run.text | Should -Match 'keepHours'
    }
}
