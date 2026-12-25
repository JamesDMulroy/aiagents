#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-worker-error-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$BriefFile, [string]$Check)
$codesPath = Join-Path $Dir 'gate-codes.txt'
$codes = @(Get-Content -LiteralPath $codesPath)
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
    function New-GatedPiece([string]$Q, [string]$Id, [int[]]$Codes, [string[]]$Escalate) {
        'check' | Set-Content -LiteralPath (Join-Path $Q "$Id.md")
        ($Codes -join [Environment]::NewLine) | Set-Content -LiteralPath (Join-Path $Q 'gate-codes.txt')
        $values = @('add', '-Id', $Id, '-To', 'w', '-Model', 'm', '-Dir', $Q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $Q "$Id.md"))
        if ($Escalate) { $values += @('-Escalate', ($Escalate -join ',')) }
        Invoke-Q $Q $values
    }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'queue worker errors' {
    It 'requeues a worker error without counting an attempt' {
        $q = New-Q
        New-GatedPiece $q 'one-error' @(4, 0) | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        $piece = Get-Record $q 'one-error' 'done'
        $piece.attempts | Should -Be 1
        $piece.workerErrors | Should -Be 1
    }

    It 'does not burn attempts across four worker errors before success' {
        $q = New-Q
        New-GatedPiece $q 'four-errors' @(4, 4, 4, 4, 0) | Out-Null
        1..5 | ForEach-Object { Invoke-Q $q @('work', '-Slot', 's') | Out-Null }
        $piece = Get-Record $q 'four-errors' 'done'
        $piece.attempts | Should -Be 1
    }

    It 'holds after five worker errors' {
        $q = New-Q
        New-GatedPiece $q 'five-errors' @(4, 4, 4, 4, 4) | Out-Null
        1..5 | ForEach-Object { Invoke-Q $q @('work', '-Slot', 's') | Out-Null }
        $piece = Get-Record $q 'five-errors' 'held'
        $piece.workerErrors | Should -Be 5
        (Test-Path (Join-Path $q 'failed\five-errors.json')) | Should -BeFalse
    }

    It 'keeps ordinary failures counting attempts without workerErrors' {
        $q = New-Q
        New-GatedPiece $q 'ordinary-failures' @(1, 1, 1) | Out-Null
        1..3 | ForEach-Object { Invoke-Q $q @('work', '-Slot', 's') | Out-Null }
        $piece = Get-Record $q 'ordinary-failures' 'failed'
        $piece.attempts | Should -Be 3
        $piece.PSObject.Properties.Name | Should -Not -Contain 'workerErrors'
    }

    It 'does not advance escalation on worker errors' {
        $q = New-Q
        New-GatedPiece $q 'escalated' @(4, 4, 0) @('w2', 'w3') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        $piece = Get-Record $q 'escalated' 'done'
        $piece.step | Should -Be 0
        $piece.workerErrors | Should -Be 2
    }
}
