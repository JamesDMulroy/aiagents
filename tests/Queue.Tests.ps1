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
    function New-Q { $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n')); New-Item -ItemType Directory -Force $q | Out-Null; $q }
    function Invoke-Q([string]$Q, [string[]]$QArgs) {
        $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QArgs -Queue $Q -Gate $script:FakeGate 2>&1
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) }
    }
    function Get-State([string]$Q, [string]$Id) { (Get-ChildItem $Q -Recurse -Filter "$Id.json" | Where-Object { $_.Directory.Name -notin 'slots' }).Directory.Name }
    function Get-Events([string]$Q) { Get-Content (Join-Path $Q 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'queue.ps1' {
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
        Invoke-Q $q @('add', '-Id', 'p', '-To', 'w', '-Model', 'small', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-Escalate', 'w2:big') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-State $q 'p' | Should -Be 'done'
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be @('w small', 'w2 big')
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
    It 'puts a rejected piece back in the queue with the reviewer note in its brief' {
        $q = New-Q
        'do the thing' | Set-Content (Join-Path $q 'brief.md')
        Invoke-Q $q @('add', '-Id', 'p', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md')) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Invoke-Q $q @('review')).Text | Should -Match '^p\s'
        (Invoke-Q $q @('reject', '-Id', 'p')).Text | Should -Match 'needs -Note'
        Invoke-Q $q @('reject', '-Id', 'p', '-Note', 'the edge case is wrong') | Out-Null
        Get-State $q 'p' | Should -Be 'pending'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content -Raw (Join-Path $q 'briefs\p.1.md') | Should -Match 'do the thing[\s\S]+the edge case is wrong'
        Invoke-Q $q @('accept', '-Id', 'p') | Out-Null
        Get-State $q 'p' | Should -Be 'accepted'
    }
    It 'says when the queue is empty and when a slot was asked to stop' {
        $q = New-Q
        (Invoke-Q $q @('status')).Text | Should -Match 'QUEUE EMPTY'
        (Invoke-Q $q @('stop', '-Slot', 's')).Text | Should -Match 'ends after its current piece'
    }
}
