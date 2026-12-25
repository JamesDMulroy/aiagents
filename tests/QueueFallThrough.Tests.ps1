#requires -Version 7.0
# queue.ps1 per-piece fall-through: when a piece's worker is out of quota the slot takes the next worker in an
# ordered chain. Resolve-PieceWorker is pure (no files, no processes), so no worker is launched here.
BeforeAll {
    $script:SavedLocal = $env:LOCALAPPDATA
    $script:CfgDir = Join-Path ([IO.Path]::GetTempPath()) ('fc-' + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force (Join-Path $script:CfgDir 'AIAgents') | Out-Null
    '{"ocFreeModels":["test-free"]}' | Set-Content (Join-Path $script:CfgDir 'AIAgents\config.json')
    $env:LOCALAPPDATA = $script:CfgDir
    $path = Join-Path $PSScriptRoot '..\bin\queue.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
    foreach ($name in 'Get-FallbackChain', 'Get-FallbackModel', 'Resolve-PieceWorker', 'Test-RefillDue') {
        $def = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
        if (-not $def) { throw "$name was not found in bin/queue.ps1." }
        . ([scriptblock]::Create($def.Extent.Text))
    }
    function Pick([hashtable]$P, [string[]]$Out = @(), [string[]]$Tried = @(), $Chain = $null) {
        Resolve-PieceWorker -Piece $P -Out $Out -Tried $Tried -QueueChain $Chain
    }
}

Describe 'Resolve-PieceWorker' {
    It 'keeps the worker when it has quota' {
        $r = Pick @{ to = 'cf'; model = 'm' } @('cj')
        $r.action | Should -Be 'keep'
        $r.to | Should -Be 'cf'
    }
    It 'falls cj, cf, oc, oc free, then claude haiku, never jimmy' {
        (Pick @{ to = 'cf' } @('cf')).to | Should -Be 'cj'
        (Pick @{ to = 'cj' } @('cj')).to | Should -Be 'cf'
        (Pick @{ to = 'cf' } @('cf', 'cj')).to | Should -Be 'oc'
        $r = Pick @{ to = 'cf' } @('cf', 'cj', 'oc')
        "$($r.to):$($r.model)" | Should -Be 'oc:test-free'
        $r = Pick @{ to = 'cf' } @('cf', 'cj', 'oc', 'oc:test-free')
        "$($r.to):$($r.model):$($r.effort)" | Should -Be 'cc:haiku:low'
        (Pick @{ to = 'cf' } @('cf', 'cj', 'oc', 'oc:test-free', 'cc')).action | Should -Be 'wait'
    }
    It 'a substituted worker gets its own default model and effort, so the gate accepts it' {
        $r = Pick @{ to = 'cf'; model = 'gpt-reserve'; effort = 'high' } @('cf', 'cj')
        "$($r.to):$($r.model):$($r.effort)" | Should -Be 'oc:kimi:medium'
        $r = Pick @{ to = 'cf' } @('cf')
        "$($r.to):$($r.model):$($r.effort)" | Should -Be 'cj:gpt-reserve:medium'
        $r = Pick @{ to = 'cf' } @('cf', 'cj', 'oc')
        $r.model | Should -Not -BeNullOrEmpty
    }
    It 'never substitutes to jimmy, and leaves a jimmy piece on jimmy' {
        (Pick @{ to = 'cf'; fallback = @('jimmy', 'cc:haiku') } @('cf')).to | Should -Be 'cc'
        (Pick @{ to = 'jimmy'; model = 'llama3.1-8b' } @('cf', 'cj', 'oc')).action | Should -Be 'keep'
    }
    It 'free oc models never get a piece from the OAC Odoo client folder' {
        $r = Pick @{ to = 'cf'; dir = 'C:\Projects\ExampleCo\OAC Odoo\addons' } @('cf', 'cj', 'oc')
        "$($r.to):$($r.model)" | Should -Be 'cc:haiku'
    }
    It 'a worker the slot cannot run (remote slot: only cj and cf) stays pending, not held' {
        $r = Pick @{ to = 'cf' } @('cf', 'cj', 'oc', 'oc:test-free', 'cc', 'jimmy')
        $r.action | Should -Be 'wait'
    }
    It 'a piece queued to cc stays on cc, never substituted to oc' {
        $r = Pick @{ to = 'cc'; model = 'haiku'; dir = 'C:\Projects\ExampleCo\OAC Odoo\x' } @('cc', 'cf', 'cj')
        $r.action | Should -Be 'keep'
        $r.to | Should -Be 'cc'
    }
    It 'a worker that is out of quota is skipped' {
        (Pick @{ to = 'cf' } @('cf', 'cj')).to | Should -Be 'oc'
    }
    It 'treats a worker that refused on the gate (tried) as out' {
        (Pick @{ to = 'cf' } @() @('cf')).to | Should -Be 'cj'
    }
    It 'records the substitution: original worker, actual worker, reason' {
        $r = Pick @{ to = 'cf'; model = 'x' } @('cf')
        $r.action | Should -Be 'substitute'
        $r.from | Should -Be 'cf'
        $r.reason | Should -Match 'cf'
        $r.reason | Should -Match 'out of quota'
    }
    It 'fallback none pins the piece' {
        $r = Pick @{ to = 'cf'; fallback = 'none' } @('cf')
        $r.action | Should -Be 'keep'
        $r.to | Should -Be 'cf'
    }
    It 'uses a per-piece chain and a queue chain, piece first' {
        (Pick @{ to = 'cf'; fallback = 'oc:kimi,cc:sonnet' } @('cf', 'cj')).to | Should -Be 'oc'
        (Pick @{ to = 'cf'; fallback = @('cc:haiku') } @('cf')).model | Should -Be 'haiku'
        (Pick @{ to = 'cf' } @('cf') @() @('oc:glm')).to | Should -Be 'oc'
    }
    It 'confidential pieces skip -free and -contributor models' {
        $chain = @('oc:test-free', 'oc:foo-contributor', 'jimmy', 'cc:sonnet')
        $r = Pick @{ to = 'cf'; confidential = $true; fallback = $chain } @('cf')
        $r.to | Should -Be 'cc'
        (Pick @{ to = 'cf'; fallback = $chain } @('cf')).model | Should -Be 'test-free'
    }
    It 'treats a piece in an oac folder as confidential' {
        $r = Pick @{ to = 'cf'; dir = 'C:\Projects\ExampleCo\oac\x'; fallback = @('oc:a-free', 'cc:sonnet') } @('cf')
        $r.to | Should -Be 'cc'
    }
    It 'waits only when the whole chain is out' {
        $r = Pick @{ to = 'cf' } @('cf', 'cj', 'oc', 'oc:test-free', 'cc')
        $r.action | Should -Be 'wait'
        $r.reason | Should -Match 'all'
    }
    It 'waits when only confidential-unsafe workers remain' {
        $r = Pick @{ to = 'cf'; confidential = $true; fallback = 'oc:a-free' } @('cf')
        $r.action | Should -Be 'wait'
    }
    It 'leaves a worker outside the default chain alone, but uses an explicit chain for it' {
        (Pick @{ to = 'w' } @('w')).action | Should -Be 'keep'
        (Pick @{ to = 'w'; fallback = 'cf' } @('w')).to | Should -Be 'cf'
    }
    It 'leaves custom-command pieces alone' {
        (Pick @{ to = 'cf'; run = 'x' } @('cf')).action | Should -Be 'keep'
    }
}

Describe 'Get-FallbackChain' {
    It 'defaults to the owner order' {
        $d = Join-Path ([IO.Path]::GetTempPath()) ('fc-' + [guid]::NewGuid().ToString('n')); $saved = $env:LOCALAPPDATA
        try { $env:LOCALAPPDATA = $d; (Get-FallbackChain) -join ' ' | Should -Be 'cj cf oc cc:haiku' } finally { $env:LOCALAPPDATA = $saved }
    }
    It 'adds oc free models only from config.json ocFreeModels' {
        $saved = $env:LOCALAPPDATA; $d = Join-Path ([IO.Path]::GetTempPath()) ('fc-' + [guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force (Join-Path $d 'AIAgents') | Out-Null
        '{"ocFreeModels":["x-free"]}' | Set-Content (Join-Path $d 'AIAgents\config.json')
        try { $env:LOCALAPPDATA = $d; (Get-FallbackChain) -join ' ' | Should -Be 'cj cf oc oc:x-free cc:haiku' }
        finally { $env:LOCALAPPDATA = $saved; Remove-Item $d -Recurse -Force -ErrorAction Ignore }
    }
    It 'splits a comma string' {
        (Get-FallbackChain 'a, b:m') -join '|' | Should -Be 'a|b:m'
    }
}

Describe 'slot work loop falls through (fake gate, fake quota list)' {
    BeforeAll {
        $script:Tool = Join-Path $PSScriptRoot '..\bin\queue.ps1'
        $script:Pwsh = (Get-Process -Id $PID).Path
        $script:Root = Join-Path ([IO.Path]::GetTempPath()) ('aiagents-fall-test-' + [guid]::NewGuid().ToString('n'))
        $script:LocalAppData = Join-Path $script:Root 'localappdata'
        New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
        $script:Gate = Join-Path $script:Root 'gate.ps1'
        @'
param([string]$Dir, [string]$Files, [string]$BriefFile, [string]$To, [string]$Model, [string]$Effort, [string]$Check, [switch]$Doc)
"$To $Model" | Add-Content (Join-Path $Dir 'gate-calls.txt')
$n = @(Get-Content (Join-Path $Dir 'gate-calls.txt')).Count
$plan = @(Get-Content (Join-Path $Dir 'plan.txt'))
if ($n -le $plan.Count -and $plan[$n - 1] -eq 'nochange') { 'piece: to=cf model=m steps=1 tokens=0 secs=40 result=no-change (the worker changed none of -Files)'; exit 1 }
if ($n -le $plan.Count -and $plan[$n - 1] -eq 'quota') { "You've hit your usage limit. try again later."; exit 1 }
New-Item -ItemType File -Force (Join-Path $Dir 'slots\s.stop') | Out-Null; exit 0
'@ | Set-Content -LiteralPath $script:Gate
        function New-Q([string[]]$Plan, [string[]]$Out, [string]$To = 'cf', [string]$Extra = '') {
            $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n')); New-Item -ItemType Directory -Force $q | Out-Null
            $Plan | Set-Content (Join-Path $q 'plan.txt'); 'do it' | Set-Content (Join-Path $q 'brief.md')
            Set-Content -Value ($Out -join "`n") -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\workers-out.txt')
            $a = @('add', '-Id', 'a', '-To', $To, '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', (Join-Path $q 'brief.md'), '-ItemId', 'T1')
            Invoke-Q $q $a | Out-Null
            $q
        }
        function Invoke-Q([string]$Q, [string[]]$QArgs) {
            $ceiling = $env:GIT_CEILING_DIRECTORIES
            $env:GIT_CEILING_DIRECTORIES = $script:Root
            $saved = $env:LOCALAPPDATA
            try { $env:LOCALAPPDATA = $script:LocalAppData; $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QArgs -Queue $Q -Gate $script:Gate 2>&1 }
            finally { $env:LOCALAPPDATA = $saved; $env:GIT_CEILING_DIRECTORIES = $ceiling }
            ($out | Out-String)
        }
        function Get-Calls([string]$Q) { ,@(Get-Content (Join-Path $Q 'gate-calls.txt')) }
        function Get-Events([string]$Q) { @(Get-Content (Join-Path $Q 'events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json }) }
    }
    AfterAll { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue }

    It 'runs the piece on the next worker when its own is listed out, and records the substitution' {
        $q = New-Q @() @('cf')
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Get-Calls $q)[0] | Should -Match '^cj'
        $rec = Get-Content -Raw (Join-Path $q 'done\a.json') | ConvertFrom-Json
        $rec.substitutions[0].from | Should -Be 'cf'
        $rec.substitutions[0].to | Should -Be 'cj'
        $rec.history[0].substitutedFrom | Should -Be 'cf'
        @(Get-Events $q | Where-Object event -eq 'substituted').Count | Should -Be 1
    }
    It 'moves on at once, without waiting, when the gate refuses for quota' {
        $q = New-Q @('quota') @()
        $t = Get-Date
        Invoke-Q $q @('work', '-Slot', 's', '-Wait', '-PollSeconds', '1', '-QuotaWaitSeconds', '60') | Out-Null
        (Get-Calls $q) -join '|' | Should -Match '^cf .*\|cj'
        ((Get-Date) - $t).TotalSeconds | Should -BeLessThan 30
        Test-Path (Join-Path $q 'done\a.json') | Should -BeTrue
    }
    It 'a pinned piece does not fall through' {
        $q = New-Q @() @('cf')
        $p = Join-Path $q 'pending\a.json'
        $o = Get-Content -Raw $p | ConvertFrom-Json -AsHashtable; $o.fallback = 'none'; $o | ConvertTo-Json -Depth 6 | Set-Content $p
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Get-Calls $q)[0] | Should -Match '^cf'
    }
    It 'treats a quick no-change from a worker listed out as quota-out: piece back to pending, no attempt, no held/failed' {
        $q = New-Q @('nochange') @('cf')
        $p = Join-Path $q 'pending\a.json'
        $o = Get-Content -Raw $p | ConvertFrom-Json -AsHashtable; $o.fallback = 'none'; $o | ConvertTo-Json -Depth 6 | Set-Content $p
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        Test-Path (Join-Path $q 'pending\a.json') | Should -BeTrue
        foreach ($d in 'held', 'failed', 'done') { @(Get-ChildItem (Join-Path $q $d) -Filter *.json -ErrorAction Ignore).Count | Should -Be 0 }
        $rec = Get-Content -Raw (Join-Path $q 'pending\a.json') | ConvertFrom-Json
        @($rec.history).Count | Should -Be 0
        @(Get-Events $q | Where-Object event -eq 'quota').Count | Should -Be 1
        @(Get-Events $q | Where-Object { $_.event -in 'held', 'failed' }).Count | Should -Be 0
    }
    It 'walks the whole chain in one pass when each worker returns quota: cf, cj, oc, then cc haiku low' {
        $q = New-Q @('quota', 'quota', 'quota') @()
        Invoke-Q $q @('work', '-Slot', 's') | Out-Null
        (Get-Calls $q) -join '|' | Should -Match '^cf .*\|cj .*\|oc kimi\|cc haiku$'
        $rec = Get-Content -Raw (Join-Path $q 'done\a.json') | ConvertFrom-Json
        $rec.history[0].to | Should -Be 'cc'
        @(Get-Events $q | Where-Object { $_.event -eq 'started' -and $_.to -eq 'cc' }).Count | Should -Be 1
    }
    It 'remembers a quota-out worker, so a waiting slot does not retry it every pass; wakes when workers-out.txt changes' {
        $q = New-Q @('quota', 'quota', 'quota', 'quota') @('x')
        $job = Start-Job -ArgumentList $script:Pwsh, $script:Tool, $q, $script:Gate, $script:LocalAppData -ScriptBlock {
            param($Pwsh, $Tool, $Q, $Gate, $Local)
            $env:LOCALAPPDATA = $Local
            & $Pwsh -NoProfile -NonInteractive -File $Tool work -Slot s -Wait -PollSeconds 1 -QuotaWaitSeconds 600 -Queue $Q -Gate $Gate 2>&1 | Out-Null
        }
        try {
            $deadline = (Get-Date).AddSeconds(60)
            while ((Get-Date) -lt $deadline -and @(Get-Events $q | Where-Object event -eq 'quota').Count -lt 1) { Start-Sleep -Seconds 1 }
            Start-Sleep -Seconds 4
            # chain cf, cj, oc, cc all refused once; with memory the slot makes no further gate call while it waits
            (Get-Calls $q).Count | Should -Be 4
            # the wait is 600 s, but a change of workers-out.txt wakes the slot; the remembered workers are still skipped
            Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\workers-out.txt') -Value 'y'
            Start-Sleep -Seconds 6
            (Get-Calls $q).Count | Should -Be 4
        } finally {
            New-Item -ItemType File -Force (Join-Path $q 'slots\s.stop') | Out-Null
            $null = Wait-Job $job -Timeout 60
            Remove-Job $job -Force
        }
    }
}
