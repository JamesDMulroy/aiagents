#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-orphan-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w' }
        levels = [ordered]@{ '1' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() } }
        level1Files = '\.(md|txt)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|login|passw|secret|token)'
        qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
    }
    $routing | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\routing.json') -Encoding utf8NoBOM
    function Invoke-Q([string]$Q, [string[]]$QueueValues) {
        if ($QueueValues[0] -eq 'add' -and $QueueValues -notcontains '-ItemId') { $QueueValues += @('-ItemId', 'T1') }
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QueueValues -Queue $Q 2>&1
        } finally { $env:LOCALAPPDATA = $saved }
        ($out | Out-String)
    }
    # A temp queue with: running record R1 holding lock L1, and a pending piece P1 on the same lock.
    function New-OrphanQueue([int]$AgeSeconds, [string]$OwnerSlotPiece) {
        $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force $q | Out-Null
        $null = Invoke-Q $q @('status')
        'brief' | Set-Content -LiteralPath (Join-Path $q 'P1.md')
        $null = Invoke-Q $q @('add', '-Id', 'P1', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'P1.md'), '-Lock', 'L1')
        $rec = @{ id = 'R1'; itemId = 'T1'; lock = 'L1'; files = @('a.py'); history = @(); attempts = 1 } | ConvertTo-Json
        $recPath = Join-Path $q 'running\R1.json'
        Set-Content -LiteralPath $recPath $rec
        $lockPath = Join-Path $q 'locks\L1.lock'
        New-Item -ItemType File -Force $lockPath | Out-Null
        $old = [DateTime]::UtcNow.AddSeconds(-$AgeSeconds)
        foreach ($f in $recPath, $lockPath) { (Get-Item $f).LastWriteTimeUtc = $old }
        # A live slot (this test process) that is working on something else, or on R1.
        $slot = @{ slot = 's1'; pid = $PID; host = [Environment]::MachineName; state = 'running'; piece = $(if ($OwnerSlotPiece) { $OwnerSlotPiece } else { 'OTHER' }); tags = @(); since = [DateTime]::UtcNow.ToString('o') } | ConvertTo-Json
        Set-Content -LiteralPath (Join-Path $q 'slots\s1.json') $slot
        $q
    }
}
AfterAll {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'queue orphaned running records' {
    It 'reports a stale unowned record without releasing its lock or altering evidence' {
        $q = New-OrphanQueue 3600 $null
        $path = Join-Path $q 'running/R1.json'
        $before = (Get-FileHash $path).Hash
        $result = Invoke-Q $q @('watch', '-Once', '-LowWater', '0') | ConvertFrom-Json
        $result.uncertain | Should -Contain 'R1'
        $result.reasons | Should -Contain 'ownership-uncertain'
        (Get-FileHash $path).Hash | Should -Be $before
        Test-Path (Join-Path $q 'locks/L1.lock') | Should -BeTrue
        Test-Path (Join-Path $q 'failed/R1.json') | Should -BeFalse
        (Invoke-Q $q @('status')) | Should -Match 'waits: lock L1'
    }
    It 'leaves a record owned by a live slot alone, however old' {
        $q = New-OrphanQueue 86400 'R1'
        $null = Invoke-Q $q @('watch', '-Once')
        Test-Path (Join-Path $q 'running\R1.json') | Should -BeTrue
        Test-Path (Join-Path $q 'locks\L1.lock') | Should -BeTrue
        Test-Path (Join-Path $q 'failed\R1.json') | Should -BeFalse
    }
    It 'leaves a fresh record inside the grace period alone' {
        $q = New-OrphanQueue 5 $null
        $null = Invoke-Q $q @('watch', '-Once')
        Test-Path (Join-Path $q 'running\R1.json') | Should -BeTrue
        Test-Path (Join-Path $q 'locks\L1.lock') | Should -BeTrue
    }
    It 'status reports the orphan but does not move it' {
        $q = New-OrphanQueue 3600 $null
        (Invoke-Q $q @('status')) | Should -Match 'orphaned: R1'
        Test-Path (Join-Path $q 'running\R1.json') | Should -BeTrue
        Test-Path (Join-Path $q 'locks\L1.lock') | Should -BeTrue
    }
}
