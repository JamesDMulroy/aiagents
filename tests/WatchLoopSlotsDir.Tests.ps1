Describe 'Watch loop slot report arguments' {
    BeforeEach {
        $watchScript = Join-Path $TestDrive 'watch.ps1'
        $queueScript = Join-Path $TestDrive 'queue.ps1'
        $reportScript = Join-Path $TestDrive 'slot-report.ps1'
        $configFile = Join-Path $TestDrive 'config.json'
        $slotsFile = Join-Path $TestDrive 'slots.json'
        $slotsDir = Join-Path $TestDrive 'slot folder'
        $logFile = Join-Path $TestDrive 'watch.log'
        $eventFile = Join-Path $TestDrive "$([guid]::NewGuid()).events.log"
        $stopFile = Join-Path $TestDrive 'watch.stop'
        $quietScript = @'
param([Parameter(ValueFromRemainingArguments)]$Rest)
exit 0
'@
        Set-Content -LiteralPath $watchScript,$queueScript -Value $quietScript -Encoding utf8NoBOM
        Set-Content -LiteralPath $reportScript -Encoding utf8NoBOM -Value @'
param([Parameter(ValueFromRemainingArguments)]$Rest)
$Rest -join ' '
exit 0
'@
        Set-Content -LiteralPath $configFile,$slotsFile -Value '{}' -Encoding utf8NoBOM
        New-Item -ItemType Directory -Path $slotsDir -Force | Out-Null

        $loopInvocation = @(
            '-NoProfile', '-NonInteractive', '-File',
            (Join-Path $PSScriptRoot '../bin/watch-loop.ps1'),
            '-WatchScript', $watchScript,
            '-Queue', $TestDrive,
            '-MaxCycles', '1', '-PauseSeconds', '0',
            '-StopFile', $stopFile,
            '-LogFile', $logFile, '-EventFile', $eventFile,
            '-SlotReportScript', $reportScript,
            '-SlotReportConfig', $configFile
        )
    }

    It 'forwards <SlotParameter> to the slot report' -TestCases @(
        @{ SlotParameter = '-SlotsDir' }
        @{ SlotParameter = '-SlotsFile' }
    ) {
        param($SlotParameter)

        $slotPath = if ($SlotParameter -eq '-SlotsDir') { $slotsDir } else { $slotsFile }
        $loopInvocation += @($SlotParameter, $slotPath)
        $processStart = [System.Diagnostics.ProcessStartInfo]::new()
        $processStart.FileName = Join-Path $PSHOME 'pwsh.exe'
        $processStart.UseShellExecute = $false
        $processStart.CreateNoWindow = $true
        $processStart.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $processStart.RedirectStandardOutput = $true
        $processStart.RedirectStandardError = $true
        foreach ($argument in $loopInvocation) {
            $processStart.ArgumentList.Add($argument)
        }
        $loopProcess = [System.Diagnostics.Process]::new()
        $loopProcess.StartInfo = $processStart
        try {
            $loopProcess.Start() | Should -BeTrue
            $stdoutTask = $loopProcess.StandardOutput.ReadToEndAsync()
            $stderrTask = $loopProcess.StandardError.ReadToEndAsync()
            $loopProcess.WaitForExit()
            $stdout = $stdoutTask.GetAwaiter().GetResult()
            $stderr = $stderrTask.GetAwaiter().GetResult()
            $loopProcess.ExitCode | Should -Be 0 -Because "$stdout $stderr"
        } finally {
            $loopProcess.Dispose()
        }

        $slotLines = @(Get-Content -LiteralPath $eventFile | Where-Object { $_ -match 'slot-fill' })
        $slotLines.Count | Should -Be 1
        $slotLines[0] | Should -Match 'slot-fill exit=0'
        $slotLines[0] | Should -Match ([regex]::Escape($SlotParameter))
        $slotLines[0] | Should -Match ([regex]::Escape($slotPath))
        if ($SlotParameter -eq '-SlotsFile') {
            $slotLines[0] | Should -Not -Match '-SlotsDir'
        }
    }
}
