#requires -Version 7.0

Describe 'queue slot reservations' {
    It 'holds one exclusive slot through production, checking, and inline review' {
        # The Windows regression intentionally caps the Job Object at 8%; allow bounded cold starts.
        $repo = Split-Path -Parent $PSScriptRoot
        $fixtureBin = Join-Path $TestDrive 'bin'
        $queue = Join-Path $TestDrive 'queue'
        $markers = Join-Path $TestDrive 'markers'
        $null = New-Item -ItemType Directory -Force -Path $fixtureBin, $markers
        Set-Content -LiteralPath (Join-Path $TestDrive 'fixture.md') -Value 'fixture brief'
        Set-Content -LiteralPath (Join-Path $TestDrive 'fixture.txt') -Value 'fixture'
        $localConfig = Join-Path $TestDrive 'localappdata/AIAgents'
        $null = New-Item -ItemType Directory -Force -Path $localConfig
        [ordered]@{
            workers = [ordered]@{ cj = 'cj' }
            levels = [ordered]@{ '1' = [ordered]@{ what = 'logic'; effort = 'low'; ladder = @() } }
            level1Files = '\.(md|txt)$'
            noSecurityWork = @()
            securityNames = '(?i)(auth|login|passw|secret|token)'
            qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $localConfig 'routing.json') -Encoding utf8NoBOM
        @{ allowed = @('cj') } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $localConfig 'worker-policy.json') -Encoding utf8NoBOM

        Copy-Item -LiteralPath (Join-Path $repo 'bin/queue.ps1') -Destination $fixtureBin
        foreach ($helper in 'piece.ps1', 'placement.ps1', 'check-command.ps1', 'owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'session-lease.ps1', 'repository-lease.ps1', 'qc-tick.ps1') {
            $source = Join-Path $repo "bin/$helper"
            if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $fixtureBin }
        }

        $qc = @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]] $Args)
$root = $env:QUEUE_TEST_MARKERS
Set-Content -LiteralPath (Join-Path $root 'review.ready') -Value 'ready'
$deadline = [DateTime]::UtcNow.AddSeconds(90)
while (-not (Test-Path -LiteralPath (Join-Path $root 'review.release'))) {
    if ([DateTime]::UtcNow -ge $deadline) { exit 71 }
    Start-Sleep -Milliseconds 50
}
exit 0
'@
        Set-Content -LiteralPath (Join-Path $fixtureBin 'qc-tick.ps1') -Value $qc -Encoding utf8

        $gate = Join-Path $fixtureBin 'reservation-gate.ps1'
        @'
param([string] $Dir, [string[]] $Files, [string] $BriefFile, [string] $To,
    [string] $Model, [string] $Effort, [string] $Check, [int] $CheckTimeoutMin,
    [switch] $Doc, [string] $Session)
