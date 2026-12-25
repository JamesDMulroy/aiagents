#requires -Version 7.0
Describe 'remote-gate connection retries' {
    BeforeAll {
        $script:Gate = Join-Path $PSScriptRoot '..\bin\remote-gate.ps1'
        $script:OldLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $null = New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'AIAgents')
        $script:Fake = Join-Path $TestDrive 'fake-gate.ps1'
        Set-Content -LiteralPath $script:Fake -Value 'exit 0' -Encoding utf8NoBOM
        $script:Count = 0

        function Invoke-HiddenTool {
            param([string]$Exe, [string[]]$ToolArgs)
            $info = [Diagnostics.ProcessStartInfo]::new($Exe)
            $info.UseShellExecute = $false; $info.CreateNoWindow = $true
            $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
            $info.RedirectStandardInput = $true
            foreach ($value in $ToolArgs) { $info.ArgumentList.Add($value) }
            $process = [Diagnostics.Process]::Start($info)
            try {
                $process.StandardInput.Close()
                $stdout = $process.StandardOutput.ReadToEndAsync()
                $stderr = $process.StandardError.ReadToEndAsync()
                $process.WaitForExit()
                @{ code = $process.ExitCode; text = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult() }
            } finally { $process.Dispose() }
        }
        function New-Case {
            param([int]$Failures, [hashtable]$Extra = @{})
            $script:Count++
            $base = Join-Path $TestDrive "case$($script:Count)"
            $repo = Join-Path $base 'repo'
            $null = New-Item -ItemType Directory -Force $repo
            [IO.File]::WriteAllText((Join-Path $repo 'a.txt'), "one`n")
            foreach ($gitArgs in @(
                @('-C', $repo, 'init', '-q'),
                @('-C', $repo, 'config', 'core.autocrlf', 'false'),
                @('-C', $repo, 'add', '-A'),
                @('-C', $repo, '-c', 'user.name=t', '-c', 'user.email=t@localhost', 'commit', '-q', '-m', 'first')
            )) {
                $result = Invoke-HiddenTool -Exe 'git' -ToolArgs $gitArgs
                if ($result.code -ne 0) { throw "git setup failed: $($result.text)" }
            }
            $ssh = Join-Path $base 'fake-ssh.ps1'
            $scp = Join-Path $base 'fake-scp.ps1'
            $calls = Join-Path $base 'ssh-calls.txt'
            $fakeSsh = @'
$countFile = Join-Path $PSScriptRoot 'ssh-calls.txt'
$callCount = if (Test-Path -LiteralPath $countFile) { [int](Get-Content -Raw -LiteralPath $countFile) } else { 0 }
$callCount++
[IO.File]::WriteAllText($countFile, [string]$callCount)
if ($callCount -le @FAILURES@) {
    [Console]::Error.WriteLine('Connection timed out')
    exit 255
}
exit 0
'@
            Set-Content -LiteralPath $ssh -Value $fakeSsh.Replace('@FAILURES@', [string]$Failures) -Encoding utf8NoBOM
            Set-Content -LiteralPath $scp -Value 'exit 0' -Encoding utf8NoBOM
            $machine = @{
                ssh = 'fake-machine'; kind = 'windows'; root = (Join-Path $base 'remote'); gate = $script:Fake
                sshExe = $ssh; scpExe = $scp; connectRetryDelaySec = 0
            }
            foreach ($key in $Extra.Keys) { $machine[$key] = $Extra[$key] }
            $cfg = Join-Path $base 'machines.json'
            @{ machines = @{ 'box-a' = $machine } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $cfg
            $brief = Join-Path $base 'brief.md'
            Set-Content -LiteralPath $brief -Value 'nothing to do'
            @{ repo = $repo; cfg = $cfg; brief = $brief; calls = $calls }
        }
        function Invoke-Gate {
            param([hashtable]$Case)
            $run = Invoke-HiddenTool -Exe (Join-Path $PSHOME 'pwsh.exe') -ToolArgs @(
                '-NoProfile', '-NonInteractive', '-File', $script:Gate, '-To', 'worker-a',
                '-Dir', $Case.repo, '-Files', 'a.txt', '-Doc', '-BriefFile', $Case.brief,
                '-Machine', 'box-a', '-ConfigPath', $Case.cfg
            )
            $note = ($run.text -split '\r?\n' | Where-Object { $_ -match '^remote-gate: machine=' }) -join "`n"
            $note | Should -Not -BeNullOrEmpty
            @{ code = $run.code; note = $note }
        }
    }
    AfterAll { $env:LOCALAPPDATA = $script:OldLocal }

    It 'retries a failed connection and proceeds when the next connection works' {
        $case = New-Case -Failures 1 -Extra @{ connectRetries = 3 }
        $run = Invoke-Gate $case
        [int](Get-Content -Raw -LiteralPath $case.calls) | Should -BeGreaterOrEqual 2
        $run.note | Should -Not -Match 'cannot reach the machine'
    }
    It 'returns the connection error after the configured number of tries' {
        $case = New-Case -Failures 99 -Extra @{ connectRetries = 2 }
        $run = Invoke-Gate $case
        $run.code | Should -Be 4
        $run.note | Should -Match 'cannot reach the machine'
        $run.note | Should -Match 'after 2 tries'
        [int](Get-Content -Raw -LiteralPath $case.calls) | Should -Be 2
    }
    It 'defaults to three tries when connectRetries is absent' {
        $case = New-Case -Failures 99
        $run = Invoke-Gate $case
        [int](Get-Content -Raw -LiteralPath $case.calls) | Should -Be 3
    }
}
