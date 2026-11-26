#requires -Version 7.0
# Core tests: state writes, ancestry, tab roots, the shared snapshot, protection.
# Run:  Invoke-Pester .\tests
# Every test uses a scratch LOCALAPPDATA, so real state is never touched, and
# nothing here opens a window, starts the scheduler or kills a process.

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Scratch = Join-Path $script:Repo ('.tmp\aiagents-tests-' + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Scratch | Out-Null
    $env:LOCALAPPDATA = $script:Scratch
    $env:AIAGENTS_SILENT = '1'
    . (Join-Path $script:Repo 'src\process-snapshot.ps1')
    . (Join-Path $script:Repo 'src\agents.ps1')
    # a synthetic Win32_Process-shaped row
    function New-Row {
        param([int]$ProcessId, [int]$ParentProcessId, [string]$Name, [datetime]$Created, [string]$CommandLine = '', [string]$ExecutablePath = '')
        [pscustomobject]@{ ProcessId = $ProcessId; ParentProcessId = $ParentProcessId; Name = $Name; CreationDate = $Created; CommandLine = $CommandLine; ExecutablePath = $ExecutablePath; WorkingSetSize = 1MB; KernelModeTime = 0; UserModeTime = 0 }
    }
    function New-Table {
        param([object[]]$Rows)
        $map = @{}; $kids = @{}
        foreach ($r in $Rows) {
            $map[[int]$r.ProcessId] = $r
            $up = [int]$r.ParentProcessId
            if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
            $kids[$up].Add($r)
        }
        @{ Map = $map; Kids = $kids }
    }
}