$root = $env:QUEUE_TEST_MARKERS
function Wait-Marker([string] $name) {
    Set-Content -LiteralPath (Join-Path $root "$name.ready") -Value 'ready'
    $deadline = [DateTime]::UtcNow.AddSeconds(90)
    while (-not (Test-Path -LiteralPath (Join-Path $root "$name.release"))) {
        if ([DateTime]::UtcNow -ge $deadline) { exit 72 }
        Start-Sleep -Milliseconds 50
    }
}
Wait-Marker 'production'
Wait-Marker 'checking'
exit 0
'@ | Set-Content -LiteralPath $gate -Encoding utf8

        $oldMarkers = $env:QUEUE_TEST_MARKERS
        $oldLocalAppData = $env:LOCALAPPDATA
        $env:QUEUE_TEST_MARKERS = $markers
        $env:LOCALAPPDATA = Split-Path $localConfig -Parent
        $script:owned = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()

        function Start-QueueProcess {
            param([string[]] $Arguments)
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = (Join-Path $PSHOME 'pwsh.exe')
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.Arguments = '-NoProfile -NonInteractive -File "{0}" {1}' -f (Join-Path $fixtureBin 'queue.ps1'), (($Arguments | ForEach-Object { '"{0}"' -f ($_ -replace '"', '\"') }) -join ' ')
            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $psi
            [void]$process.Start()
            [void]$script:owned.Add($process)
            return $process
        }

        function Wait-Ready([string] $name, [System.Diagnostics.Process] $process) {
            $path = Join-Path $markers "$name.ready"
            $deadline = [DateTime]::UtcNow.AddSeconds(90)
            while (-not (Test-Path -LiteralPath $path)) {
                if ([DateTime]::UtcNow -ge $deadline) {
                    if ($null -ne $process -and $process.HasExited) {
                        $detail = $process.StandardOutput.ReadToEnd() + "`n" + $process.StandardError.ReadToEnd()
                        $slotState = Get-Content -Raw -LiteralPath (Join-Path $queue 'slots/reserved.json') -ErrorAction SilentlyContinue
                        $events = Get-Content -Raw -LiteralPath (Join-Path $queue 'events.jsonl') -ErrorAction SilentlyContinue
                        $states = Get-ChildItem -LiteralPath $queue -Filter '*.json' -File -Recurse -ErrorAction SilentlyContinue |
                            ForEach-Object { $_.FullName.Substring($queue.Length + 1) }
                        $held = Get-Content -Raw -LiteralPath (Join-Path $queue 'held/reservation-piece.json') -ErrorAction SilentlyContinue | ConvertFrom-Json -AsHashtable -ErrorAction SilentlyContinue
                        $attemptLog = if ($held -and $held.history -and $held.history[-1].log) {
                            Get-Content -Raw -LiteralPath $held.history[-1].log -ErrorAction SilentlyContinue
                        }
                        throw "Timed out waiting for $name.ready; exit=$($process.ExitCode) output=$detail slot=$slotState events=$events attempt=$attemptLog files=$($states -join ',')"
                    }
                    $slotState = Get-Content -Raw -LiteralPath (Join-Path $queue 'slots/reserved.json') -ErrorAction SilentlyContinue
                    $events = Get-Content -Raw -LiteralPath (Join-Path $queue 'events.jsonl') -ErrorAction SilentlyContinue
                    $states = Get-ChildItem -LiteralPath $queue -Filter '*.json' -File -Recurse -ErrorAction SilentlyContinue |
                        ForEach-Object { $_.FullName.Substring($queue.Length + 1) }
                    throw "Timed out waiting for $name.ready; primary process is still running; slot=$slotState events=$events files=$($states -join ',')"
                }
                Start-Sleep -Milliseconds 50
            }
        }

        function Invoke-Contender {
            $p = Start-QueueProcess @('work', '-Queue', $queue, '-Slot', 'reserved', '-Gate', $gate)
            if (-not $p.WaitForExit(60000)) { throw 'contender queue process did not exit within 60 seconds' }
            $text = $p.StandardOutput.ReadToEnd() + "`n" + $p.StandardError.ReadToEnd()
            [pscustomobject]@{ ExitCode = $p.ExitCode; Output = $text }
        }

        try {
            $add = Start-QueueProcess @('add', '-Queue', $queue, '-Id', 'reservation-piece', '-ItemId', 'reservation-item', '-To', 'cj', '-Model', 'gpt-reserve', '-Effort', 'low', '-Dir', $TestDrive, '-Files', 'fixture.txt', '-Check', 'exit 0', '-BriefFile', (Join-Path $TestDrive 'fixture.md'))
            if (-not $add.WaitForExit(60000)) { throw 'queue add process did not exit within 60 seconds' }
            $addOutput = $add.StandardOutput.ReadToEnd() + "`n" + $add.StandardError.ReadToEnd()
            $add.ExitCode | Should -Be 0 -Because $addOutput

            $primary = Start-QueueProcess @('work', '-Queue', $queue, '-Slot', 'reserved', '-Gate', $gate)
            Wait-Ready 'production' $primary
            $blockedProduction = Invoke-Contender
            $blockedProduction.ExitCode | Should -Not -Be 0
            $blockedProduction.Output | Should -Match 'Slot reserved already reserved or unavailable'

            Set-Content -LiteralPath (Join-Path $markers 'production.release') -Value 'release'
            Wait-Ready 'checking'
            $blockedChecking = Invoke-Contender
            $blockedChecking.ExitCode | Should -Not -Be 0
            $blockedChecking.Output | Should -Match 'Slot reserved already reserved or unavailable'

            Set-Content -LiteralPath (Join-Path $markers 'checking.release') -Value 'release'
            Wait-Ready 'review'
            $blockedReview = Invoke-Contender
            $blockedReview.ExitCode | Should -Not -Be 0
            $blockedReview.Output | Should -Match 'Slot reserved already reserved or unavailable'

            Set-Content -LiteralPath (Join-Path $markers 'review.release') -Value 'release'
            if (-not $primary.WaitForExit(60000)) { throw 'primary queue process did not exit within 60 seconds' }
            $primary.ExitCode | Should -Be 0

            $after = Invoke-Contender
            $after.ExitCode | Should -Be 0
        }
        finally {
            if ($null -ne $script:owned) {
                foreach ($process in @($script:owned)) {
                    if ($null -ne $process -and -not $process.HasExited) {
                        $process.Kill()
                        if (-not $process.WaitForExit(10000)) { throw "owned test process $($process.Id) did not exit after kill" }
                    }
                    if ($null -ne $process) { $process.Dispose() }
                }
            }
            $env:QUEUE_TEST_MARKERS = $oldMarkers
            $env:LOCALAPPDATA = $oldLocalAppData
        }
    }
}
