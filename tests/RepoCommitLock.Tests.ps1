#requires -Version 7.0
# Reviews share a repository's lock; a commit holds it alone and is never starved by new reviews.
Describe 'repository review and commit lock' {
    BeforeAll {
        $script:bin = Join-Path $PSScriptRoot '..\bin'
        . (Join-Path $script:bin 'repo-commit-lock.ps1')
        $script:oldLockDir = $env:AIAGENTS_LOCK_DIR
    }
    BeforeEach {
        $env:AIAGENTS_LOCK_DIR = Join-Path $TestDrive ([guid]::NewGuid().ToString('n'))
        $script:repo = Join-Path $TestDrive 'Repo'
        New-Item -ItemType Directory -Force $script:repo | Out-Null
    }
    AfterAll { $env:AIAGENTS_LOCK_DIR = $script:oldLockDir }

    It 'gives one lock path to the same folder whatever its case or slashes' {
        Get-RepoLockPath $script:repo | Should -Be (Get-RepoLockPath ($script:repo.ToUpperInvariant().Replace('\', '/') + '/'))
        Get-RepoLockPath $script:repo | Should -Not -Be (Get-RepoLockPath (Join-Path $TestDrive 'Other'))
    }
    It 'lets two reviews hold the lock together' {
        $a = Enter-RepoReviewLock -Repo $script:repo
        $b = Enter-RepoReviewLock -Repo $script:repo
        try { $a | Should -Not -BeNullOrEmpty; $b | Should -Not -BeNullOrEmpty }
        finally { Exit-RepoLock $a; Exit-RepoLock $b }
    }
    It 'refuses a commit while a review runs and grants it when the review ends' {
        $review = Enter-RepoReviewLock -Repo $script:repo
        try { Enter-RepoCommitLock -Repo $script:repo -WaitSeconds 1 -PollMilliseconds 100 | Should -BeNullOrEmpty }
        finally { Exit-RepoLock $review }
        $commit = Enter-RepoCommitLock -Repo $script:repo -WaitSeconds 1 -PollMilliseconds 100
        try { $commit | Should -Not -BeNullOrEmpty } finally { Exit-RepoLock $commit }
    }
    It 'refuses a review while a commit holds the lock' {
        $commit = Enter-RepoCommitLock -Repo $script:repo -WaitSeconds 1
        try { Enter-RepoReviewLock -Repo $script:repo | Should -BeNullOrEmpty }
        finally { Exit-RepoLock $commit }
        $review = Enter-RepoReviewLock -Repo $script:repo
        try { $review | Should -Not -BeNullOrEmpty } finally { Exit-RepoLock $review }
    }
    It 'keeps new reviews out while a commit waits, and ignores a marker a dead commit left' {
        $want = (Get-RepoLockPath $script:repo) + '.want'
        [IO.File]::WriteAllText($want, '1')
        Enter-RepoReviewLock -Repo $script:repo | Should -BeNullOrEmpty
        (Get-Item -LiteralPath $want).LastWriteTimeUtc = [DateTime]::UtcNow.AddHours(-1)
        $review = Enter-RepoReviewLock -Repo $script:repo
        try { $review | Should -Not -BeNullOrEmpty } finally { Exit-RepoLock $review }
    }
    It 'removes its waiting marker whether or not it got the lock' {
        $want = (Get-RepoLockPath $script:repo) + '.want'
        $review = Enter-RepoReviewLock -Repo $script:repo
        try { Enter-RepoCommitLock -Repo $script:repo -WaitSeconds 1 -PollMilliseconds 100 | Out-Null }
        finally { Exit-RepoLock $review }
        Test-Path -LiteralPath $want | Should -BeFalse
        $commit = Enter-RepoCommitLock -Repo $script:repo -WaitSeconds 1
        try { Test-Path -LiteralPath $want | Should -BeFalse } finally { Exit-RepoLock $commit }
    }
    It 'is used by the review tick before its snapshot and by the close step around its commit' {
        $qc = [IO.File]::ReadAllText((Join-Path $script:bin 'qc-tick.ps1'))
        $qc.IndexOf('Enter-RepoReviewLock') | Should -BeGreaterThan 0
        $qc.IndexOf('Enter-RepoReviewLock') | Should -BeLessThan $qc.IndexOf('Git identity snapshot failed closed')
        $close = [IO.File]::ReadAllText((Join-Path $script:bin 'close-tick.ps1'))
        $close.IndexOf('Enter-RepoCommitLock') | Should -BeGreaterThan 0
        $close.IndexOf('Enter-RepoCommitLock') | Should -BeLessThan $close.IndexOf("'add', `"--pathspec-from-file")
        $close.IndexOf('Exit-RepoLock $commitLock') | Should -BeGreaterThan $close.IndexOf("'commit', '-q'")
    }
    It 'retries the shared ledger write in the gate' {
        [IO.File]::ReadAllText((Join-Path $script:bin 'piece.ps1')) | Should -Match 'catch \[System\.IO\.IOException\] \{ if \(\$ledgerTry'
    }
}
