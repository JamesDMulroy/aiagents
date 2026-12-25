#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-file-cap-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    @'
param([string]$Dir, [string]$BriefFile, [string]$Check, [int]$CheckTimeoutMin, [switch]$Doc)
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
    function New-QueueWork {
        $work = Join-Path $script:Root ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force -Path $work | Out-Null
        $brief = Join-Path $work 'brief.md'
        'brief' | Set-Content -LiteralPath $brief
        [pscustomobject]@{ Work = $work; Brief = $brief }
    }
}
AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'queue add file cap' {
    It 'refuses a gate piece with more than 12 files' {
        $q = New-Q
        $work = New-QueueWork
        $result = Invoke-Q $q @('add', '-Id', 'too-many', '-To', 'w', '-Model', 'm', '-Effort', 'low', '-Dir', $work.Work, '-Files', ((1..13 | % { "f$_.txt" }) -join ','), '-BriefFile', $work.Brief, '-Check', 'pwsh -NoProfile -Command exit 0')
        $result.Code | Should -Not -Be 0
        $result.Text | Should -Match 'at most 12 files'
        @(Get-ChildItem -LiteralPath (Join-Path $q 'pending') -Filter '*.json').Count | Should -Be 0
    }

    It 'accepts exactly 3 files' {
        $q = New-Q
        $work = New-QueueWork
        $result = Invoke-Q $q @('add', '-Id', 'three-files', '-To', 'w', '-Model', 'm', '-Effort', 'low', '-Dir', $work.Work, '-Files', 'a.txt,b.txt,c.txt', '-BriefFile', $work.Brief, '-Check', 'pwsh -NoProfile -Command exit 0')
        $result.Code | Should -Be 0
        @(Get-ChildItem -LiteralPath (Join-Path $q 'pending') -Filter '*.json').Count | Should -Be 1
    }

    It 'accepts a run piece without files' {
        $q = New-Q
        $result = Invoke-Q $q @('add', '-Id', 'run-piece', '-Run', 'pwsh -NoProfile -Command exit 0')
        $result.Code | Should -Be 0
    }
}
