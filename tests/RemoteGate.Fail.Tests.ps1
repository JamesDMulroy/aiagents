#requires -Version 7.0
Describe 'remote-gate failure handling' {
    BeforeAll {
        $script:Gate = Join-Path $PSScriptRoot '..\bin\remote-gate.ps1'
        $script:OldLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $null = New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'AIAgents')
        $script:Ledger = Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'
        $script:Fake = Join-Path $TestDrive 'fake-gate.ps1'
        Set-Content -LiteralPath $script:Fake -Value @'
param([string]$To, [string]$Model, [string]$Effort, [string]$Dir, [string[]]$Files, [string]$Check, [switch]$Doc,
    [string]$BriefFile, [string]$Session, [int]$TimeoutMin)
"fake gate to=$To model=$Model effort=$Effort session=[$Session] doc=$Doc"
foreach ($line in Get-Content -LiteralPath $BriefFile) {
    if ($line -match '^SET (.+?)=(.*)$') { [IO.File]::WriteAllText((Join-Path $Dir $Matches[1]), $Matches[2] + "`n") }
    if ($line -match '^ADD (.+?)=(.*)$') { [IO.File]::AppendAllText((Join-Path $Dir $Matches[1]), $Matches[2] + "`n") }
    if ($line -match '^LOCALSET (.+?)=(.*)$') { [IO.File]::WriteAllText($Matches[1], $Matches[2] + "`n") }
    if ($line -match '^EXIT (\d+)$') { exit [int]$Matches[1] }
}
exit 0
'@
        $script:Count = 0
        function New-Case {
            param([string[]]$BriefLines, [hashtable]$Extra = @{})
            $script:Count++
            $base = Join-Path $TestDrive "case$($script:Count)"
            $repo = Join-Path $base 'repo'
            $null = New-Item -ItemType Directory -Force $repo
            [IO.File]::WriteAllText((Join-Path $repo 'a.txt'), "one`n")
            [IO.File]::WriteAllText((Join-Path $repo 'b.txt'), "bee`n")
            $null = git -C $repo init -q 2>&1
            $null = git -C $repo config core.autocrlf false
            $null = git -C $repo -c user.name=t -c user.email=t@localhost add -A 2>&1
            $null = git -C $repo -c user.name=t -c user.email=t@localhost commit -q -m first 2>&1
            $machine = @{ ssh = ''; kind = 'windows'; root = (Join-Path $base 'remote'); gate = $script:Fake }
            foreach ($k in $Extra.Keys) { $machine[$k] = $Extra[$k] }
            $cfg = Join-Path $base 'machines.json'
            @{ machines = @{ 'box-a' = $machine } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $cfg
            $brief = Join-Path $base 'brief.md'
            Set-Content -LiteralPath $brief -Value $BriefLines
            @{ repo = $repo; cfg = $cfg; brief = $brief; base = $base }
        }
        function Invoke-Gate {
            param([hashtable]$Case, [string]$Files = 'a.txt', [string]$Check = 'exit 0', [string]$Machine = 'box-a', [string[]]$More = @())
            $out = & pwsh -NoProfile -NonInteractive -File $script:Gate -To w1 -Model model-a -Effort low -Dir $Case.repo -Files $Files -Check $Check -BriefFile $Case.brief -Machine $Machine -ConfigPath $Case.cfg @More 2>&1
            $text = ($out | Out-String)
            @{ code = $LASTEXITCODE; text = $text }
        }
    }
    AfterAll { $env:LOCALAPPDATA = $script:OldLocal }

    It 'takes the change out again when the check fails' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $run = Invoke-Gate $c -Check 'exit 7'
        $run.code | Should -Be 1
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'one'
    }
    It 'leaves out files that were not named' {
        $c = New-Case -BriefLines 'SET a.txt=two', 'SET b.txt=changed'
        $run = Invoke-Gate $c -Check 'exit 0'
        $run.code | Should -Be 0
        (Get-Content -Raw (Join-Path $c.repo 'a.txt')).Trim() | Should -Be 'two'
        (Get-Content -Raw (Join-Path $c.repo 'b.txt')).Trim() | Should -Be 'bee'
        $text = ($run.text | Out-String)
        $text | Should -Match 'outside -Files'
    }
    $runnerExists = Test-Path (Join-Path $PSScriptRoot '..\bin\remote-run.py')
    It 'refuses a machine kind whose runner is not installed' -Skip:$runnerExists {
        $c = New-Case -BriefLines 'nothing to do' -Extra @{ kind = 'linux' }
        $run = Invoke-Gate $c
        $run.code | Should -Be 2
        $text = ($run.text | Out-String)
        $text | Should -Match 'is not installed'
        $status = (git -C $c.repo status --porcelain | Out-String)
        $status | Should -BeNullOrEmpty
    }
    It 'exits 4 when the machine''s gate ends with an unknown code' {
        $c = New-Case -BriefLines 'nothing to do' -Extra @{ gate = (Join-Path $TestDrive 'missing-gate.ps1') }
        $run = Invoke-Gate $c
        $run.code | Should -Be 4
        $text = ($run.text | Out-String)
        $text | Should -Not -Match '\bpass\b'
        $text | Should -Match 'ended with 64'
        $status = (git -C $c.repo status --porcelain | Out-String)
        $status | Should -BeNullOrEmpty
    }
    It 'exits 4 when the result file cannot be read' {
        $c = New-Case -BriefLines 'nothing to do' -Extra @{ shell = 'git' }
        $run = Invoke-Gate $c
        $run.code | Should -Be 4
        $text = ($run.text | Out-String)
        $text | Should -Match 'wrote no result'
        $text | Should -Not -Match '\bpass\b'
        $status = (git -C $c.repo status --porcelain | Out-String)
        $status | Should -BeNullOrEmpty
    }
    It 'returns 1 when the patch no longer applies' {
        $c = New-Case -BriefLines 'SET a.txt=two'
        $localFile = Join-Path $c.repo 'a.txt'
        Set-Content -LiteralPath $c.brief -Value @('SET a.txt=two', "LOCALSET $localFile=different")
        $run = Invoke-Gate $c
        $run.code | Should -Be 1
        $text = ($run.text | Out-String)
        $text | Should -Match 'patch does not apply'
        [IO.File]::WriteAllText($localFile, "one`n")
        Test-Path (Join-Path $c.repo 'a.txt.rej') | Should -BeFalse
        Test-Path (Join-Path $c.repo 'a.txt.orig') | Should -BeFalse
        $status = (git -C $c.repo status --porcelain | Out-String)
        $status | Should -BeNullOrEmpty
    }
}
