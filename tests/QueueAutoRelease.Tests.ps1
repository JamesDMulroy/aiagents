BeforeAll {
    function New-QueueFixture {
        param(
            [string]$Name = 'piece-1',
            [hashtable]$Piece,
            [object[]]$Events = @()
        )

        $queue = Join-Path $TestDrive ('queue-' + [guid]::NewGuid().ToString('N'))
        foreach ($state in @('pending', 'running', 'done', 'accepted', 'failed', 'held')) {
            $null = New-Item -ItemType Directory -Force (Join-Path $queue $state)
        }

        if ($null -eq $Piece) {
            $Piece = @{
                id = $Name
                status = 'failed'
                attempts = 2
                maxAttempts = 3
                notes = @()
                history = @(
                    @{
                        check = 'test-first'
                        exitCode = 1
                        failure = 'test-first'
                    }
                )
            }
        }

        $Piece | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $queue 'failed' "$Name.json") -Encoding utf8
        $Events | ForEach-Object {
            $_ | ConvertTo-Json -Compress -Depth 8 | Add-Content -LiteralPath (Join-Path $queue 'events.jsonl') -Encoding utf8
        }
        return $queue
    }

    function Get-QueuePiece {
        param([string]$Queue, [string]$State, [string]$Id)
        $path = Join-Path $Queue $State "$Id.json"
        if (-not (Test-Path -LiteralPath $path)) { return $null }
        return Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    }

    function Get-QueueEvents {
        param([string]$Queue)
        $path = Join-Path $Queue 'events.jsonl'
        if (-not (Test-Path -LiteralPath $path)) { return @() }
        return @(Get-Content -LiteralPath $path | Where-Object { $_ } | ConvertFrom-Json)
    }

    function Invoke-Release {
        param([string]$Id, [string]$Queue, [string]$Note)
        $script = Join-Path $PSScriptRoot '..' 'bin' 'queue.ps1'
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = (Get-Command pwsh -CommandType Application).Source
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.ArgumentList.Add('-NoProfile')
        $psi.ArgumentList.Add('-NonInteractive')
        $psi.ArgumentList.Add('-File')
        $psi.ArgumentList.Add($script)
        $psi.ArgumentList.Add('release')
        $psi.ArgumentList.Add('-Queue')
        $psi.ArgumentList.Add($Queue)
        $psi.ArgumentList.Add('-Id')
        $psi.ArgumentList.Add($Id)
        $psi.ArgumentList.Add('-Note')
        $psi.ArgumentList.Add($Note)
        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $psi
        $null = $process.Start()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        [pscustomobject]@{
            ExitCode = $process.ExitCode
            Stdout = $stdout
            Stderr = $stderr
        }
    }
}

Describe 'Invoke-QueueRelease automatic test-first release' {
    It 'releases a test-first-only failure once, resets attempts, and records the note' {
        $queue = New-QueueFixture

        $result = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'retry after test-first failure'

        $result | Should -Not -BeNullOrEmpty
        $result.ExitCode | Should -Be 0
        (Get-QueuePiece $queue 'pending' 'piece-1').status | Should -Be 'pending'
        (Get-QueuePiece $queue 'pending' 'piece-1').attempts | Should -Be 0
        (Get-QueuePiece $queue 'pending' 'piece-1').notes | Should -Contain 'retry after test-first failure'
        $events = @(Get-QueueEvents $queue)
        @($events | Where-Object event -eq 'released').Count | Should -Be 1
        $releaseEvent = $events | Where-Object event -eq 'released' | Select-Object -Last 1
        $releaseEvent.id | Should -Be 'piece-1'
        $releaseEvent.note | Should -Be 'retry after test-first failure'
    }

    It 'does not grant a second release for the same failure' {
        $queue = New-QueueFixture
        $first = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'first release'
        $first.ExitCode | Should -Be 0

        $second = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'second release'
        $second.ExitCode | Should -Not -Be 0
        (Get-QueuePiece $queue 'pending' 'piece-1').attempts | Should -Be 0
        @((Get-QueueEvents $queue) | Where-Object event -eq 'released').Count | Should -Be 1
    }

    It 'writes a review event and leaves other failures unreleased' {
        $piece = @{
            id = 'piece-1'
            status = 'failed'
            attempts = 2
            maxAttempts = 3
            notes = @()
            history = @(@{ check = 'integration'; exitCode = 1; failure = 'integration' })
        }
        $queue = New-QueueFixture -Piece $piece

        $result = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'needs review'
        $result.ExitCode | Should -Not -Be 0

        (Get-QueuePiece $queue 'failed' 'piece-1').status | Should -Be 'failed'
        (Get-QueuePiece $queue 'failed' 'piece-1').attempts | Should -Be 2
        $review = @(Get-QueueEvents $queue) | Where-Object event -eq 'review'
        $review.Count | Should -Be 1
        $review[0].id | Should -Be 'piece-1'
        $review[0].note | Should -Be 'needs review'
    }

    It 'rejects malformed or missing piece data with a diagnostic and nonzero error behavior' {
        $queue = Join-Path $TestDrive 'malformed'
        $null = New-Item -ItemType Directory -Force (Join-Path $queue 'failed')
        '{"attempts":"not-an-integer"}' | Set-Content -LiteralPath (Join-Path $queue 'failed/piece-1.json') -Encoding utf8

        try {
            $result = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'bad data'
            $result.ExitCode | Should -Not -Be 0
            ($result.Stdout + $result.Stderr) | Should -Match '(?i)(malformed|invalid|missing|piece|data)'
        } catch {
            $_.Exception.Message | Should -Match '(?i)(malformed|invalid|missing|piece|data)'
        }

        $missing = Invoke-Release -Id 'missing-piece' -Queue $queue -Note 'missing data'
        $missing.ExitCode | Should -Not -Be 0
        ($missing.Stdout + $missing.Stderr) | Should -Match '(?i)(missing|piece|not found|cannot|does not exist)'
    }

    It 'preserves unrelated queue records' {
        $queue = New-QueueFixture
        $other = @{ id = 'piece-2'; status = 'failed'; attempts = 1; notes = @('keep') }
        $other | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $queue 'failed/piece-2.json') -Encoding utf8

        $result = Invoke-Release -Id 'piece-1' -Queue $queue -Note 'release one'
        $result.ExitCode | Should -Be 0

        $preserved = Get-QueuePiece $queue 'failed' 'piece-2'
        $preserved.id | Should -Be 'piece-2'
        $preserved.status | Should -Be 'failed'
        $preserved.attempts | Should -Be 1
        $preserved.notes | Should -Contain 'keep'
    }
}
