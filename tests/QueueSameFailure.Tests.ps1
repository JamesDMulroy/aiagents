#requires -Version 7.0
# The same failure twice stops the piece: it is held for the lead instead of being retried or handed to a dearer model.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-same-failure-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    # The fake gate fails every time. Brief "same": the same text each run (only a run number and a time differ).
    # Brief "differs": another text each run.
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$BriefFile, [string]$Check, [string]$To, [string]$Model, [string]$Effort, [string[]]$Files, [switch]$Doc)
$count = Join-Path $Dir 'gate-calls.txt'
Add-Content -LiteralPath $count -Value "$To $Model"
$n = @(Get-Content -LiteralPath $count).Count
if ((Get-Content -Raw -LiteralPath $BriefFile) -match 'differs') {
    "the check failed: " + @('alpha is wrong', 'beta is missing', 'gamma timed out', 'delta', 'epsilon')[$n - 1]
} else {
    "run $n at $([DateTime]::UtcNow.ToString('o'))"
    "A parameter cannot be found that matches parameter name 'Nope'."
}
exit 1
'@ | Set-Content -LiteralPath $script:FakeGate
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w' }
        levels = [ordered]@{
            '1' = [ordered]@{ what = 'docs'; effort = 'low'; ladder = @() }
            '2' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() }
            '3' = [ordered]@{ what = 'fix'; effort = 'medium'; ladder = @() }
        }
        level1Files = '\.(md|txt|html?|css|json|ya?ml|svg)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|login|passw|secret|token|credential|crypt|session|oauth|csrf|captcha|privacy|\.env|\.keys)'
        qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
    }
    $routing | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\routing.json') -Encoding utf8NoBOM
    function New-Q { $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n')); New-Item -ItemType Directory -Force $q | Out-Null; $q }
    function Invoke-Q([string]$Q, [string[]]$QueueValues) {
        if ($QueueValues[0] -eq 'add' -and $QueueValues -notcontains '-ItemId') { $QueueValues += @('-ItemId', 'T1') }
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QueueValues -Queue $Q -Gate $script:FakeGate 2>&1
            $code = $LASTEXITCODE
        } finally { $env:LOCALAPPDATA = $saved }
        [pscustomobject]@{ Code = $code; Text = ($out | Out-String) }
    }
    function Get-Record([string]$Q, [string]$Id, [string]$State) { Get-Content -Raw (Join-Path $Q $State "$Id.json") | ConvertFrom-Json }
    function Add-Failing([string]$Q, [string]$Id, [string]$BriefText, [string[]]$More = @()) {
        $brief = Join-Path $Q "$Id.md"; $BriefText | Set-Content -LiteralPath $brief
        Invoke-Q $Q (@('add', '-Id', $Id, '-To', 'w', '-Model', 'm', '-Dir', $Q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', $brief) + $More) | Out-Null
    }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'the same failure twice stops the piece' {
    It 'holds the piece after the second identical failure' {
        $q = New-Q
        Add-Failing $q 'p1' 'same'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Test-Path (Join-Path $q 'held\p1.json') | Should -BeTrue
        $p = Get-Record $q 'p1' 'held'
        $p.attempts | Should -Be 2
        @(Get-Content (Join-Path $q 'gate-calls.txt')).Count | Should -Be 2
        ($p.notes -join ' ') | Should -Match 'same failure twice'
    }
    It 'does not hand an identical failure to the next model' {
        $q = New-Q
        Add-Failing $q 'p2' 'same' @('-Escalate', 'w:dear')
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Test-Path (Join-Path $q 'held\p2.json') | Should -BeTrue
        (Get-Content (Join-Path $q 'gate-calls.txt')) -join ';' | Should -Not -Match 'dear'
    }
    It 'writes a held event that names the cause' {
        $q = New-Q
        Add-Failing $q 'p3' 'same'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        $held = @(Get-Content (Join-Path $q 'events.jsonl') | ConvertFrom-Json | Where-Object { $_.event -eq 'held' -and $_.id -eq 'p3' })
        $held.Count | Should -Be 1
        $held[0].note | Should -Match 'same failure twice'
    }
    It 'still retries failures that differ, up to the attempt limit' {
        $q = New-Q
        Add-Failing $q 'p4' 'differs'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Test-Path (Join-Path $q 'failed\p4.json') | Should -BeTrue
        (Get-Record $q 'p4' 'failed').attempts | Should -Be 3
    }
    It 'runs a held piece again once the lead releases it' {
        $q = New-Q
        Add-Failing $q 'p5' 'same'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Invoke-Q $q @('release', '-Id', 'p5')).Code | Should -Be 0
        Test-Path (Join-Path $q 'pending\p5.json') | Should -BeTrue
        (Get-Record $q 'p5' 'pending').lastFailure | Should -BeNullOrEmpty
    }
}
