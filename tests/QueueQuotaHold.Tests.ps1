#requires -Version 7.0
# queue.ps1 slot: a worker that refuses with a usage or rate limit does not fail or hold the piece. The piece
# goes back to pending untouched, the slot writes ONE quota event and waits. No worker CLI is started: the gate
# is a stub that plays a script ('quota', 'quota-at', 'pass') one line per call.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-quota-test-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:Gate = Join-Path $script:Root 'quota-gate.ps1'
    @'
param([string]$Dir, [string]$Files, [string]$BriefFile, [string]$To, [string]$Model, [string]$Effort, [string]$Check, [switch]$Doc)
$calls = Join-Path $Dir 'gate-calls.txt'
"$To $Model" | Add-Content $calls
$n = @(Get-Content $calls).Count
$plan = @(Get-Content (Join-Path $Dir 'plan.txt'))
$step = if ($n -le $plan.Count) { $plan[$n - 1] } else { 'pass' }
switch ($step) {
    'quota' { 'remote-gate: no change came back'; "You've hit your usage limit. Upgrade to Pro or try again later."; exit 1 }
    'quota-at' { 'remote-gate: no change came back'; "You've hit your usage limit. Please try again at 7:51 PM."; exit 1 }
    'rate' { 'HTTP 429 rate limit exceeded, retry later'; exit 1 }
    'plain' { 'the check failed: expected 1 but got 2'; exit 1 }
    default { New-Item -ItemType File -Force (Join-Path $Dir 'slots\s.stop') | Out-Null; exit 0 }
}
'@ | Set-Content -LiteralPath $script:Gate
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w' }
        levels = [ordered]@{
            '1' = [ordered]@{ what = 'docs'; effort = 'low'; ladder = @() }
            '2' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() }
            '3' = [ordered]@{ what = 'fix'; effort = 'medium'; ladder = @() }
        }
        level1Files = '\.(md|txt)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|secret)'
        qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
    }
    $routing | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\routing.json') -Encoding utf8NoBOM
    function New-Q([string[]]$Plan, [string[]]$Ids) {
        $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n')); New-Item -ItemType Directory -Force $q | Out-Null
        $Plan | Set-Content (Join-Path $q 'plan.txt'); 'do it' | Set-Content (Join-Path $q 'brief.md')
        foreach ($id in $Ids) { Invoke-Q $q @('add', '-Id', $id, '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-ItemId', 'T1') | Out-Null }
        $q
    }
    function Invoke-Q([string]$Q, [string[]]$QArgs) {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QArgs -Queue $Q -Gate $script:Gate 2>&1
            $code = $LASTEXITCODE
        } finally { $env:LOCALAPPDATA = $saved }
        [pscustomobject]@{ Code = $code; Text = ($out | Out-String) }
    }
    function Get-Rec([string]$Q, [string]$State, [string]$Id) { Get-Content -Raw (Join-Path $Q $State "$Id.json") | ConvertFrom-Json }
    function Get-Events([string]$Q) { @(Get-Content (Join-Path $Q 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }) }
    function Get-Calls([string]$Q) { @(Get-Content (Join-Path $Q 'gate-calls.txt')).Count }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'slot quota hold' {
    It 'without -Wait: sends the piece back untouched, writes one quota event with the reset time, and exits' {
        $q = New-Q @('quota-at') @('a', 'b')
        $r = Invoke-Q $q @('work', '-Slot', 's')
        $r.Code | Should -Be 0
        Get-Calls $q | Should -Be 1
        Test-Path (Join-Path $q 'pending\a.json') | Should -BeTrue
        Test-Path (Join-Path $q 'pending\b.json') | Should -BeTrue
        $rec = Get-Rec $q 'pending' 'a'
        $rec.attempts | Should -Be 0
        @($rec.history).Count | Should -Be 0
        $ev = Get-Events $q
        @($ev | Where-Object event -eq 'quota').Count | Should -Be 1
        @($ev | Where-Object { $_.event -in 'failed', 'held', 'requeued' }).Count | Should -Be 0
        ([datetime](@($ev | Where-Object event -eq 'quota')[0]).resets).ToLocalTime().ToString('HH:mm') | Should -Be '19:51'
    }
    It 'treats a rate-limit refusal the same way, with no reset time' {
        $q = New-Q @('rate') @('a')
        (Invoke-Q $q @('work', '-Slot', 's')).Code | Should -Be 0
        Test-Path (Join-Path $q 'pending\a.json') | Should -BeTrue
        (Get-Rec $q 'pending' 'a').attempts | Should -Be 0
        $e = @(Get-Events $q | Where-Object event -eq 'quota')
        $e.Count | Should -Be 1
        $e[0].resets | Should -BeNullOrEmpty
    }
    It 'still fails an ordinary check failure normally' {
        $q = New-Q @('plain', 'pass') @('a')
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        @(Get-Events $q | Where-Object event -eq 'quota').Count | Should -Be 0
        @(Get-Events $q | Where-Object event -eq 'requeued').Count | Should -Be 1
        (Get-Rec $q 'done' 'a').attempts | Should -Be 2
    }
    It 'with -Wait: one quota event for repeated refusals, waits between tries, then carries on' {
        $q = New-Q @('quota', 'quota', 'pass') @('a', 'b')
        $t = Get-Date
        $r = Invoke-Q $q @('work', '-Slot', 's', '-Wait', '-PollSeconds', '1', '-QuotaWaitSeconds', '2')
        $secs = ((Get-Date) - $t).TotalSeconds
        Get-Calls $q | Should -Be 3
        @(Get-Events $q | Where-Object event -eq 'quota').Count | Should -Be 1
        @(Get-Events $q | Where-Object { $_.event -in 'failed', 'held' }).Count | Should -Be 0
        (Get-Rec $q 'done' 'a').attempts | Should -Be 1
        $secs | Should -BeGreaterThan 4
    }
}