AfterAll {
    Remove-Item -LiteralPath $script:Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Describe '_ai-json-write' {
    It 'round-trips a hashtable and leaves no tmp file' {
        $p = Join-Path $script:Scratch 'AIAgents\t1.json'
        [void](_ai-state-dir)
        _ai-json-write $p @{ a = 1; b = 'x' }
        (_ai-json-read $p).a | Should -Be 1
        @(Get-ChildItem (Split-Path $p) -Filter 't1.json.*.tmp').Count | Should -Be 0
    }
    It 'survives a concurrent reader holding the file open' {
        $p = Join-Path $script:Scratch 'AIAgents\t2.json'
        _ai-json-write $p @{ n = 0 }
        $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite')   # a reader with no Delete share, like Get-Content
        try { _ai-json-write $p @{ n = 1 } } finally { $fs.Dispose() }
        # either the write landed (retry succeeded after the reader let go) or it was dropped cleanly; never litter
        @(Get-ChildItem (Split-Path $p) -Filter 't2.json.*.tmp').Count | Should -Be 0
        (_ai-json-read $p).n | Should -BeIn @(0, 1)
    }
    It 'sweeps stale tmp files from earlier failures' {
        $p = Join-Path $script:Scratch 'AIAgents\t3.json'
        $stale = "$p.99999.tmp"
        Set-Content $stale 'x'; (Get-Item $stale).LastWriteTime = (Get-Date).AddMinutes(-5)
        _ai-json-write $p @{ ok = $true }
        Test-Path $stale | Should -BeFalse
    }
}

Describe '_ai-mask-secrets' {
    It 'keeps masking the existing key, token, secret and password forms' {
        _ai-mask-secrets 'api_key=alpha token:bravo secret charlie password=delta' | Should -Be 'api_key=*** token:*** secret *** password=***'
    }
    It 'masks URL query values for every supported name' {
        _ai-mask-secrets 'https://host/path?key=one&token=two&sig=three&secret=four&password=five&access_token=six' | Should -Be 'https://host/path?key=***&token=***&sig=***&secret=***&password=***&access_token=***'
    }
    It 'masks every supported raw token prefix' {
        _ai-mask-secrets 'sk-12345678 sk-ant-12345678 ghp_12345678 gho_12345678 github_pat_12345678 xoxb-12345678 xoxp-12345678 AKIA12345678 AIza12345678' | Should -Be 'sk-*** sk-ant-*** ghp_*** gho_*** github_pat_*** xoxb-*** xoxp-*** AKIA*** AIza***'
    }
    It 'masks x-api-key header values' {
        _ai-mask-secrets "x-api-key: XXXXXXXXXXXX`r`nOther: visible" | Should -Be "x-api-key: ***`r`nOther: visible"
    }
    It 'leaves a plain path unchanged' {
        _ai-mask-secrets 'C:\Users\person\project\src' | Should -Be 'C:\Users\person\project\src'
    }
}

Describe '_ai-model-families' {
    It 'uses the public defaults when no config exists' {
        Remove-Item -LiteralPath (Join-Path $script:Scratch 'AIAgents\config.json') -Force -ErrorAction SilentlyContinue
        @(_ai-model-families) | Should -Be @('Opus', 'Sonnet', 'Haiku')
    }
    It 'reads configured model families' {
        $path = Join-Path $script:Scratch 'AIAgents\config.json'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        Set-Content -LiteralPath $path -Value '{"modelFamilies":["Opus","Zeta"]}'
        @(_ai-model-families) | Should -Be @('Opus', 'Zeta')
    }
    It 'uses the public defaults when modelFamilies is not an array' {
        $path = Join-Path $script:Scratch 'AIAgents\config.json'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        Set-Content -LiteralPath $path -Value '{"modelFamilies":"x"}'
        @(_ai-model-families) | Should -Be @('Opus', 'Sonnet', 'Haiku')
    }
}

Describe '_ai-ancestors and _ai-tab-root' {
    BeforeAll {
        $t0 = Get-Date '2026-09-29 10:00:00'
        $script:rows = @(
            (New-Row 100 1   'WindowsTerminal.exe' $t0)
            (New-Row 200 100 'pwsh.exe'  $t0.AddSeconds(1)  'pwsh -NoExit')
            (New-Row 300 200 'claude.exe' $t0.AddSeconds(2) 'claude --dangerously-skip-permissions')
            (New-Row 400 300 'cmd.exe'   $t0.AddSeconds(3))
            (New-Row 500 400 'pwsh.exe'  $t0.AddSeconds(4)  'pwsh -NoProfile -Command tool')
            (New-Row 510 500 'conhost.exe' $t0.AddSeconds(4))
            # a hidden job shell under WmiPrvSE with its own conhost: NOT a tab
            (New-Row 600 7   'WmiPrvSE.exe' $t0)
            (New-Row 610 600 'pwsh.exe'  $t0.AddSeconds(5)  'pwsh -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand AAAA')
            (New-Row 611 610 'conhost.exe' $t0.AddSeconds(5))
            (New-Row 620 610 'claude.exe' $t0.AddSeconds(6) 'claude -p job')
            # a reused pid: "parent" 700 started AFTER its "child" 710
            (New-Row 700 1   'pwsh.exe'  $t0.AddSeconds(20) 'pwsh -NoExit')
            (New-Row 710 700 'codex.exe' $t0.AddSeconds(10) 'codex exec x')
        )
        $script:tbl = New-Table $script:rows
    }
    It 'walks nearest-first up to the terminal' {
        $anc = @(_ai-ancestors -Map $script:tbl.Map -ProcessId 500)
        ($anc | ForEach-Object ProcessId) | Should -Be @(400, 300, 200, 100)
    }
    It 'resolves a nested tool shell to the OUTERMOST shell under the terminal' {
        $anc = _ai-ancestors -Map $script:tbl.Map -ProcessId 500
        $root = _ai-tab-root -Map $script:tbl.Map -Kids $script:tbl.Kids -Ancestors $anc -Self $script:tbl.Map[500]
        $root.Pid | Should -Be 200
        $root.Kind | Should -Be 'wt'
    }
    It 'does not treat a hidden WMI job shell with a conhost as a tab' {
        $anc = _ai-ancestors -Map $script:tbl.Map -ProcessId 620
        $root = _ai-tab-root -Map $script:tbl.Map -Kids $script:tbl.Kids -Ancestors $anc -Self $script:tbl.Map[620]
        $root | Should -BeNullOrEmpty
    }
    It 'stops at a recycled parent pid (parent younger than child)' {
        @(_ai-ancestors -Map $script:tbl.Map -ProcessId 710).Count | Should -Be 0
    }
}

Describe 'shared snapshot' {
    It 'ignores a recent snapshot made by the old positional title mapper' {
        $f = Join-Path $script:Scratch 'AIAgents\agents.json'
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $f))
        $at = (Get-Date).ToUniversalTime().AddSeconds(-30).ToString('o')
        Set-Content -LiteralPath $f -Value ('{"at":"' + $at + '","agents":[{"Pid":41148,"TabName":"my-project~"}]}')
        _ai-snapshot-read -MaxAgeSec 300 | Should -BeNullOrEmpty
    }
    It 'returns a fresh process walk when the shared cache cannot be replaced' {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $scope = if (([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { 'admin' } else { 'user' }
        $cache = Join-Path $script:Scratch "AIAgents\processes-$scope.clixml"
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cache))
        Set-Content -LiteralPath $cache -Value 'locked cache' -Encoding utf8
        (Get-Item -LiteralPath $cache).LastWriteTime = (Get-Date).AddMinutes(-1)
        Mock Get-CimInstance { New-Row -ProcessId 42 -ParentProcessId 1 -Name 'agent.exe' -Created (Get-Date) }
        $locked = [IO.File]::Open($cache, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        try {
            $rows = @(Get-AiProcessSnapshot -MaxAgeSec 0)
            $rows.Count | Should -Be 1
            $rows[0].ProcessId | Should -Be 42
        } finally { $locked.Dispose() }
        Test-Path -LiteralPath "$cache.$PID.tmp" | Should -BeFalse
    }
    It 'writes agents.json from a live walk and serves it back with -Cached' {
        $live = @(Get-AiAgent)
        $snap = Get-AiAgentSnapshot
        $snap | Should -Not -BeNullOrEmpty
        $snap.Agents | Should -Be $live.Count
        $cached = @(Get-AiAgent -Cached -MaxAgeSec 300)
        $cached.Count | Should -Be $live.Count
        if ($cached.Count -gt 0) {
            $cached[0].Started | Should -BeOfType [datetime]
            $cached[0].Age | Should -BeOfType [timespan]
            $cached[0].PSObject.TypeNames[0] | Should -Be 'Ai.Agent'
        }
    }
    It 'falls back to a live walk when the snapshot is stale' {
        $f = Join-Path $script:Scratch 'AIAgents\agents.json'
        if (Test-Path $f) { (Get-Item $f).LastWriteTime = (Get-Date).AddHours(-1) }
        $script:AiSnapshotWroteAt = [datetime]::MinValue
        $null = @(Get-AiAgent -Cached -MaxAgeSec 30)
        ((Get-Date) - (Get-Item $f).LastWriteTime).TotalSeconds | Should -BeLessThan 30
    }
}

Describe 'Protect-AiSession' {
    It 'protects this process chain by default (the old $Pid parameter protected nothing)' {
        Protect-AiSession
        $p = Get-AiProtectedPid
        $p.ContainsKey($PID) | Should -BeTrue
    }
    It 'still accepts -Pid as an alias and stores Start as a string' {
        Protect-AiSession -Pid $PID -Reason 'alias'
        $raw = _ai-json-read (Join-Path $script:Scratch 'AIAgents\protected.json')
        $raw["$PID"].Start | Should -BeOfType [string]
        Unprotect-AiSession -Pid $PID
        (Get-AiProtectedPid).ContainsKey($PID) | Should -BeFalse
    }
}

Describe 'Stop-AiAgent binding' {
    It 'accepts piped agents by Pid property and does not throw on an empty pipeline' {
        Mock Get-AiAgent { @() }
        { @() | Stop-AiAgent -WhatIf } | Should -Not -Throw
        { Get-AiAgent -Orphans | Stop-AiAgent -WhatIf } | Should -Not -Throw
    }
    It 'refuses a pid that is not a known agent' {
        $err = $null
        Stop-AiAgent -Id 4 -WhatIf -ErrorVariable err -ErrorAction SilentlyContinue
        "$err" | Should -Match 'not a known AI agent'
    }
}

Describe 'Get-AiTerminalTitle' {
    It 'caches an empty result instead of re-walking on every call' {
        $script:AiWtTitles = @(); $script:AiWtTitlesAt = Get-Date
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $null = Get-AiTerminalTitle
        $sw.ElapsedMilliseconds | Should -BeLessThan 200
    }
}

Describe 'tab name identity' {
    It 'does not turn a shared Codex cwd or a terminal title position into a PID identity' {
        $started = Get-Date '2026-10-09 10:00:00'
        $agents = @(
            [pscustomobject]@{ Pid = 41148; TabPid = 5212; ParentPid = 5212; Brand = 'codex'; Kind = 'agent'; Started = $started; CommandLine = 'codex -C C:\src' }
            [pscustomobject]@{ Pid = 62212; TabPid = 11888; ParentPid = 11888; Brand = 'codex'; Kind = 'agent'; Started = $started.AddSeconds(1); CommandLine = 'codex -C C:\src' }
        )
        $tabs = @(
            [pscustomobject]@{ Pid = 5212; Name = ''; Cwd = 'C:\src' }
            [pscustomobject]@{ Pid = 11888; Name = ''; Cwd = 'C:\src' }
        )
        $names = _ai-tab-name-map -Results $agents -Registry $tabs -Sidecars @{}
        $names[5212] | Should -Be 'src'
        $names[11888] | Should -Be 'src'
        @($names.Values | Where-Object { $_ -match 'Astra|~' }).Count | Should -Be 0
    }
    It 'keeps exact tab registry and Claude PID sidecar names' {
        $agents = @([pscustomobject]@{ Pid = 301; TabPid = 201; ParentPid = 201; Brand = 'claude'; Kind = 'agent'; Started = Get-Date })
        $tabs = @([pscustomobject]@{ Pid = 201; Name = ''; Cwd = 'C:\src' }, [pscustomobject]@{ Pid = 202; Name = 'Owner task'; Cwd = 'C:\src' })
        $names = _ai-tab-name-map -Results $agents -Registry $tabs -Sidecars @{ 'claude-301' = [pscustomobject]@{ session_name = 'Claude work' } }
        $names[201] | Should -Be 'Claude work'
        $names[202] | Should -Be 'Owner task'
    }
}

Describe 'Codex brand rule' {
    It 'classifies tools Codex bundles as helpers, not agents' {
        $rule = $script:AiAgentRulesBuiltIn | Where-Object { $_.Brand -eq 'codex' }
        $vendor = 'C:\Users\x\AppData\Roaming\npm\node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc'
        $cases = @(
            @('rg.exe', "$vendor\codex-path\rg.exe", 'rg -l foo C:\src'),
            @('codex-command-runner.exe', "$vendor\codex-resources\codex-command-runner.exe", 'codex-command-runner.exe --x'),
            @('codex-windows-sandbox-setup.exe', "$vendor\codex-resources\codex-windows-sandbox-setup.exe", '')
        )
        foreach ($case in $cases) {
            $name, $exe, $cmd = $case
            (($name -match $rule.Exe) -or ("$exe $cmd" -match $rule.Cmd)) | Should -BeTrue
            "$name $cmd" -match $rule.Helper | Should -BeTrue -Because "$name is a tool a Codex shell ran"
        }
        'codex.exe codex -C C:\src' -match $rule.Helper | Should -BeFalse
        'node.exe node C:\npm\node_modules\@openai\codex\bin\codex.js' -match $rule.Helper | Should -BeFalse
    }
}

Describe 'orphan helper reaping' {
    BeforeAll { . (Join-Path $script:Repo 'src\scheduler.ps1') }
    It 'selects only running helpers whose owning agent is gone' {
        $t = (Get-Process -Id $PID).StartTime
        $row = { param($Id, $Kind, $Orphan, $Of, $Cmd = 'rg -l x') [pscustomobject]@{ Pid = $Id; Brand = 'codex'; Name = 'rg.exe'; Kind = $Kind; Orphan = $Orphan; OrphanOf = $Of; IsSelfChain = $false; CommandLine = $Cmd; Started = $t } }
        Mock Get-AiAgent { @(
            (& $row 101 'helper' $true 'codex 9')            # reap
            (& $row 102 'helper' $true $null)                # owner unknown: spare
            (& $row 103 'helper' $false $null)               # launcher alive: spare
            (& $row 104 'agent' $true 'codex 9')             # an agent, never by this path
            (& $row 105 'helper' $true 'codex 9' 'x keepalive')
            (& $row 106 'helper' $true 'codex 9')            # protected
            ((& $row 107 'helper' $true 'codex 9') | Add-Member -PassThru Stuck $true)  # stuck exiting: reported, not reaped
        ) }
        Mock Get-AiProtectedPid { @{ 106 = 'x' } }
        Mock Get-Process { if ($Id -eq 107) { return $null }; [pscustomobject]@{ Id = $Id; StartTime = $t } }
        @(_ai-orphan-helpers).Pid | Should -Be @(101)
        $script:AiReapStuck | Should -Be @('107 rg.exe')
    }
    It 'spares a recycled pid' {
        $t = Get-Date '2026-10-05'
        Mock Get-AiAgent { @([pscustomobject]@{ Pid = 201; Brand = 'codex'; Name = 'rg.exe'; Kind = 'helper'; Orphan = $true; OrphanOf = 'codex 9'; IsSelfChain = $false; CommandLine = ''; Started = $t }) }
        Mock Get-AiProtectedPid { @{} }
        Mock Get-Process { [pscustomobject]@{ Id = 201; StartTime = $t.AddDays(3) } }
        @(_ai-orphan-helpers).Count | Should -Be 0
    }
}
