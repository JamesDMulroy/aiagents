#requires -Version 7.0
Describe 'stale worktree list handling' {
    BeforeAll {
        $script:staleWorktreesPath = Join-Path $PSScriptRoot '..\bin\stale-worktrees.ps1'
    }
    It 'reports missing worktrees under the requested folder in path order' {
        $worktreeRoot = Join-Path $TestDrive 'worktrees'
        $firstWorktree = Join-Path $worktreeRoot 'worker-1'
        $secondWorktree = Join-Path $worktreeRoot 'worker-2'
        $outsideWorktree = Join-Path $TestDrive 'worktrees-other\worker-3'
        $listPath = Join-Path $TestDrive 'plain-list.txt'
        @(
            "worktree $secondWorktree"
            'HEAD synthetic-revision'
            "worktree $outsideWorktree"
            "worktree $firstWorktree"
        ) | Set-Content -LiteralPath $listPath

        $reportedWorktrees = @(& $script:staleWorktreesPath -ListFile $listPath -Under $worktreeRoot)

        $reportedWorktrees.Count | Should -Be 2
        $reportedWorktrees[0] | Should -Be "$firstWorktree gone"
        $reportedWorktrees[1] | Should -Be "$secondWorktree gone"
    }
    It 'reports none and exits successfully for an empty list' {
        $listPath = Join-Path $TestDrive 'empty-list.txt'
        [System.IO.File]::WriteAllText($listPath, '')

        $reportedWorktrees = @(& $script:staleWorktreesPath -ListFile $listPath -Under $TestDrive)
        $scriptExitCode = $LASTEXITCODE

        $reportedWorktrees.Count | Should -Be 1
        $reportedWorktrees[0] | Should -Be 'none'
        $scriptExitCode | Should -Be 0
    }
    It 'reports a missing list and exits with code two' {
        $listPath = Join-Path $TestDrive 'missing-list.txt'

        $reportedWorktrees = @(& $script:staleWorktreesPath -ListFile $listPath -Under $TestDrive)
        $scriptExitCode = $LASTEXITCODE

        $reportedWorktrees.Count | Should -Be 1
        $reportedWorktrees[0] | Should -Be 'list missing'
        $scriptExitCode | Should -Be 2
    }
}

Describe 'Worktree lexical scope' {
    It 'does not include a case-distinct or prefix-sharing Unix sibling' -Skip:$IsWindows {
        $tool = Join-Path $PSScriptRoot '../bin/stale-worktrees.ps1'
        $scope = Join-Path $TestDrive 'scope'
        $inside = Join-Path $scope 'inside'
        $caseSibling = Join-Path $TestDrive 'SCOPE/outside'
        $prefixSibling = Join-Path $TestDrive 'scope-other/outside'
        $list = Join-Path $TestDrive 'list.txt'
        @($inside, $caseSibling, $prefixSibling) | ForEach-Object { "worktree $_" } | Set-Content $list
        (& pwsh -NoProfile -NonInteractive -File $tool -ListFile $list -Under $scope) |
            Should -BeExactly "$inside gone"
        $LASTEXITCODE | Should -Be 0
    }
}
