#requires -Version 7.0
# queue.ps1: claim order, locks, dependencies, tags, retries, review. No worker CLI is started: pieces are
# plain commands, or go to a fake gate that exits with the code named in its brief file.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-test-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$Files, [string]$BriefFile, [string]$To, [string]$Model, [string]$Effort, [string]$Check, [switch]$Doc)
"$To $Model" | Add-Content (Join-Path $Dir 'gate-calls.txt')
$brief = Get-Content -Raw $BriefFile
if ($brief -match 'Reviewer note') { exit 0 }
if ($brief -match "rc-for-$Model=(\d)") { exit [int]$Matches[1] }
exit 0
'@ | Set-Content -LiteralPath $script:FakeGate
    # The child queue.ps1 must not read the real %LOCALAPPDATA%\AIAgents\routing.json: that re-routes the fake
    # workers to real ones and its qc.to would start real reviewers. Give it a private table with empty ladders
    # (each piece keeps its own To/Model) and no QC reviewer.
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w'; w2 = 'w2' }
        levels = [ordered]@{
            '1' = [ordered]@{ what = 'docs'; effort = 'low'; ladder = @() }
            '2' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() }
            '3' = [ordered]@{ what = 'fix'; effort = 'medium'; ladder = @() }
        }
        level1Files = '\.(md|txt|html?|css|json|ya?ml|svg)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|login|passw|secret|token|credential|crypt|session|oauth|csrf|captcha|privacy|\.env|\.keys)'
        qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
    }
    $routing | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\routing.json') -Encoding utf8NoBOM
    function New-Q { $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n')); New-Item -ItemType Directory -Force $q | Out-Null; $q }
    function Invoke-Q([string]$Q, [string[]]$QArgs) {
        # every piece needs a list item; tests that do not care about it get a fixed one
        if ($QArgs[0] -eq 'add' -and $QArgs -notcontains '-ItemId') { $QArgs += @('-ItemId', 'T1') }
        $ceiling = $env:GIT_CEILING_DIRECTORIES
        $env:GIT_CEILING_DIRECTORIES = $script:Root
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QArgs -Queue $Q -Gate $script:FakeGate 2>&1
            $code = $LASTEXITCODE
        } finally { $env:LOCALAPPDATA = $saved; $env:GIT_CEILING_DIRECTORIES = $ceiling }
        [pscustomobject]@{ Code = $code; Text = ($out | Out-String) }
    }
    function Get-State([string]$Q, [string]$Id) { (Get-ChildItem $Q -Recurse -Filter "$Id.json" | Where-Object { $_.Directory.Name -notin 'slots' }).Directory.Name }
    function Get-Events([string]$Q) { Get-Content (Join-Path $Q 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } }
    function New-GitPieceDir {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('init', '--quiet') | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('config', '--local', 'user.name', 'Queue Test') | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('config', '--local', 'user.email', 'queue@example.test') | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('config', '--local', 'user.signingkey', '') | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('config', '--local', 'commit.gpgsign', 'false') | Out-Null
        'original' | Set-Content (Join-Path $dir 'piece.txt')
        'original' | Set-Content (Join-Path $dir 'outside.txt')
        Invoke-QueueGit -Directory $dir -Arguments @('add', '--', 'piece.txt', 'outside.txt') | Out-Null
        Invoke-QueueGit -Directory $dir -Arguments @('commit', '--quiet', '-m', 'baseline') | Out-Null
        $dir
    }
    function Get-GitFirstLine([string]$Directory, [string[]]$GitArgs) {
        $lines = @(Invoke-QueueGit -Directory $Directory -Arguments $GitArgs)
        if ($lines.Count) { return $lines[0].Trim() }
        ''
    }
    function Complete-TestPiece([string]$QueueDir, [string]$PieceId, [string]$Directory, [int]$ResultCode, [string]$Title = '') {
        $Q = $QueueDir
        $EventFile = Join-Path $QueueDir 'events.jsonl'
        foreach ($state in 'running', 'done', 'failed', 'accepted') { New-Item -ItemType Directory -Force -Path (Join-Path $QueueDir $state) | Out-Null }
        $piece = @{ id = $PieceId; itemId = 'T1'; dir = $Directory; files = @('piece.txt'); attempts = 0; maxAttempts = 1; step = 0; stepFails = 0; notes = @(); history = @() }
        if ($Title) { $piece.title = $Title }
        Save-Piece running $piece
        Complete-Piece -P $piece -Rc $ResultCode -Log '' -SlotName 'test' -Route @{ to = 'w'; model = 'm' } | Out-Null
    }
    $null = . $script:Tool -Command status -Queue $script:Root
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'queue.ps1' {
    It 'commits a passed piece before saving its done state and passed event' {
        $dir = New-GitPieceDir
        $q = New-Q
        'worker change' | Set-Content (Join-Path $dir 'piece.txt')
        Complete-TestPiece $q 'commit-pass' $dir 0 'Fix selected file'

        Get-State $q 'commit-pass' | Should -Be 'done'
        Get-GitFirstLine $dir @('rev-list', '--count', 'HEAD') | Should -Be '2'
        Get-GitFirstLine $dir @('log', '-1', '--format=%s') | Should -Be 'Fix selected file'
        @(Invoke-QueueGit -Directory $dir -Arguments @('status', '--porcelain', '--', 'piece.txt')).Count | Should -Be 0
        $head = Get-GitFirstLine $dir @('rev-parse', 'HEAD')
        $savedRaw = Get-Content -Raw (Join-Path $q 'done\commit-pass.json')
        $saved = $savedRaw | ConvertFrom-Json -AsHashtable
        $saved.commit | Should -Be $head
        $savedRaw | Should -Match '"commitAt"\s*:\s*"[^"]+Z"'
        (Get-Events $q | Where-Object event -eq 'passed').commit | Should -Be $head
    }
    It 'leaves edits outside the piece files uncommitted' {
        $dir = New-GitPieceDir
        $q = New-Q
        'worker change' | Set-Content (Join-Path $dir 'piece.txt')
        'outside change' | Set-Content (Join-Path $dir 'outside.txt')
        Invoke-QueueGit -Directory $dir -Arguments @('add', '--', 'outside.txt') | Out-Null
        Complete-TestPiece $q 'limited-pass' $dir 0

        Get-State $q 'limited-pass' | Should -Be 'done'
        @(Invoke-QueueGit -Directory $dir -Arguments @('show', '--format=', '--name-only', 'HEAD')) | Should -Be @('piece.txt')
        Get-GitFirstLine $dir @('status', '--porcelain', '--', 'outside.txt') | Should -Match 'outside.txt'
    }
    It 'makes no commit for a passed piece without edits' {
        $dir = New-GitPieceDir
        $q = New-Q
        Complete-TestPiece $q 'clean-pass' $dir 0

        Get-State $q 'clean-pass' | Should -Be 'done'
        Get-GitFirstLine $dir @('rev-list', '--count', 'HEAD') | Should -Be '1'
        $saved = Get-Content -Raw (Join-Path $q 'done\clean-pass.json') | ConvertFrom-Json -AsHashtable
        $saved.ContainsKey('commit') | Should -BeFalse
    }
    It 'makes no commit when the piece fails' {
        $dir = New-GitPieceDir
        $q = New-Q
        'worker change' | Set-Content (Join-Path $dir 'piece.txt')
        Complete-TestPiece $q 'failed-piece' $dir 1

        Get-State $q 'failed-piece' | Should -Be 'failed'
        Get-GitFirstLine $dir @('rev-list', '--count', 'HEAD') | Should -Be '1'
    }
    It 'does not commit a passed non-git piece and leaves it in done' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        'worker change' | Set-Content (Join-Path $dir 'piece.txt')
        $q = New-Q
        Complete-TestPiece $q 'non-git-pass' $dir 0

        Get-State $q 'non-git-pass' | Should -Be 'done'
        $saved = Get-Content -Raw (Join-Path $q 'done\non-git-pass.json') | ConvertFrom-Json -AsHashtable
        $saved.ContainsKey('commit') | Should -BeFalse
    }
    It 'Write-SlotFile writes text and returns true' {
        $path = Join-Path $script:Root 'slot-new.json'
        Write-SlotFile $path '{"state":"idle"}' | Should -BeTrue
        Get-Content -Raw $path | Should -Be '{"state":"idle"}'
    }
    It 'Write-SlotFile returns false for a locked file and succeeds after release' {
        $path = Join-Path $script:Root 'slot-locked.json'
        [IO.File]::WriteAllText($path, 'original')
        $handle = [IO.File]::Open($path, 'Open', 'ReadWrite', 'None')
        try {
            { Write-SlotFile $path 'new' } | Should -Not -Throw
            Write-SlotFile $path 'new' | Should -BeFalse
        } finally { $handle.Dispose() }
        [IO.File]::ReadAllText($path) | Should -BeExactly 'original'
        @(Get-ChildItem "$path.*.tmp").Count | Should -Be 0
        Write-SlotFile $path 'new' | Should -BeTrue
        Get-Content -Raw $path | Should -Be 'new'
    }
    It 'runs every ready piece in one slot loop, in priority then arrival order' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'late', '-Run', 'exit 0', '-Dir', $q) | Out-Null
        Invoke-Q $q @('add', '-Id', 'first', '-Run', 'exit 0', '-Dir', $q, '-Priority', '1') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Get-Events $q | Where-Object event -eq 'started').id | Should -Be @('first', 'late')
        Get-State $q 'first' | Should -Be 'done'
    }
    It 'refuses an id that was used before' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q) | Out-Null
        (Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q)).Text | Should -Match 'used once'
    }
    It 'holds a piece until the pieces it comes after are done, and skips other tags' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'b', '-Run', 'exit 0', '-Dir', $q, '-After', 'a') | Out-Null
        Invoke-Q $q @('add', '-Id', 'elsewhere', '-Run', 'exit 0', '-Dir', $q, '-Tag', 'remote') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'b' | Should -Be 'pending'
        (Invoke-Q $q @('status')).Text | Should -Match 'b waits: after a'
        Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'b' | Should -Be 'done'
        Get-State $q 'elsewhere' | Should -Be 'pending'
        Invoke-Q $q @('work', '-Slot', 'r', '-Tags', 'remote') | Out-Null
        Get-State $q 'elsewhere' | Should -Be 'done'
    }
    It 'does not start a piece whose lock is held' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q, '-Lock', 'tree') | Out-Null
        New-Item -ItemType File (Join-Path $q 'locks\tree.lock') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'a' | Should -Be 'pending'
        Remove-Item (Join-Path $q 'locks\tree.lock')
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'a' | Should -Be 'done'
        Test-Path (Join-Path $q 'locks\tree.lock') | Should -BeFalse
    }
    It 'retries a failed piece up to MaxAttempts, then marks it failed' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'bad', '-Run', 'exit 1', '-Dir', $q, '-MaxAttempts', '2') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'bad' | Should -Be 'failed'
        @(Get-Events $q | Where-Object event -eq 'started').Count | Should -Be 2
    }
    It 'steps through Escalate after a failed check' {
        $q = New-Q
        'rc-for-small=1' | Set-Content (Join-Path $q 'brief.md')
        Invoke-Q $q @('add', '-Id', 'p', '-To', 'w', '-Model', 'small', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-Escalate', 'w2:big', '-MaxAttempts', '4') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'p' | Should -Be 'done'
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be @('w small', 'w small', 'w2 big')
    }
    It 'holds a refused piece (gate exit 2) and fails one stopped at a cap (exit 3) without a retry' {
        $q = New-Q
        'rc-for-m=2' | Set-Content (Join-Path $q 'refused.md'); 'rc-for-m=3' | Set-Content (Join-Path $q 'cap.md')
        Invoke-Q $q @('add', '-Id', 'refused', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'refused.md')) | Out-Null
        Invoke-Q $q @('add', '-Id', 'cap', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'cap.md')) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'refused' | Should -Be 'held'
        Get-State $q 'cap' | Should -Be 'failed'
        @(Get-Events $q | Where-Object event -eq 'started').Count | Should -Be 2
        Invoke-Q $q @('release', '-Id', 'refused') | Out-Null
        Get-State $q 'refused' | Should -Be 'pending'
    }
    It 'fails the attempt when OnPass fails' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q, '-OnPass', 'exit 7', '-MaxAttempts', '1') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'a' | Should -Be 'failed'
    }
    It 'accepts a passed planner piece with no review when it was added with -AutoAccept, after OnPass; any other piece waits for review' {
        $q = New-Q
        Invoke-Q $q @('add', '-Id', 'PLAN-a', '-Run', 'exit 0', '-Dir', $q, '-AutoAccept', '-OnPass', "Set-Content '$q\onpass.txt' ran") | Out-Null
        Invoke-Q $q @('add', '-Id', 'PLAN-b', '-Run', 'exit 0', '-Dir', $q, '-AutoAccept', '-OnPass', 'exit 7', '-MaxAttempts', '1') | Out-Null
        Invoke-Q $q @('add', '-Id', 'c', '-Run', 'exit 0', '-Dir', $q) | Out-Null
        Invoke-Q $q @('add', '-Id', 'd', '-Run', 'exit 0', '-Dir', $q, '-AutoAccept', '-OnPass', 'exit 0') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'PLAN-a' | Should -Be 'accepted'
        Test-Path "$q\onpass.txt" | Should -BeTrue
        Get-State $q 'PLAN-b' | Should -Be 'failed'
        Get-State $q 'c' | Should -Be 'done'
        Get-State $q 'd' | Should -Be 'done'
        (Get-Events $q | Where-Object { $_.event -eq 'accepted' -and $_.auto }).id | Should -Be 'PLAN-a'
    }
    It 'puts a rejected piece back in the queue with the reviewer note in its brief' {
        $q = New-Q
        'do the thing' | Set-Content (Join-Path $q 'brief.md')
        # the fake gate writes no code; the listed file stands in for the worker's change (full QC evidence needs it)
        'print(1)' | Set-Content (Join-Path $q 'a.py')
        Invoke-Q $q @('add', '-Id', 'p', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md')) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Invoke-Q $q @('review')).Text | Should -Match '^p\s'
        (Invoke-Q $q @('reject', '-Id', 'p')).Text | Should -Match 'needs -Note'
        Invoke-Q $q @('reject', '-Id', 'p', '-Note', 'the edge case is wrong') | Out-Null
        Get-State $q 'p' | Should -Be 'pending'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content -Raw (Join-Path $q 'briefs\p.1.md') | Should -Match 'do the thing[\s\S]+the edge case is wrong'
        # accept needs a durable QC receipt: without one the gate refuses and the piece stays in done
        (Invoke-Q $q @('accept', '-Id', 'p', '-AllowNonGitAcceptance')).Code | Should -Not -Be 0
        Get-State $q 'p' | Should -Be 'done'
        # The receipt comes from the tool's own review path: qc-tick writes ACCEPTANCE.json and calls accept with
        # -AllowNonGitAcceptance (the piece dir is not a Git repo). Only the reviewer worker is a stub, in a copy of bin.
        $bin = Join-Path $script:Root ('bin-' + [guid]::NewGuid().ToString('n'))
        Copy-Item -LiteralPath (Join-Path $script:Repo 'bin') -Destination $bin -Recurse
        @'
param($To, $Model, $Effort, $Dir, $Files, $Check, $BriefFile, [switch]$Doc, $TimeoutMin)
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') -Value "ACCEPT`nReviewed by the test stub." -Encoding utf8NoBOM
exit 0
'@ | Set-Content -LiteralPath (Join-Path $bin 'piece.ps1') -Encoding utf8NoBOM
        $qcLocal = Join-Path $script:Root ('qclocal-' + [guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force -Path (Join-Path $qcLocal 'AIAgents') | Out-Null
        $qcCfg = Get-Content -Raw (Join-Path $script:LocalAppData 'AIAgents\routing.json') | ConvertFrom-Json
        $qcCfg.qc.to = @('stub'); $qcCfg.qc.model = 'fixture'
        $qcCfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $qcLocal 'AIAgents\routing.json') -Encoding utf8NoBOM
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $qcLocal
            $qcOut = & $script:Pwsh -NoProfile -NonInteractive -File (Join-Path $bin 'qc-tick.ps1') -Queue $q -Id p 2>&1 | Out-String
        } finally { $env:LOCALAPPDATA = $saved }
        $qcOut | Should -Match 'qc p: accepted'
        Test-Path (Join-Path $q 'qc\p\ACCEPTANCE.json') | Should -BeTrue
        # accept-piece.py also keeps an acceptance\p.json record, so check the state folders directly
        Test-Path (Join-Path $q 'accepted\p.json') | Should -BeTrue
        Test-Path (Join-Path $q 'done\p.json') | Should -BeFalse
    }
    It 'says when the queue is empty and when a slot was asked to stop' {
        $q = New-Q
        (Invoke-Q $q @('status')).Text | Should -Match 'QUEUE EMPTY'
        (Invoke-Q $q @('stop', '-Slot', 's')).Text | Should -Match 'ends after its current piece'
    }
    It 'add refuses a Git Bash path in the check' {
        $q = New-Q
        $brief = Join-Path $q 'brief.md'; 'path guard test' | Set-Content $brief
        $bad = Invoke-Q $q @('add', '-Id', 'gitbash', '-To', 'w', '-Model', 'm', '-Effort', 'medium', '-Dir', $q, '-Files', 'a.py', '-Check', 'pwsh -NoProfile -File /c/Tools/x/y.ps1', '-BriefFile', $brief)
        $bad.Code | Should -Not -Be 0
        $bad.Text | Should -Match 'Git Bash path'
        Test-Path (Join-Path $q 'pending\gitbash.json') | Should -BeFalse

        $good = Invoke-Q $q @('add', '-Id', 'windows', '-To', 'w', '-Model', 'm', '-Effort', 'medium', '-Dir', $q, '-Files', 'a.py', '-Check', 'pwsh -NoProfile -File C:/Tools/x/y.ps1', '-BriefFile', $brief)
        $good.Code | Should -Be 0
        Test-Path (Join-Path $q 'pending\windows.json') | Should -BeTrue
    }

    It 'pack honours -Id and shows file content for a non-git dir' {
        $q = New-Q
        $dir = Join-Path $script:Root ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $brief = Join-Path $q 'brief.md'; 'pack test' | Set-Content $brief
        $firstFile = Join-Path $dir 'first.txt'; 'first file line' | Set-Content $firstFile
        $secondFile = Join-Path $dir 'second.txt'; 'second file line' | Set-Content $secondFile
        Invoke-Q $q @('add', '-Id', 'first', '-To', 'w', '-Model', 'm', '-Dir', $dir, '-Files', 'first.txt', '-Check', 'exit 0', '-BriefFile', $brief) | Out-Null
        Invoke-Q $q @('add', '-Id', 'second', '-To', 'w', '-Model', 'm', '-Dir', $dir, '-Files', 'second.txt', '-Check', 'exit 0', '-BriefFile', $brief) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        $packed = (Invoke-Q $q @('pack', '-Id', 'first')).Text
        $packed | Should -Match 'first'
        $packed | Should -Match 'content:'
        $packed | Should -Match 'first file line'
        $packed | Should -Not -Match 'second'
    }
    Context 'watch and pack' {
        BeforeAll { function Get-Sig([string]$Q, [string[]]$More) { $r = Invoke-Q $Q (@('watch', '-Once') + $More); $r.Text.Trim() | ConvertFrom-Json } }
        It 'says low and counts a tagged placeholder as unbriefed, not lined up' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'ph', '-Run', 'exit 1', '-Dir', $q, '-Tag', 'brief') | Out-Null
            $s = Get-Sig $q @('-LowWater', '1')
            $s.reasons | Should -Contain 'low'; $s.lined | Should -Be 0; $s.unbriefed | Should -Be 1
            (Get-Sig $q @('-LowWater', '1', '-Ignore', 'low')).reasons.Count | Should -Be 0
        }
        It 'splits a comma-separated Ignore value' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'low-piece', '-Run', 'exit 1', '-Dir', $q) | Out-Null
            (Get-Sig $q @('-LowWater', '1', '-Ignore', 'low,starved')).reasons | Should -Not -Contain 'low'
        }
        It 'ends with exit 10 when a review batch waits' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'a', '-Run', 'exit 0', '-Dir', $q) | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            $r = Invoke-Q $q @('watch', '-LowWater', '0', '-ReviewBatch', '1')
            $r.Code | Should -Be 10; ($r.Text.Trim() | ConvertFrom-Json).reasons | Should -Contain 'review'
            (Invoke-Q $q @('pack')).Text | Should -Match '== a '
        }
        It 'reports a failed piece once' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'f', '-Run', 'exit 1', '-Dir', $q, '-MaxAttempts', '1') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            (Get-Sig $q @('-LowWater', '0')).failed | Should -Be @('f')
            (Get-Sig $q @('-LowWater', '0')).reasons | Should -Not -Contain 'failed'
        }
        It 'does not report a removed piece as failed' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'removed-piece', '-Run', 'exit 1', '-Dir', $q) | Out-Null
            Invoke-Q $q @('remove', '-Id', 'removed-piece') | Out-Null
            $s = Get-Sig $q @('-LowWater', '0')
            $s.reasons | Should -Not -Contain 'failed'
            $s.failed | Should -Not -Contain 'removed-piece'
        }
        It 'removes a failed piece while keeping its file in failed' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'failed-remove', '-Run', 'exit 1', '-Dir', $q, '-MaxAttempts', '1') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            (Invoke-Q $q @('remove', '-Id', 'failed-remove')).Text | Should -Match 'removed failed-remove \(kept in failed\)'
            $s = Get-Sig $q @('-LowWater', '0')
            $s.failed | Should -Not -Contain 'failed-remove'
            Test-Path (Join-Path $q 'failed\failed-remove.json') | Should -BeTrue
            (Get-Content -Raw (Join-Path $q 'failed\failed-remove.json') | ConvertFrom-Json).removed | Should -BeTrue
        }
        It 'closes a failed piece with a note into closed, keeping the record and writing an event' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'failed-close', '-Run', 'exit 1', '-Dir', $q, '-MaxAttempts', '1') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Invoke-Q $q @('remove', '-Id', 'failed-close', '-Close') | Out-Null
            Test-Path (Join-Path $q 'failed\failed-close.json') | Should -BeTrue
            (Invoke-Q $q @('remove', '-Id', 'failed-close', '-Close', '-Note', 'superseded by newer piece')).Text | Should -Match 'closed failed-close'
            Test-Path (Join-Path $q 'failed\failed-close.json') | Should -BeFalse
            $r = Get-Content -Raw (Join-Path $q 'closed\failed-close.json') | ConvertFrom-Json
            $r.removed | Should -BeTrue
            @($r.notes) | Should -Contain 'superseded by newer piece'
            $ev = @(Get-Content (Join-Path $q 'events.jsonl')) | Where-Object { $_ -match '"event":"closed"' }
            $ev | Should -Match 'superseded by newer piece'
            (Get-Sig $q @('-LowWater', '0')).failed | Should -Not -Contain 'failed-close'
        }
        It 'closes a done piece with a note (the lead merged it by hand) and refuses a pending one' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'merged-by-hand', '-Run', 'exit 0', '-Dir', $q) | Out-Null
            Invoke-Q $q @('add', '-Id', 'still-pending', '-Run', 'exit 0', '-Dir', $q, '-After', 'never-there') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'merged-by-hand' | Should -Be 'done'
            (Invoke-Q $q @('remove', '-Id', 'merged-by-hand', '-Close')).Code | Should -Not -Be 0
            Get-State $q 'merged-by-hand' | Should -Be 'done'
            (Invoke-Q $q @('remove', '-Id', 'merged-by-hand', '-Close', '-Note', 'merged by the lead')).Text | Should -Match 'closed merged-by-hand'
            Get-State $q 'merged-by-hand' | Should -Be 'closed'
            (Invoke-Q $q @('remove', '-Id', 'still-pending', '-Close', '-Note', 'x')).Code | Should -Not -Be 0
            Get-State $q 'still-pending' | Should -Be 'pending'
        }
        It 'closes a held piece with a note, counts it as met for after, and still refuses a pending one' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'held-one', '-Run', 'exit 2', '-Dir', $q) | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'held-one' | Should -Be 'held'
            Invoke-Q $q @('add', '-Id', 'after-held', '-Run', 'exit 0', '-Dir', $q, '-After', 'held-one') | Out-Null
            (Invoke-Q $q @('remove', '-Id', 'held-one', '-Close')).Code | Should -Not -Be 0
            Get-State $q 'held-one' | Should -Be 'held'
            (Invoke-Q $q @('remove', '-Id', 'held-one', '-Close', '-Note', 'merged to main')).Text | Should -Match 'closed held-one'
            Get-State $q 'held-one' | Should -Be 'closed'
            (Get-Content -LiteralPath (Join-Path $q 'closed\held-one.json') -Raw) | Should -Match 'merged to main'
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'after-held' | Should -Be 'done'
        }
        It 'counts a closed dependency as met for after, but not a plainly removed one' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'dep', '-Run', 'exit 1', '-Dir', $q, '-MaxAttempts', '1') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Invoke-Q $q @('add', '-Id', 'child', '-Run', 'exit 0', '-Dir', $q, '-After', 'dep') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'child' | Should -Be 'pending'
            Invoke-Q $q @('remove', '-Id', 'dep') | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'child' | Should -Be 'pending'
            Invoke-Q $q @('remove', '-Id', 'dep', '-Close', '-Note', 'merged outside the queue') | Out-Null
            Get-State $q 'dep' | Should -Be 'closed'
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Get-State $q 'child' | Should -Be 'done'
        }
        It 'reports when removing an id that is nowhere in the queue' {
            $q = New-Q
            (Invoke-Q $q @('remove', '-Id', 'missing')).Text | Should -Match 'not pending, done, held or failed'
        }
        It 'removes a done piece that will not be reviewed' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'done-remove', '-Run', 'exit 0', '-Dir', $q) | Out-Null
            Invoke-Q $q @('work', '-Slot', 's') | Out-Null
            Test-Path (Join-Path $q 'done\done-remove.json') | Should -BeTrue
            (Invoke-Q $q @('remove', '-Id', 'done-remove')).Text | Should -Match 'removed done-remove \(kept in failed\)'
            Test-Path (Join-Path $q 'done\done-remove.json') | Should -BeFalse
            (Get-Content -Raw (Join-Path $q 'failed\done-remove.json') | ConvertFrom-Json).removed | Should -BeTrue
            (Get-Sig $q @('-LowWater', '0')).reasons | Should -Not -Contain 'review'
        }
        It 'does not requeue work from a slot without launch evidence' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'd', '-Run', 'exit 0', '-Dir', $q) | Out-Null
            Move-Item (Join-Path $q 'pending/d.json') (Join-Path $q 'running/d.json')
            @{ slot='x'; pid=99999999; host=[Environment]::MachineName; state='running'; piece='d' } |
                ConvertTo-Json | Set-Content (Join-Path $q 'slots/x.json')
            $null = Get-Sig $q @('-LowWater', '0')
            Get-State $q 'd' | Should -Be 'running'
            (Get-Events $q).event | Should -Contain 'ownership-uncertain'
        }
        It 'puts the piece of a dead slot back and reports the slot' {
            $q = New-Q
            Invoke-Q $q @('add', '-Id', 'd', '-Run', 'exit 0', '-Dir', $q, '-Lock', 'L') | Out-Null
            Move-Item (Join-Path $q 'pending\d.json') (Join-Path $q 'running\d.json')
            Set-Content (Join-Path $q 'locks\L.lock') ''
            @{ slot = 'x'; pid = 99999999; launchToken = [guid]::NewGuid().ToString(); processStartedUtc = [datetime]::UtcNow.AddMinutes(-5).ToString('o'); host = [Environment]::MachineName; state = 'running'; piece = 'd'; since = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json | Set-Content (Join-Path $q 'slots\x.json')
            $claim = Join-Path $q 'running/d.json'
            $piece = Get-Content -Raw $claim | ConvertFrom-Json -AsHashtable
            $piece.claimOwner = Get-Content -Raw (Join-Path $q 'slots/x.json') | ConvertFrom-Json -AsHashtable
            $piece | ConvertTo-Json -Depth 6 | Set-Content $claim
            $s = Get-Sig $q @('-LowWater', '0')
            $s.dead | Should -Be @('x'); Get-State $q 'd' | Should -Be 'pending'
            Test-Path (Join-Path $q 'locks\L.lock') | Should -BeFalse
            (Get-Sig $q @('-LowWater', '0')).reasons | Should -Be @('noslot')
        }
    }

    It 'refuses checks with unset variables but accepts safe variables and assignments' {
        $q = New-Q
        $brief = Join-Path $q 'brief.md'; 'guard test' | Set-Content $brief
        $bad = Invoke-Q $q @('add', '-Id', 'unset', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'Test-Path $SP/x.txt', '-BriefFile', $brief)
        $bad.Code | Should -Not -Be 0; $bad.Text | Should -Match 'unset variable'; Test-Path (Join-Path $q 'pending\unset.json') | Should -BeFalse
        $good = Invoke-Q $q @('add', '-Id', 'safe', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'Get-Item C:/x | ForEach-Object { $_.Name }', '-BriefFile', $brief)
        $good.Code | Should -Be 0
        $assigned = Invoke-Q $q @('add', '-Id', 'assigned', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', '$n = 1; exit $n', '-BriefFile', $brief)
        $assigned.Code | Should -Be 0
    }

    It 'keeps the same worker for a second failed attempt before escalating' {
        $q = New-Q
        'rc-for-m1=1' | Set-Content (Join-Path $q 'brief.md')
        Invoke-Q $q @('add', '-Id', 'retry-then-escalate', '-To', 'w', '-Model', 'm1', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-Escalate', 'm2', '-MaxAttempts', '4') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be @('w m1', 'w m1', 'w m2')
        Get-State $q 'retry-then-escalate' | Should -Be 'done'
    }

    It 'steps up immediately when the worker is out of quota' {
        $q = New-Q
        'rc-for-m1=2' | Set-Content (Join-Path $q 'brief.md')
        Invoke-Q $q @('add', '-Id', 'quota-escalate', '-To', 'w', '-Model', 'm1', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-Escalate', 'm2') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be @('w m1', 'w m2')
    }

    It 'refuses missing dirs, missing briefs, and oversized briefs' {
        $q = New-Q
        $missingDir = Invoke-Q $q @('add', '-Id', 'missingdir', '-Run', 'exit 0', '-Dir', (Join-Path $q 'nope'))
        $missingDir.Code | Should -Not -Be 0; $missingDir.Text | Should -Match 'dir does not exist'; Test-Path (Join-Path $q 'pending\missingdir.json') | Should -BeFalse
        $missingBrief = Invoke-Q $q @('add', '-Id', 'missingbrief', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'no-brief.md'))
        $missingBrief.Code | Should -Not -Be 0; $missingBrief.Text | Should -Match 'briefFile does not exist'; Test-Path (Join-Path $q 'pending\missingbrief.json') | Should -BeFalse
        $longBrief = Join-Path $q 'long.md'; ('x' * 12001) | Set-Content $longBrief -NoNewline
        $oversized = Invoke-Q $q @('add', '-Id', 'oversized', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', $longBrief)
        $oversized.Code | Should -Not -Be 0; $oversized.Text | Should -Match '12001'; Test-Path (Join-Path $q 'pending\oversized.json') | Should -BeFalse
    }

    It 'add refuses jimmy pieces with more than one file' {
        $q = New-Q
        $brief = Join-Path $q 'brief.md'; 'small model test' | Set-Content $brief
        $bad = Invoke-Q $q @('add', '-Id', 'jimmy-many', '-To', 'jimmy', '-Model', 'llama3.1-8b', '-Dir', $q, '-Files', 'a.py,b.py', '-Check', 'exit 0', '-BriefFile', $brief)
        $bad.Code | Should -Not -Be 0; $bad.Text | Should -Match 'exactly one file'; Test-Path (Join-Path $q 'pending\jimmy-many.json') | Should -BeFalse
    }

    It 'add refuses jimmy pieces whose existing file exceeds 10000 characters' {
        $q = New-Q
        $brief = Join-Path $q 'brief.md'; 'small model test' | Set-Content $brief
        ('x' * 10001) | Set-Content (Join-Path $q 'large.txt') -NoNewline
        $bad = Invoke-Q $q @('add', '-Id', 'jimmy-large', '-To', 'jimmy', '-Model', 'llama3.1-8b', '-Dir', $q, '-Files', 'large.txt', '-Check', 'exit 0', '-BriefFile', $brief)
        $bad.Code | Should -Not -Be 0; $bad.Text | Should -Match '10000'; Test-Path (Join-Path $q 'pending\jimmy-large.json') | Should -BeFalse
    }

    It 'add refuses jimmy pieces with sensitive names' {
        $q = New-Q
        $brief = Join-Path $q 'brief.md'; 'small model test' | Set-Content $brief
        $bad = Invoke-Q $q @('add', '-Id', 'jimmy-sensitive', '-To', 'jimmy', '-Model', 'llama3.1-8b', '-Dir', $q, '-Files', 'credentials.txt', '-Check', 'exit 0', '-BriefFile', $brief)
        $bad.Code | Should -Not -Be 0; $bad.Text | Should -Match 'security or privacy'; Test-Path (Join-Path $q 'pending\jimmy-sensitive.json') | Should -BeFalse
    }
}
