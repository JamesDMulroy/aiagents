BeforeAll {
    $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    $definition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Resolve-PieceDefaults' }, $true)
    if (-not $definition) { throw 'Resolve-PieceDefaults was not found in bin/piece.ps1.' }
    . ([scriptblock]::Create($definition.Extent.Text))
    $resultDefinition = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-PieceResultForRun' }, $true)
    if (-not $resultDefinition) { throw 'Get-PieceResultForRun was not found in bin/piece.ps1.' }
    . ([scriptblock]::Create($resultDefinition.Extent.Text))
    $Hard = @{ Steps = 30 }
}

Describe 'Resolve-PieceDefaults' {
    It 'defaults cj reserve pieces to medium effort and 20 steps' {
        $result = Resolve-PieceDefaults -To cj -Model '' -Effort '' -MaxSteps 15 -Bound @{}
        $result.Model | Should -Be 'gpt-reserve'
        $result.Effort | Should -Be 'medium'
        $result.MaxSteps | Should -Be 20
    }

    It 'keeps an explicitly selected Luna model and low effort' {
        $result = Resolve-PieceDefaults -To cf -Model 'gpt-6-luna' -Effort low -MaxSteps 15 -Bound @{}
        $result.Model | Should -Be 'gpt-6-luna'
        $result.Effort | Should -Be 'low'
        $result.MaxSteps | Should -Be 15
    }

    It 'keeps explicitly supplied step counts' {
        $result = Resolve-PieceDefaults -To cj -Model gpt-reserve -Effort medium -MaxSteps 12 -Bound @{ MaxSteps = 12 }
        $result.MaxSteps | Should -Be 12
    }

    It 'leaves oc defaults unchanged' {
        $result = Resolve-PieceDefaults -To oc -Model '' -Effort '' -MaxSteps 15 -Bound @{}
        $result.Model | Should -Be 'kimi'
        $result.Effort | Should -Be ''
        $result.MaxSteps | Should -Be 15
    }

    It 'maps the short Codex model names for cj and cf' {
        $expected = @{ luna = 'gpt-6-luna'; sol = 'gpt-6.1-sol'; astra = 'gpt-6-astra'; reserve = 'gpt-reserve' }
        foreach ($to in 'cj', 'cf') {
            foreach ($name in $expected.Keys) {
                (Resolve-PieceDefaults -To $to -Model $name -Effort '' -MaxSteps 15 -Bound @{}).Model | Should -Be $expected[$name]
            }
        }
    }

    It 'leaves full Codex and OpenCode model names unchanged' {
        (Resolve-PieceDefaults -To cj -Model 'gpt-6-luna' -Effort '' -MaxSteps 15 -Bound @{}).Model | Should -Be 'gpt-6-luna'
        (Resolve-PieceDefaults -To oc -Model kimi -Effort '' -MaxSteps 15 -Bound @{}).Model | Should -Be kimi
    }

    It 'marks a run with no steps and no tokens as an error' {
        Get-PieceResultForRun -Steps 0 -Tokens 0 -Changed $false | Should -Be error
    }
}

