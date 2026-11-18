#requires -Version 7.0
# Piece gate refusals: every case here is refused before any worker CLI is started.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Gate = Join-Path $script:Repo 'bin\piece.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Dir = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-piece-test-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Dir | Out-Null
    $script:Accounts = Join-Path $script:Dir 'accounts.json'
    '{ "accounts": [ { "alias": "worker", "command": "codex", "configDir": "%TEMP%\\none" } ] }' | Set-Content -LiteralPath $script:Accounts
    function Invoke-Gate([string[]]$GateArgs) {
        $env:AIAGENTS_ACCOUNTS = $script:Accounts
        $env:AIPWSH_SETTINGS = Join-Path $script:Dir 'no-settings.json'
        $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Gate @GateArgs 2>&1
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) }
    }
}
AfterAll { Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'piece.ps1 refusals' {
    It 'refuses more than three files' {
        $r = Invoke-Gate @('-To', 'worker', '-Dir', $script:Dir, '-Files', 'a.py,b.py,c.py,d.py', '-Check', 'exit 0', '-Brief', 'x')
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'at most 3'
    }
    It 'refuses a piece with no check' {
        $r = Invoke-Gate @('-To', 'worker', '-Dir', $script:Dir, '-Files', 'a.py', '-Brief', 'x')
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'no -Check'
    }
    It 'refuses an over-long brief' {
        $r = Invoke-Gate @('-To', 'worker', '-Dir', $script:Dir, '-Files', 'a.py', '-Check', 'exit 0', '-Brief', ('x' * 4001))
        $r.Code | Should -Be 2
    }
    It 'refuses a file outside -Dir' {
        $r = Invoke-Gate @('-To', 'worker', '-Dir', $script:Dir, '-Files', '..\escape.py', '-Check', 'exit 0', '-Brief', 'x')
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'outside -Dir'
    }
    It 'refuses an unknown -Effort value' {
        $r = Invoke-Gate @('-To', 'worker', '-Dir', $script:Dir, '-Files', 'a.py', '-Check', 'exit 0', '-Brief', 'x', '-Effort', 'turbo')
        $r.Code | Should -Not -Be 0
        $r.Text | Should -Match 'Effort'
    }
    It 'refuses a model id with shell characters' {
        $r = Invoke-Gate @('-To', 'worker', '-Model', "x'; calc; '", '-Dir', $script:Dir, '-Files', 'a.py', '-Check', 'exit 0', '-Brief', 'x')
        $r.Code | Should -Be 2
        $r.Text | Should -Match 'Model'
    }
    It 'refuses a session id with shell characters' {
        $r = Invoke-Gate @('-To', 'worker', '-Session', 'a b;c', '-Dir', $script:Dir, '-Files', 'a.py', '-Check', 'exit 0', '-Brief', 'x')
        $r.Code | Should -Be 2
    }
    It 'refuses an unknown worker' {
        $r = Invoke-Gate @('-To', 'nobody', '-Dir', $script:Dir, '-Files', 'a.py', '-Check', 'exit 0', '-Brief', 'x')
        $r.Code | Should -Be 2
        $r.Text | Should -Match "no account 'nobody'"
    }
}
