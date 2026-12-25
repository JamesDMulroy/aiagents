#requires -Version 7.0

Describe 'qc-tick gap coverage' {
    BeforeAll {
        $script:qcTick = Join-Path $PSScriptRoot '..\bin\qc-tick.ps1'
        $script:tempRoot = Join-Path (Join-Path $PSScriptRoot '..') '.tmp\qc-tick-gap'
        New-Item -ItemType Directory -Path $script:tempRoot -Force | Out-Null
    }

    AfterAll {
        Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'names a queue that does not exist' {
        $queue = Join-Path $script:tempRoot 'plain'

        (& $script:qcTick -Queue $queue -To reviewer) | Should -Match '^qc-tick: no such queue'
    }

    It 'reports zero reviewed when the done input is empty' {
        $queue = Join-Path $script:tempRoot 'empty'
        New-Item -ItemType Directory -Path (Join-Path $queue 'done') -Force | Out-Null

        (& $script:qcTick -Queue $queue -To reviewer) | Should -Be 'qc-tick: 0 reviewed'
    }

    It 'does not review queued work at the zero Max boundary' {
        $queue = Join-Path $script:tempRoot 'boundary'
        $done = Join-Path $queue 'done'
        New-Item -ItemType Directory -Path $done -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $done 'piece.json') -Value '{"id":"piece-1","files":[]}'

        (& $script:qcTick -Queue $queue -Max 0 -To reviewer) | Should -Be 'qc-tick: 0 reviewed'
    }

    It 'rejects an unsupported Effort value with a validation message' {
        $queue = Join-Path $script:tempRoot 'bad-input'

        { & $script:qcTick -Queue $queue -To reviewer -Effort invalid } |
            Should -Throw '*does not belong to the set*'
    }
}