Describe 'piece token usage accounting' {
    BeforeAll {
        $script:dir = Join-Path $TestDrive 'r'
        $script:oldJimmyDispatch = $env:AIAGENTS_JIMMY_DISPATCH
        $env:AIAGENTS_JIMMY_DISPATCH = Join-Path $script:dir 'no-such-dispatch.py'
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        foreach ($name in 'Get-UsageParts', 'Write-PieceUsage') {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (-not $fn) { throw "$name was not found in bin/piece.ps1." }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
    }

    It 'counts OpenCode input, cache and output parts' {
        $p = Get-UsageParts oc ([pscustomobject]@{ input = 10; output = 5; reasoning = 2; cache = [pscustomobject]@{ read = 3; write = 4 } })
        $p.in | Should -Be 17; $p.cached | Should -Be 3; $p.out | Should -Be 5; $p.reasoning | Should -Be 2
    }
    It 'does not add Codex cached input a second time' {
        $p = Get-UsageParts codex ([pscustomobject]@{ input_tokens = 10; cached_input_tokens = 3; output_tokens = 5; reasoning_output_tokens = 2 })
        $p.in | Should -Be 10; $p.cached | Should -Be 3; $p.out | Should -Be 5; $p.reasoning | Should -Be 2
    }
    It 'counts Claude cache read and creation as input' {
        $p = Get-UsageParts claude ([pscustomobject]@{ input_tokens = 10; cache_read_input_tokens = 3; cache_creation_input_tokens = 4; output_tokens = 5 })
        $p.in | Should -Be 17; $p.cached | Should -Be 3; $p.out | Should -Be 5; $p.reasoning | Should -Be 0
    }
    It 'appends the expected shared usage ledger entry' {
        $old = $env:LOCALAPPDATA
        $tempLocal = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        $env:LOCALAPPDATA = $tempLocal
        try {
            Write-PieceUsage -Agent oc -Model kimi -Effort '' -Job 'session-1' -In 17 -Cached 3 -Out 5 -Reasoning 2 -Steps 4 -Secs 8 -Result pass
            $row = Get-Content (Join-Path $env:LOCALAPPDATA 'AIAgents\usage.jsonl') | ConvertFrom-Json
            $row.source | Should -Be piece; $row.agent | Should -Be oc; $row.model | Should -Be kimi; $row.effort | Should -Be ''
            $row.role | Should -Be piece; $row.job | Should -Be session-1; $row.in | Should -Be 17; $row.cached | Should -Be 3
            $row.out | Should -Be 5; $row.reasoning | Should -Be 2; $row.total | Should -Be 24; $row.steps | Should -Be 4; $row.secs | Should -Be 8; $row.result | Should -Be pass
        } finally { $env:LOCALAPPDATA = $old; Remove-Item -LiteralPath $tempLocal -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Test-ShouldAutoRetry' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-ShouldAutoRetry' }, $true)
        if (-not $fn) { throw 'Test-ShouldAutoRetry was not found in bin/piece.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
    }
    It 'retries cj and cf no-change results with a session' {
        Test-ShouldAutoRetry cj no-change session-1 | Should -BeTrue
        Test-ShouldAutoRetry cf no-change session-1 | Should -BeTrue
    }
    It 'does not retry other results, providers, missing sessions, or when disabled' {
        Test-ShouldAutoRetry oc no-change session-1 | Should -BeFalse
        Test-ShouldAutoRetry cj pass session-1 | Should -BeFalse
        Test-ShouldAutoRetry cj no-change '' | Should -BeFalse
        Test-ShouldAutoRetry cj no-change session-1 -NoAutoRetry | Should -BeFalse
    }
}

Describe 'piece folder lock' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        foreach ($name in 'Test-PieceLockFree', 'Enter-PieceLock', 'Exit-PieceLock') {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (-not $fn) { throw "$name was not found in bin/piece.ps1." }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        function Refuse([string]$Message) { throw $Message }
        $env:LOCALAPPDATA = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        $testDir = Join-Path $env:LOCALAPPDATA 'piece-dir'
        New-Item -ItemType Directory -Force -Path $testDir | Out-Null
    }
    AfterEach {
        if ($script:PieceLockStream) { Exit-PieceLock }
        Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'AIAgents\locks') -Filter '*.lock' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    AfterAll { Remove-Item -LiteralPath $env:LOCALAPPDATA -Recurse -Force -ErrorAction SilentlyContinue }

    It 'first lock succeeds' {
        Enter-PieceLock $testDir
        $script:PieceLockPath | Should -Exist
        Exit-PieceLock
    }
    It 'second live owner is refused' {
        $live = [pscustomobject]@{ pid = 42; startTime = (Get-Date).ToString('o') }
        (Test-PieceLockFree ($live | ConvertTo-Json) { param($id) [pscustomobject]@{ StartTime = [DateTime]$live.startTime } }) | Should -BeFalse
    }
    It 'takes over a dead owner lock' {
        (Test-PieceLockFree '{"pid":42,"startTime":"2020-01-01T00:00:00.0000000Z"}' { param($id) $null }) | Should -BeTrue
    }
    It 'exit only removes our own lock' {
        Enter-PieceLock $testDir
        $path = $script:PieceLockPath
        $foreign = @{ pid = 999999; startTime = (Get-Date).ToString('o') } | ConvertTo-Json -Compress
        $bytes = [Text.Encoding]::UTF8.GetBytes($foreign)
        $script:PieceLockStream.SetLength(0); $script:PieceLockStream.Position = 0
        $script:PieceLockStream.Write($bytes, 0, $bytes.Length); $script:PieceLockStream.Flush($true)
        Exit-PieceLock
        $path | Should -Exist
        (Get-Content -LiteralPath $path -Raw) | Should -Match '999999'
    }
    It 'exit removes our own lock' {
        Enter-PieceLock $testDir
        $path = $script:PieceLockPath
        Exit-PieceLock
        $path | Should -Exist
        { Enter-PieceLock $testDir } | Should -Not -Throw
        $script:PieceLockPath | Should -Be $path
        Exit-PieceLock
    }
    It 'different directories do not block each other' {
        $other = Join-Path $env:LOCALAPPDATA 'other-dir'
        New-Item -ItemType Directory -Force -Path $other | Out-Null
        Enter-PieceLock $testDir; $first = $script:PieceLockPath
        $firstStream = $script:PieceLockStream; $firstStartTime = $script:PieceLockStartTime
        Enter-PieceLock $other; $second = $script:PieceLockPath
        $first | Should -Not -Be $second
        Exit-PieceLock
        $script:PieceLockPath = $first; $script:PieceLockStream = $firstStream; $script:PieceLockStartTime = $firstStartTime
        Exit-PieceLock
    }
}

