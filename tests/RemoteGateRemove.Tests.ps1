#requires -Version 7.0
Describe 'remote-gate remove' {
    BeforeAll {
        $script:Gate = Join-Path $PSScriptRoot '..\bin\remote-gate.ps1'
        $script:OldLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $null = New-Item -ItemType Directory -Force $env:LOCALAPPDATA
        $script:Marker = Join-Path $TestDrive 'fake-gate-runs.txt'
        $env:REMOTE_GATE_TEST_MARKER = $script:Marker
        $script:Fake = Join-Path $TestDrive 'fake-gate.ps1'
        Set-Content -LiteralPath $script:Fake -Value @'
param([string]$To, [string]$Model, [string]$Effort, [string]$Dir,
    [string[]]$Files, [string]$Check, [switch]$Doc, [string]$BriefFile,
    [string]$Session, [int]$TimeoutMin, [int]$CheckTimeoutMin)
Add-Content -LiteralPath $env:REMOTE_GATE_TEST_MARKER -Value 'started'
foreach ($line in Get-Content -LiteralPath $BriefFile) {
    if ($line -match '^SET (.+?)=(.*)$') {
        [IO.File]::WriteAllText((Join-Path $Dir $Matches[1]), $Matches[2] + "`n")
    }
}
exit 0
'@
        $script:Count = 0
        function New-Case {
            $script:Count++
            $base = Join-Path $TestDrive "case$($script:Count)"
            $repo = Join-Path $base 'repo'
            $null = New-Item -ItemType Directory -Force $repo
            [IO.File]::WriteAllText((Join-Path $repo 'a.txt'), "one`n")
            $null = git -C $repo init -q 2>&1
            $null = git -C $repo config core.autocrlf false
            $null = git -C $repo -c user.name=t -c user.email=t@localhost add -A 2>&1
            $null = git -C $repo -c user.name=t -c user.email=t@localhost `
                commit -q -m first 2>&1
            $root = Join-Path $base 'remote'
            $machine = @{ ssh = ''; kind = 'windows'; root = $root; gate = $script:Fake }
            $cfg = Join-Path $base 'machines.json'
            @{ machines = @{ 'box-a' = $machine } } |
                ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $cfg
            $brief = Join-Path $base 'brief.md'
            Set-Content -LiteralPath $brief -Value 'SET a.txt=two'
            @{ repo = $repo; cfg = $cfg; brief = $brief; base = $base; root = $root }
        }
        function Invoke-Gate {
            param([hashtable]$Case, [switch]$Remove)
            $more = @{}
            if ($Remove) { $more.Remove = $true }
            $text = (& pwsh -NoProfile -NonInteractive -File $script:Gate `
                -To worker-a -Model model-a -Effort low -Dir $Case.repo `
                -Files 'a.txt' -Check 'exit 0' -BriefFile $Case.brief `
                -Machine box-a -ConfigPath $Case.cfg @more 2>&1 | Out-String)
            @{ code = $LASTEXITCODE; text = $text }
        }
        function Get-RemoteKey {
            param([hashtable]$Case)
            $trees = Join-Path $Case.root 'wt'
            (Get-ChildItem -LiteralPath $trees -Directory | Select-Object -First 1).Name
        }
    }
    AfterAll {
        $env:LOCALAPPDATA = $script:OldLocal
        Remove-Item Env:REMOTE_GATE_TEST_MARKER -ErrorAction SilentlyContinue
    }

    It 'removes a finished piece and leaves the repository unchanged' {
        $c = New-Case
        $first = Invoke-Gate $c
        $first.code | Should -Be 0
        $key = Get-RemoteKey $c
        $head = git -C $c.repo rev-parse HEAD
        $status = git -C $c.repo status --porcelain | Out-String
        $run = Invoke-Gate $c -Remove
        $run.code | Should -Be 0
        $run.text | Should -Match "remote-gate: removed $key"
        Test-Path (Join-Path $c.root "wt\$key") | Should -BeFalse
        Test-Path (Join-Path $c.root "in\$key") | Should -BeFalse
        $local = Join-Path $env:LOCALAPPDATA "AIAgents\remote-gate\box-a\$key"
        Test-Path $local | Should -BeFalse
        git -C $c.repo rev-parse HEAD | Should -Be $head
        (git -C $c.repo status --porcelain | Out-String) | Should -Be $status
    }

    It 'succeeds when removing a piece that never ran' {
        $c = New-Case
        $run = Invoke-Gate $c -Remove
        $run.code | Should -Be 0
        $run.text | Should -Match 'remote-gate: removed '
        Test-Path $c.root | Should -BeFalse
        Test-Path (Join-Path $env:LOCALAPPDATA 'AIAgents\remote-gate\box-a') |
            Should -BeFalse
    }

    It 'does not start the fake gate when removing' {
        $c = New-Case
        $before = if (Test-Path $script:Marker) {
            (Get-Content $script:Marker).Count
        } else { 0 }
        $run = Invoke-Gate $c -Remove
        $after = if (Test-Path $script:Marker) {
            (Get-Content $script:Marker).Count
        } else { 0 }
        $run.code | Should -Be 0
        $after | Should -Be $before
    }
}
