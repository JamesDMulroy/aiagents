Describe 'stale-worktrees' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\stale-worktrees.ps1'
        $testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('stale-worktrees-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $testRoot | Out-Null
    }

    AfterAll {
        if (Test-Path -LiteralPath $testRoot) {
            Remove-Item -LiteralPath $testRoot -Recurse -Force
        }
    }

    It 'reports old worktrees under the requested path sorted by path' {
        $under = Join-Path $testRoot 'under'
        $oldB = Join-Path $under 'b'
        $oldA = Join-Path $under 'a'
        $new = Join-Path $under 'new'
        New-Item -ItemType Directory -Path $oldB, $oldA, $new -Force | Out-Null
        [System.IO.Directory]::SetLastWriteTime($oldB, [datetime]::Now.AddDays(-4))
        [System.IO.Directory]::SetLastWriteTime($oldA, [datetime]::Now.AddDays(-3))
        [System.IO.Directory]::SetLastWriteTime($new, [datetime]::Now.AddHours(-1))
        $listFile = Join-Path $testRoot 'worktrees.txt'
        @("worktree $oldB", "worktree $new", "worktree $oldA") | Set-Content -LiteralPath $listFile

        $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -ListFile $listFile -Under $under -Days 2

        $output | Should -HaveCount 2
        $output[0] | Should -Match ([regex]::Escape($oldA) + ' \d+d$')
        $output[1] | Should -Match ([regex]::Escape($oldB) + ' \d+d$')
    }

    It 'reports gone worktrees and prints none when no worktrees are stale' {
        $under = Join-Path $testRoot 'none'
        New-Item -ItemType Directory -Path $under -Force | Out-Null
        $gone = Join-Path $under 'gone'
        $listFile = Join-Path $testRoot 'none.txt'
        "worktree $gone" | Set-Content -LiteralPath $listFile

        $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -ListFile $listFile -Under $under -Days 2
        $output | Should -Be ($gone + ' gone')

        'worktree outside' | Set-Content -LiteralPath $listFile
        $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -ListFile $listFile -Under $under -Days 2
        $output | Should -Be 'none'
    }

    It 'returns exit code 2 when the list file is missing' {
        $missing = Join-Path $testRoot 'missing.txt'

        $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -ListFile $missing -Under $testRoot 2>&1

        $LASTEXITCODE | Should -Be 2
        ($output -join "`n") | Should -Match 'list missing'
    }
}
