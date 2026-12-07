BeforeAll {
    $queueScript = Join-Path $PSScriptRoot '..\bin\queue.ps1'

    function Invoke-QueueScript {
        param([string]$Queue, [string[]]$Arguments)
        $output = & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -NonInteractive -File $queueScript -Queue $Queue @Arguments 2>&1
        [pscustomobject]@{ Output = @($output); ExitCode = $LASTEXITCODE }
    }

    function Write-QueueRecord {
        param([string]$Queue, [string]$State, [string]$Id)
        $stateDirectory = Join-Path $Queue $State
        New-Item -ItemType Directory -Force -Path $stateDirectory | Out-Null
        $record = [ordered]@{
            id = $Id
            itemId = "$Id-item"
            attempts = 0
            maxAttempts = 3
            step = 0
            stepFails = 0
            notes = @()
            history = @()
        }
        $record | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $stateDirectory "$Id.json") -Encoding utf8
    }
}

Describe 'queue reject close' {
    BeforeEach {
        $queue = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $queue | Out-Null
    }

    It 'reject without -Close restores pending' {
        Write-QueueRecord $queue 'done' 'piece-1'

        $result = Invoke-QueueScript $queue @('reject', '-Id', 'piece-1', '-Reason', 'needs revision')

        $result.ExitCode | Should -Be 0
        (Test-Path (Join-Path $queue 'pending/piece-1.json')) | Should -BeTrue
        (Test-Path (Join-Path $queue 'failed/piece-1.json')) | Should -BeFalse
    }

    It 'reject -Close moves done to failed and never pending' {
        Write-QueueRecord $queue 'done' 'piece-2'

        $result = Invoke-QueueScript $queue @('reject', '-Id', 'piece-2', '-Reason', 'not acceptable', '-Close')

        $result.ExitCode | Should -Be 0
        (Test-Path (Join-Path $queue 'failed/piece-2.json')) | Should -BeTrue
        (Test-Path (Join-Path $queue 'pending/piece-2.json')) | Should -BeFalse
        (Get-ChildItem (Join-Path $queue 'slots') -Filter '*.json' -ErrorAction SilentlyContinue).Count | Should -Be 0
    }

    It 'stores closed and reason data and a history entry' {
        Write-QueueRecord $queue 'done' 'piece-3'

        $result = Invoke-QueueScript $queue @('reject', '-Id', 'piece-3', '-Reason', 'bad output', '-Close')
        $record = Get-Content -Raw (Join-Path $queue 'failed/piece-3.json') | ConvertFrom-Json

        $result.ExitCode | Should -Be 0
        $record.closed | Should -BeTrue
        $record.reason | Should -Be 'bad output'
        @($record.history | Where-Object { $_.state -eq 'failed' -and $_.closed -eq $true -and $_.reason -eq 'bad output' }).Count | Should -Be 1
    }

    It 'reject -Close for an id not in done exits non-zero and moves nothing' {
        $result = Invoke-QueueScript $queue @('reject', '-Id', 'missing', '-Reason', 'not found', '-Close')

        $result.ExitCode | Should -Not -Be 0
        (Get-ChildItem -Path $queue -Recurse -File -ErrorAction SilentlyContinue).Count | Should -Be 0
    }

    It 'does not reject a record whose source is already failed' {
        Write-QueueRecord $queue 'failed' 'piece-failed'

        $result = Invoke-QueueScript $queue @('reject', '-Id', 'piece-failed', '-Reason', 'already failed', '-Close')

        $result.ExitCode | Should -Not -Be 0
        (Test-Path (Join-Path $queue 'failed/piece-failed.json')) | Should -BeTrue
        (Test-Path (Join-Path $queue 'pending/piece-failed.json')) | Should -BeFalse
    }

    It 'increments failed after close while pending stays unchanged' {
        Write-QueueRecord $queue 'done' 'piece-4'
        Write-QueueRecord $queue 'pending' 'piece-5'

        $result = Invoke-QueueScript $queue @('reject', '-Id', 'piece-4', '-Reason', 'close it', '-Close')
        $status = Invoke-QueueScript $queue @('status')
        $statusText = $status.Output -join "`n"

        $result.ExitCode | Should -Be 0
        $status.ExitCode | Should -Be 0
        $statusText | Should -Match 'pending=1'
        $statusText | Should -Match 'failed=1'
    }
}