Describe 'piece syntax gate' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-PieceFileSyntax' }, $true)
        if (-not $fn) { throw 'Test-PieceFileSyntax was not found in bin/piece.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
    }

    It 'returns null for a valid PowerShell file' {
        $file = Join-Path $TestDrive 'good.ps1'
        Set-Content -LiteralPath $file -Value '$value = 1'
        Test-PieceFileSyntax $file | Should -BeNullOrEmpty
    }
    It 'reports the line of a PowerShell parse error' {
        $file = Join-Path $TestDrive 'broken.ps1'
        Set-Content -LiteralPath $file -Value 'function Test-It {'
        (Test-PieceFileSyntax $file) | Should -Match 'line'
    }
    It 'catches misplaced Python future imports during compilation' {
        $file = Join-Path $TestDrive 'broken.py'
        Set-Content -LiteralPath $file -Value "import os`nfrom __future__ import annotations"
        (Test-PieceFileSyntax $file) | Should -Match 'parse error'
    }
    It 'reports the checked Python file line for an unexpected indent' {
        $file = Join-Path $TestDrive 'indent.py'
        Set-Content -LiteralPath $file -Value @('value = 1', 'value = 2', 'value = 3', 'value = 4', '    value = 5')
        (Test-PieceFileSyntax $file) | Should -Match 'line 5'
    }
    It 'accepts valid JSON' {
        $file = Join-Path $TestDrive 'good.json'
        Set-Content -LiteralPath $file -Value '{"ok":true}'
        Test-PieceFileSyntax $file | Should -BeNullOrEmpty
    }
    It 'reports invalid JSON' {
        $file = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $file -Value '{ invalid'
        (Test-PieceFileSyntax $file) | Should -Match 'parse error'
    }
    It 'ignores Markdown files' {
        $file = Join-Path $TestDrive 'notes.md'
        Set-Content -LiteralPath $file -Value '{ not code'
        Test-PieceFileSyntax $file | Should -BeNullOrEmpty
    }
}

