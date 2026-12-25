#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-slot-pause-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$BriefFile, [string]$Check)
$pieceName = [IO.Path]::GetFileNameWithoutExtension($BriefFile)
$codesPath = Join-Path $Dir "gate-codes-$pieceName.txt"
$codes = @(Get-Content -LiteralPath $codesPath)
$callPath = Join-Path $Dir 'gate-calls.txt'
$call = if (Test-Path $callPath) { @(Get-Content -LiteralPath $callPath).Count + 1 } else { 1 }
$call | Add-Content -LiteralPath $callPath
$stopConfig = Join-Path $Dir 'stop-on-call.txt'
if ((Test-Path -LiteralPath $stopConfig) -and $call -ge [int](Get-Content -Raw -LiteralPath $stopConfig)) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Dir 'slots') | Out-Null
    New-Item -ItemType File -Force -Path (Join-Path $Dir 'slots\pause-slot.stop') | Out-Null
}
$code = [int]$codes[0]
if ($codes.Count -gt 1) { $codes[1..($codes.Count - 1)] | Set-Content -LiteralPath $codesPath } else { Clear-Content -LiteralPath $codesPath }
exit $code
'@ | Set-Content -LiteralPath $script:FakeGate
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w' }
        levels = [ordered]@{ '1' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() } }
        level1Files = '\.(md|txt)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|login|passw|secret|token)'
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
    function Get-Record([string]$Q, [string]$Id, [string]$State = 'pending') { Get-Content -Raw (Join-Path $Q $State "$Id.json") | ConvertFrom-Json }
    function New-GatedPiece([string]$Q, [string]$Id, [int[]]$Codes, [int]$MaxAttempts = 3) {
        'check' | Set-Content -LiteralPath (Join-Path $Q "$Id.md")
        ($Codes -join [Environment]::NewLine) | Set-Content -LiteralPath (Join-Path $Q "gate-codes-$Id.txt")
        $values = @('add', '-Id', $Id, '-To', 'w', '-Model', 'm', '-Dir', $Q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $Q "$Id.md"), '-MaxAttempts', "$MaxAttempts")
        Invoke-Q $Q $values
    }
    function Get-Events([string]$Q) { @(Get-Content -LiteralPath (Join-Path $Q 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }) }
}
AfterAll {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'queue slot worker-error pause' {
    It 'pauses after three consecutive worker errors without waiting' {
        $q = New-Q
        New-GatedPiece $q 'three-errors' @(4, 4, 4, 0) | Out-Null
        Invoke-Q $q @('work', '-Slot', 'pause-slot') | Out-Null
        $events = @(Get-Events $q | Where-Object event -eq 'slot-paused')
        $events.Count | Should -Be 1
        $events[0].slot | Should -Be 'pause-slot'
        $events[0].errors | Should -Be 3
        (Get-Content -LiteralPath (Join-Path $q 'gate-calls.txt')).Count | Should -Be 3
        (Get-Record $q 'three-errors').workerErrors | Should -Be 3
    }

    It 'does not pause when a non-worker result resets the counter' {
        $q = New-Q
        New-GatedPiece $q 'mixed-results' @(4, 4, 0) | Out-Null
        Invoke-Q $q @('work', '-Slot', 'pause-slot') | Out-Null
        @(Get-Events $q | Where-Object event -eq 'slot-paused').Count | Should -Be 0
        (Get-Record $q 'mixed-results' 'done').attempts | Should -Be 1
    }

    It 'does not pause when an ordinary failure comes between worker errors' {
        $q = New-Q
        New-GatedPiece $q 'reset-piece' @(4, 4, 1, 4, 4, 0) | Out-Null
        Invoke-Q $q @('work', '-Slot', 'pause-slot') | Out-Null
        @(Get-Events $q | Where-Object event -eq 'slot-paused').Count | Should -Be 0
        (Get-Content -LiteralPath (Join-Path $q 'gate-calls.txt')).Count | Should -Be 6
        (Get-Record $q 'reset-piece' 'done').attempts | Should -Be 2
    }

    It 'waits after pausing and stops early when the slot stop file appears' {
        $q = New-Q
        '4' | Set-Content -LiteralPath (Join-Path $q 'stop-on-call.txt')
        New-GatedPiece $q 'wait-piece' @(4, 4, 4, 0) | Out-Null
        Invoke-Q $q @('work', '-Slot', 'pause-slot', '-Wait', '-WorkerErrorPauseSeconds', '1', '-PollSeconds', '1') | Out-Null
        $events = @(Get-Events $q | Where-Object event -eq 'slot-paused')
        $events.Count | Should -Be 1
        $events[0].seconds | Should -Be 1
        (Get-Content -LiteralPath (Join-Path $q 'gate-calls.txt')).Count | Should -Be 4
        (Get-Record $q 'wait-piece' 'done').attempts | Should -Be 1
    }

    It 'stops a long pause early from the slot stop file' {
        $q = New-Q
        '3' | Set-Content -LiteralPath (Join-Path $q 'stop-on-call.txt')
        New-GatedPiece $q 'early-stop' @(4, 4, 4, 0) | Out-Null
        $started = [DateTime]::UtcNow
        Invoke-Q $q @('work', '-Slot', 'pause-slot', '-Wait', '-WorkerErrorPauseSeconds', '600', '-PollSeconds', '1') | Out-Null
        ([DateTime]::UtcNow - $started).TotalSeconds | Should -BeLessThan 30
        (Get-Content -LiteralPath (Join-Path $q 'gate-calls.txt')).Count | Should -Be 3
    }
}
