#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-check-limit-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$BriefFile, [string]$Check, [int]$CheckTimeoutMin, [switch]$Doc)
$marker = if ($PSBoundParameters.ContainsKey('CheckTimeoutMin')) { "CheckTimeoutMin=$CheckTimeoutMin" } else { 'NoCheckTimeoutMin' }
Add-Content -LiteralPath (Join-Path $Dir 'gate-calls.txt') -Value $marker
exit 0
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
    function Get-Record([string]$Q, [string]$Id, [string]$State = 'pending') { Get-Content -Raw (Join-Path $Q $State "$Id.json") | ConvertFrom-Json }
    function New-GatedPiece([string]$Q, [string]$Id, [string]$Timeout) {
        $brief = Join-Path $Q "$Id.md"; 'check' | Set-Content -LiteralPath $brief
        $values = @('add', '-Id', $Id, '-To', 'w', '-Model', 'm', '-Dir', $Q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', $brief)
        if ($Timeout) { $values += @('-CheckTimeoutMin', $Timeout) }
        Invoke-Q $Q $values
    }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'queue check timeout limit' {
    It 'stores an added checkTimeoutMin and passes it to the gate' {
        $q = New-Q
        New-GatedPiece $q 'limited' '12' | Out-Null
        (Get-Record $q 'limited').checkTimeoutMin | Should -Be 12
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be 'CheckTimeoutMin=12'
    }

    It 'omits checkTimeoutMin when it was not supplied and does not pass it to the gate' {
        $q = New-Q
        New-GatedPiece $q 'ordinary' '' | Out-Null
        (Get-Record $q 'ordinary').PSObject.Properties.Name | Should -Not -Contain 'checkTimeoutMin'
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be 'NoCheckTimeoutMin'
    }

    It 'keeps an imported checkTimeoutMin and passes it to the gate' {
        $q = New-Q
        $brief = Join-Path $q 'imported.md'; 'check' | Set-Content -LiteralPath $brief
        $record = [ordered]@{ id = 'imported'; itemId = 'T1'; to = 'w'; model = 'm'; dir = $q; files = @('a.py'); check = 'exit 0'; briefFile = $brief; checkTimeoutMin = 20 }
        $source = Join-Path $q 'pieces.jsonl'; ($record | ConvertTo-Json -Compress) | Set-Content -LiteralPath $source
        Invoke-Q $q @('import', '-From', $source) | Out-Null
        (Get-Record $q 'imported').checkTimeoutMin | Should -Be 20
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be 'CheckTimeoutMin=20'
    }

    It 'refuses an added timeout outside the allowed range' {
        $q = New-Q
        $result = New-GatedPiece $q 'too-long' '61'
        $result.Code | Should -Not -Be 0
        $result.Text | Should -Match "piece 'too-long': checkTimeoutMin must be a whole number from 1 to 60\."
    }

    It 'refuses imported zero and nonnumeric timeouts' {
        foreach ($value in @('0', 'x')) {
            $q = New-Q
            $brief = Join-Path $q 'imported.md'; 'check' | Set-Content -LiteralPath $brief
            $record = [ordered]@{ id = 'bad'; itemId = 'T1'; to = 'w'; model = 'm'; dir = $q; files = @('a.py'); check = 'exit 0'; briefFile = $brief; checkTimeoutMin = $value }
            $source = Join-Path $q 'pieces.jsonl'; ($record | ConvertTo-Json -Compress) | Set-Content -LiteralPath $source
            $result = Invoke-Q $q @('import', '-From', $source)
            $result.Code | Should -Not -Be 0
            $result.Text | Should -Match "piece 'bad': checkTimeoutMin must be a whole number from 1 to 60\."
        }
    }

    It 'does not pass the timeout for a doc piece or a custom run' {
        $q = New-Q
        $docBrief = Join-Path $q 'doc.md'; 'doc' | Set-Content -LiteralPath $docBrief
        Invoke-Q $q @('add', '-Id', 'doc-piece', '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-BriefFile', $docBrief, '-CheckTimeoutMin', '12') | Out-Null
        Invoke-Q $q @('add', '-Id', 'run-piece', '-Run', 'exit 0', '-Dir', $q, '-CheckTimeoutMin', '12') | Out-Null
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Get-Content (Join-Path $q 'gate-calls.txt') | Should -Be 'NoCheckTimeoutMin'
    }
}