Describe 'piece gate refusals' {
    BeforeAll {
    }
    AfterAll {
        $env:AIAGENTS_JIMMY_DISPATCH = $script:oldJimmyDispatch
    }
    BeforeAll {
        $script:gate = Join-Path (Split-Path $PSScriptRoot) 'bin\piece.ps1'
        $script:dir = Join-Path $TestDrive 'r'; $null = New-Item -ItemType Directory -Force $script:dir
        $script:oldLocal = $env:LOCALAPPDATA; $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        function Invoke-Gate { $out = & pwsh -NoProfile -File $script:gate @args 2>$null; [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n") } }
    }
    AfterAll { $env:LOCALAPPDATA = $script:oldLocal }
    It 'refuses a piece with no worker named' {
        $r = Invoke-Gate -Model x -Dir $script:dir -Files a.py -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'name the worker'
    }
    It 'refuses a piece with no model named' {
        $r = Invoke-Gate -To cj -Effort low -Dir $script:dir -Files a.py -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'name the model'
    }
    It 'refuses a Codex piece with no effort named' {
        $r = Invoke-Gate -To cj -Model gpt-reserve -Dir $script:dir -Files a.py -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'name the effort'
    }
    It 'refuses a jimmy piece with more than one file' {
        $r = Invoke-Gate -To jimmy -Dir $script:dir -Files 'a.py,b.py' -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'exactly one file'
    }
    It 'refuses a security piece for jimmy' {
        $r = Invoke-Gate -To jimmy -Dir $script:dir -Files a.py -Check 'exit 0' -Brief 'store the password hash'
        $r.Code | Should -Be 2; $r.Text | Should -Match 'security or privacy'
    }
    It 'refuses tool code for jimmy' {
        $r = Invoke-Gate -To jimmy -Dir $script:dir -Files bin/tool.ps1 -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'docs, fixtures, test scaffolds and markup only'
    }
    It 'refuses source code for jimmy' {
        $r = Invoke-Gate -To jimmy -Dir $script:dir -Files src/app.py -Check 'exit 0' -Brief b
        $r.Code | Should -Be 2; $r.Text | Should -Match 'docs, fixtures, test scaffolds and markup only'
    }
    It 'allows configured jimmy file kinds through to dispatcher validation' {
        foreach ($file in @('docs/page.md', 'tests/Thing.Tests.ps1', 'tests/test_thing.py')) {
            $r = Invoke-Gate -To jimmy -Dir $script:dir -Files $file -Check 'exit 0' -Brief b
            $r.Code | Should -Be 2; $r.Text | Should -Match 'not configured'
            $r.Text | Should -Not -Match 'docs, fixtures, test scaffolds and markup only'
        }
    }
    It 'refuses jimmy when no dispatcher is configured' {
        $r = Invoke-Gate -To jimmy -Dir $script:dir -Files a.md -Check 'exit 0' -Brief 'write a slug function'
        $r.Code | Should -Be 2; $r.Text | Should -Match 'not configured'
    }
}
Describe 'Resolve-PieceFiles' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Resolve-PieceFiles' }, $true)
        if (-not $fn) { throw 'Resolve-PieceFiles was not found in bin/piece.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
    }

    It 'splits comma-separated names' {
        @(Resolve-PieceFiles 'a.ps1,b.ps1') | Should -Be @('a.ps1', 'b.ps1')
    }
    It 'removes matching single quotes from each name' {
        @(Resolve-PieceFiles "'a.ps1','b.ps1'") | Should -Be @('a.ps1', 'b.ps1')
    }
    It 'removes matching double quotes around a spaced name' {
        @(Resolve-PieceFiles '"a b.ps1"') | Should -Be @('a b.ps1')
    }
    It 'drops empty entries' {
        @(Resolve-PieceFiles ' , ,') | Should -HaveCount 0
    }
    It 'keeps a quote when there is no matching pair' {
        @(Resolve-PieceFiles "'a.ps1") | Should -Be @("'a.ps1")
    }
}

Describe 'Resolve-PieceCapResult' {
    BeforeAll {
        $source = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\bin\piece.ps1') -Raw
        $match = [regex]::Match($source, '(?ms)^function Resolve-PieceCapResult \{.*?(?=^function|\z)')
        . ([scriptblock]::Create($match.Value))
        $match = [regex]::Match($source, '(?ms)^function Get-PieceFinalResult \{.*?(?=^function|\z)')
        . ([scriptblock]::Create($match.Value))
    }

    It 'stops after a cap even when check passes and scope is clean' {
        $actual = Resolve-PieceCapResult -CapReached $true -CheckPassed $true -OutsideEdits $false -CapText 'token cap (2k > 1k)'

        $actual.Result | Should -Be 'stopped'
        $actual.ExitCode | Should -Be 3
        $actual.OverCap | Should -BeFalse
    }

    It 'keeps a cap as stopped when the check fails or scope is dirty' {
        (Resolve-PieceCapResult -CapReached $true -CheckPassed $false -OutsideEdits $false -CapText 'step cap (3)').Result | Should -Be 'stopped'
        (Resolve-PieceCapResult -CapReached $true -CheckPassed $true -OutsideEdits $true -CapText 'time cap (1 min)').Result | Should -Be 'stopped'
    }

    It 'preserves the cap stop in the final-result function' {
        $actual = Get-PieceFinalResult -Stop 'token cap (2k > 1k)' -CheckResult pass -OutsideEdits $false -WorkerCode 0
        $actual.Result | Should -Be 'stopped'
        $actual.ExitCode | Should -Be 3
    }

    It 'keeps failed or dirty capped runs stopped with exit code 3' {
        (Get-PieceFinalResult -Stop 'step cap (3)' -CheckResult fail -OutsideEdits $false -WorkerCode 0).Result | Should -Be 'stopped'
        (Get-PieceFinalResult -Stop 'time cap (1 min)' -CheckResult pass -OutsideEdits $true -WorkerCode 0).ExitCode | Should -Be 3
    }

    It 'preserves the uncapped pass result and exit code' {
        $actual = Get-PieceFinalResult -Stop '' -CheckResult pass -OutsideEdits $false -WorkerCode 0
        $actual.Result | Should -Be 'pass'
        $actual.ExitCode | Should -Be 0
    }
}
