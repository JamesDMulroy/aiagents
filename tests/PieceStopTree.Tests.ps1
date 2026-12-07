BeforeAll {
    $pieceSource = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../bin/piece.ps1') -Raw
    $ownedMatch = [regex]::Match($pieceSource, '(?ms)^function Get-OwnedTree\([^\r\n]*\)\s*\{.*?^\}')
    if (-not $ownedMatch.Success) { throw 'Get-OwnedTree function was not found.' }
    Invoke-Expression $ownedMatch.Value
    $stopMatch = [regex]::Match($pieceSource, '(?ms)^function Stop-Tree\([^\r\n]*\)\s*\{.*?^\}')
    if (-not $stopMatch.Success) { throw 'Stop-Tree function was not found.' }
    $stopTreeText = $stopMatch.Value
}

Describe 'Get-OwnedTree' {
    It 'returns descendants deepest first and then the root' {
        $list = @(
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; CreationDate = [datetime]'2026-12-06 10:00' }
            [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 10:01' }
            [pscustomobject]@{ ProcessId = 102; ParentProcessId = 101; CreationDate = [datetime]'2026-12-06 10:02' }
        )

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @(102, 101, 100)
    }

    It 'excludes a reused parent id and its descendants' {
        $list = @(
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; CreationDate = [datetime]'2026-12-06 10:00' }
            [pscustomobject]@{ ProcessId = 200; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 09:00' }
            [pscustomobject]@{ ProcessId = 201; ParentProcessId = 200; CreationDate = [datetime]'2026-12-06 10:05' }
        )

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @(100)
    }

    It 'includes a child created at exactly the root time' {
        $list = @(
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; CreationDate = [datetime]'2026-12-06 10:00' }
            [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 10:00' }
        )

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @(101, 100)
    }

    It 'never returns process ids 0 or 4' {
        $list = @(
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; CreationDate = [datetime]'2026-12-06 10:00' }
            [pscustomobject]@{ ProcessId = 0; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 10:01' }
            [pscustomobject]@{ ProcessId = 4; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 10:01' }
        )

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @(100)
    }

    It 'ends on a loop and returns each process id once' {
        $list = @(
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 301; CreationDate = [datetime]'2026-12-06 10:01' }
            [pscustomobject]@{ ProcessId = 301; ParentProcessId = 300; CreationDate = [datetime]'2026-12-06 10:02' }
        )

        @(Get-OwnedTree -Root 300 -Snapshot $list) | Should -Be @(301, 300)
    }

    It 'returns empty when the root is missing' {
        $list = @([pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = [datetime]'2026-12-06 10:01' })

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @()
    }

    It 'excludes a child without a creation date' {
        $list = @(
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 1; CreationDate = [datetime]'2026-12-06 10:00' }
            [pscustomobject]@{ ProcessId = 101; ParentProcessId = 100; CreationDate = $null }
        )

        @(Get-OwnedTree -Root 100 -Snapshot $list) | Should -Be @(100)
    }

    It 'uses Get-OwnedTree and does not filter only by the root parent id' {
        $stopTreeText | Should -Match 'Get-OwnedTree'
        $stopTreeText | Should -Not -Match 'ParentProcessId=\$Root'
    }
}
