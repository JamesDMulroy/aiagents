#requires -Version 7.0

Describe 'harness-use-check ledger scan' {
    BeforeAll {
        $script:harnessPath = Join-Path $PSScriptRoot '..\bin\harness-use-check.ps1'
        $script:harnessBody = [IO.File]::ReadAllText($script:harnessPath) -replace '(?m)^\s*exit 0\s*$', ''
    }

    It 'counts recent ledger entries by worker' {
        $ledger = New-TemporaryFile
        try {
            @(
                (@{ to = 'worker-a'; timestamp = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress)
                (@{ to = 'worker-a'; timestamp = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress)
                (@{ to = 'worker-b'; timestamp = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress)
            ) | Set-Content -LiteralPath $ledger -Encoding utf8

            $output = & ([scriptblock]::Create($script:harnessBody)) -Ledger $ledger -Expect 'worker-a,worker-b'

            $output | Should -Contain 'worker-a: 2'
            $output | Should -Contain 'worker-b: 1'
        } finally {
            Remove-Item -LiteralPath $ledger -Force
        }
    }

    It 'produces no output for an empty ledger' {
        $ledger = New-TemporaryFile
        try {
            $output = & ([scriptblock]::Create($script:harnessBody)) -Ledger $ledger

            @($output).Count | Should -Be 0
        } finally {
            Remove-Item -LiteralPath $ledger -Force
        }
    }

    It 'accepts zero hours as the boundary and excludes an older entry' {
        $ledger = New-TemporaryFile
        try {
            (@{ to = 'worker-a'; timestamp = [datetime]::UtcNow.AddMinutes(-1).ToString('o') } | ConvertTo-Json -Compress) |
                Set-Content -LiteralPath $ledger -Encoding utf8

            $output = & ([scriptblock]::Create($script:harnessBody)) -Ledger $ledger -Hours 0 -Expect worker-a

            $output | Should -Contain 'worker-a: 0'
            $output | Should -Contain 'UNUSED: worker-a'
        } finally {
            Remove-Item -LiteralPath $ledger -Force
        }
    }

    It 'ignores malformed JSON and still reports a valid record' {
        $ledger = New-TemporaryFile
        try {
            @(
                '{not-json'
                (@{ to = 'worker-a'; timestamp = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress)
            ) | Set-Content -LiteralPath $ledger -Encoding utf8

            { & ([scriptblock]::Create($script:harnessBody)) -Ledger $ledger } | Should -Not -Throw
            $output = & ([scriptblock]::Create($script:harnessBody)) -Ledger $ledger

            $output | Should -Contain 'worker-a: 1'
        } finally {
            Remove-Item -LiteralPath $ledger -Force
        }
    }
}
