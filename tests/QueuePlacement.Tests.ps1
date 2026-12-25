BeforeAll {
    $script:queuePlacementPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin/queue.ps1'

    function Invoke-QueuePlacement {
        param([string[]] $Arguments)

        $pwshPath = (Get-Command pwsh).Source
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $pwshPath
        # The stub gate uses fictional workers. Keep placement independent of
        # the machine's real worker allowlist and any other queues.
        $startInfo.Environment['LOCALAPPDATA'] = $TestDrive
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        [void] $startInfo.ArgumentList.Add('-NoProfile')
        [void] $startInfo.ArgumentList.Add('-File')
        [void] $startInfo.ArgumentList.Add($script:queuePlacementPath)
        foreach ($argument in $Arguments) { [void] $startInfo.ArgumentList.Add($argument) }

        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        [void] $process.Start()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        [pscustomobject]@{ Text = $stdout + $stderr; ExitCode = $process.ExitCode }
    }

    function Write-QueuePlacementJson {
        param([string] $Path, [object] $Value)
        [System.IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 10 -Compress), [System.Text.UTF8Encoding]::new($false))
    }

    function New-QueuePlacementFixture {
        param([string] $To, [string] $Helper, [switch] $NoSettingsFile)

        $queuePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $piecePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.jsonl')
        $markerPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.called')
        $gatePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
        $settingsPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        $briefPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.md')
        [System.IO.File]::WriteAllText($briefPath, 'Complete the assigned piece.', [System.Text.UTF8Encoding]::new($false))
        $piece = @{ id = 'piece-a'; itemId = 'item-a'; to = $To; pin = $true; model = 'model-a'; effort = 'low'; dir = $TestDrive; files = @('a.txt'); check = 'true'; briefFile = $briefPath }
        if ($Helper) { $piece.helper = $Helper }
        [System.IO.File]::WriteAllText($piecePath, ($piece | ConvertTo-Json -Compress -Depth 10) + "`n", [System.Text.UTF8Encoding]::new($false))
        $gateSource = "Set-Content -LiteralPath '$markerPath' -Value called -NoNewline; exit 0"
        [System.IO.File]::WriteAllText($gatePath, $gateSource, [System.Text.UTF8Encoding]::new($false))
        if (-not $NoSettingsFile) {
            $settings = '{ "thisMachine": "box-a", "machines": { "box-a": { "available": ["worker-a"] }, "box-b": { "available": ["worker-b"] } }, "helpers": { "browser-review": { "machine": "box-b" } } }'
            [System.IO.File]::WriteAllText($settingsPath, $settings, [System.Text.UTF8Encoding]::new($false))
        }
        [pscustomobject]@{ Queue = $queuePath; From = $piecePath; Gate = $gatePath; Marker = $markerPath; Settings = $settingsPath }
    }

    function Invoke-QueuePlacementWork {
        param($Fixture)
        $importResult = Invoke-QueuePlacement @('import', '-Queue', $Fixture.Queue, '-From', $Fixture.From)
        if ($importResult.Text -notmatch 'imported 1') { throw $importResult.Text }
        $workResult = Invoke-QueuePlacement @('work', '-Queue', $Fixture.Queue, '-Slot', 'slot-a', '-Gate', $Fixture.Gate)
        $Fixture | Add-Member -NotePropertyName WorkResult -NotePropertyValue $workResult -Force
        $pieceFile = Get-ChildItem -LiteralPath $Fixture.Queue -Filter 'piece-a.json' -File -Recurse | Select-Object -First 1
        if ($pieceFile) {
            $piece = Get-Content -Raw -LiteralPath $pieceFile.FullName | ConvertFrom-Json -AsHashtable
            $piece.state = Split-Path (Split-Path $pieceFile.FullName -Parent) -Leaf
            return $piece
        }
        return $null
    }
}

Describe 'queue placement' {
    It 'leaves a helper piece pending on the wrong machine' {
        $fixture = New-QueuePlacementFixture -To 'worker-a' -Helper 'browser-review'
        $oldMachines = $env:AIAGENTS_MACHINES
        try {
            $env:AIAGENTS_MACHINES = $fixture.Settings
            $piece = Invoke-QueuePlacementWork $fixture
            $status = Invoke-QueuePlacement @('status', '-Queue', $fixture.Queue)
        } finally { $env:AIAGENTS_MACHINES = $oldMachines }

        $piece.state | Should -Be 'pending'
        Test-Path $fixture.Marker | Should -BeFalse
        $status.Text | Should -Match 'helper browser-review is on box-b'
    }

    It 'leaves a pinned piece pending when its worker is not on the machine' {
        $fixture = New-QueuePlacementFixture -To 'worker-b'
        $oldMachines = $env:AIAGENTS_MACHINES
        try {
            $env:AIAGENTS_MACHINES = $fixture.Settings
            $piece = Invoke-QueuePlacementWork $fixture
            $status = Invoke-QueuePlacement @('status', '-Queue', $fixture.Queue)
        } finally { $env:AIAGENTS_MACHINES = $oldMachines }

        $piece.state | Should -Be 'pending'
        Test-Path $fixture.Marker | Should -BeFalse
        $status.Text | Should -Match 'worker worker-b is not on box-a'
    }

    It 'runs a pinned piece whose worker is on the machine' {
        $fixture = New-QueuePlacementFixture -To 'worker-a'
        $oldMachines = $env:AIAGENTS_MACHINES
        try {
            $env:AIAGENTS_MACHINES = $fixture.Settings
            $null = Invoke-QueuePlacementWork $fixture
        } finally { $env:AIAGENTS_MACHINES = $oldMachines }

        Test-Path $fixture.Marker | Should -BeTrue -Because $fixture.WorkResult.Text
        (Get-ChildItem -LiteralPath (Join-Path $fixture.Queue 'pending') -Filter 'piece-a.json').Count | Should -Be 0
    }

    It 'runs every piece when there is no settings file' {
        $fixture = New-QueuePlacementFixture -To 'worker-b' -Helper 'browser-review' -NoSettingsFile
        $oldMachines = $env:AIAGENTS_MACHINES
        try {
            $env:AIAGENTS_MACHINES = $fixture.Settings
            $null = Invoke-QueuePlacementWork $fixture
        } finally { $env:AIAGENTS_MACHINES = $oldMachines }

        Test-Path $fixture.Marker | Should -BeTrue -Because $fixture.WorkResult.Text
    }
}
