# Decision logic for the timestamp relay (src\relay.ps1). No real process is
# launched: node and the CLI are stand-in functions.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:Repo 'src\agents.ps1')
    . (Join-Path $script:Repo 'src\relay.ps1')
    function _ai-sq { param([string]$Text) return "'" + [System.Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent([string]$Text) + "'" }
    function Test-AiSilent { $false }
    function Capture-Node { $script:NodeArgs = @($args); $global:LASTEXITCODE = 7 }
    function Capture-Cli { $script:CliArgs = @($args); $script:CliInput = @($input); $global:LASTEXITCODE = 3 }
}

Describe 'Timestamp relay decision' {
    BeforeEach {
        $script:Saved = @{}
        foreach ($n in 'AIAGENTS_NO_TIMESTAMPS', 'AIAGENTS_RELAY_ACTIVE', 'AIAGENTS_SILENT', 'AIAGENTS_TAB', 'AIAGENTS_OWNER_PID') {
            $script:Saved[$n] = [Environment]::GetEnvironmentVariable($n)
            Remove-Item "Env:\$n" -ErrorAction Ignore
        }
        $env:AIAGENTS_TAB = '1'; $env:AIAGENTS_OWNER_PID = [string]$PID
    }
    AfterEach { foreach ($n in $script:Saved.Keys) { [Environment]::SetEnvironmentVariable($n, $script:Saved[$n]) } }

    It 'relays an interactive launch in an AI PowerShell tab' {
        (_ai-relay-decision -Arguments @('--model', 'x') -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeTrue
        (_ai-relay-decision -Arguments @() -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeTrue
    }
    It 'runs directly when AIAGENTS_NO_TIMESTAMPS=1' {
        $env:AIAGENTS_NO_TIMESTAMPS = '1'
        (_ai-relay-decision -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
    }
    It 'runs directly inside a relay, a worker, or a silent context' {
        $env:AIAGENTS_RELAY_ACTIVE = '1'
        (_ai-relay-decision -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
        Remove-Item Env:\AIAGENTS_RELAY_ACTIVE
        $env:AIAGENTS_SILENT = '1'
        (_ai-relay-decision -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
        Remove-Item Env:\AIAGENTS_SILENT
        (_ai-relay-decision -Silent $true -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
    }
    It 'runs directly outside an AI PowerShell tab or in another shell''s tab' {
        Remove-Item Env:\AIAGENTS_TAB
        (_ai-relay-decision -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
        $env:AIAGENTS_TAB = '1'; $env:AIAGENTS_OWNER_PID = '1'
        (_ai-relay-decision -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay | Should -BeFalse
    }
    It 'runs directly with redirected stdio or in a pipeline' {
        foreach ($case in @(@{ O = $true }, @{ I = $true }, @{ P = $true }, @{ E = $true })) {
            $r = _ai-relay-decision -Silent $false -InPipeline ([bool]$case.P) -ExpectingInput ([bool]$case.E) -OutputRedirected ([bool]$case.O) -InputRedirected ([bool]$case.I)
            $r.Relay | Should -BeFalse
        }
    }
    It 'runs print, exec and administrative invocations directly' {
        foreach ($argv in @(@('-p', 'hi'), @('--print', 'hi'), @('exec', 'task'), @('-C', 'dir', 'exec', 'x'), @('review'), @('--version'), @('-h'),
                            @('mcp', 'list'), @('login'), @('--output-format', 'json'), @('--output-format=json'))) {
            (_ai-relay-decision -Arguments $argv -Silent $false -InPipeline $false -ExpectingInput $false -OutputRedirected $false -InputRedirected $false).Relay |
                Should -BeFalse -Because ($argv -join ' ')
        }
    }
    It 'matches AI CLI image names only' {
        foreach ($n in 'claude', 'claude.exe', 'C:\x\codex.exe', 'gemini', 'aider') { _ai-relay-name-matches $n | Should -BeTrue -Because $n }
        foreach ($n in 'git', 'node', 'ollama', 'claude.ps1', 'claude.cmd', 'codex-command-runner.exe', 'rg.exe', '') { _ai-relay-name-matches $n | Should -BeFalse -Because $n }
    }
    It 'encodes arguments exactly, including spaces, quotes and empty strings' {
        $b64 = _ai-relay-spec -Exe 'C:\x\claude.exe' -Arguments @('a b', '', 'q"x', "it's", '--flag')
        $list = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64)) | ConvertFrom-Json
        $list.Count | Should -Be 6
        $list[0] | Should -Be 'C:\x\claude.exe'
        $list[1] | Should -Be 'a b'
        $list[2] | Should -Be ''
        $list[3] | Should -Be 'q"x'
        $list[4] | Should -Be "it's"
    }
}

Describe 'Timestamp relay stub text' {
    It 'parses and preserves a command name containing a Unicode quote' {
        $name = "claude`u{2019}cli"
        $text = _ai-relay-stub-text -CommandName $name
        { [scriptblock]::Create($text) } | Should -Not -Throw
        $stub = [scriptblock]::Create($text)
        $stub.Ast.Find({ param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $node.Value -ceq $name }, $true).Value | Should -BeExactly $name
    }
}

Describe 'Timestamp relay invocation' {
    BeforeEach {
        $script:NodeArgs = $null; $script:CliArgs = $null; $script:CliInput = $null
        $script:Saved = @{}
        foreach ($n in 'AIAGENTS_NO_TIMESTAMPS', 'AIAGENTS_RELAY_ACTIVE', 'AIAGENTS_SILENT', 'AIAGENTS_TAB', 'AIAGENTS_OWNER_PID') {
            $script:Saved[$n] = [Environment]::GetEnvironmentVariable($n)
            Remove-Item "Env:\$n" -ErrorAction Ignore
        }
        $env:AIAGENTS_TAB = '1'; $env:AIAGENTS_OWNER_PID = [string]$PID
        Mock Start-Process { throw 'Unexpected process launch' }
        Mock _ai-relay-resolve-exe { 'C:\fake\claude.exe' }
        Mock _ai-relay-host { [pscustomobject]@{ Node = 'Capture-Node'; Host = 'terminal-host.cjs' } }
    }
    AfterEach { foreach ($n in $script:Saved.Keys) { [Environment]::SetEnvironmentVariable($n, $script:Saved[$n]) } }

    It 'relays through the host and propagates the exit code' {
        Mock Test-AiSilent { $false }
        # not a TTY under Pester, so force the console probes
        Mock _ai-relay-decision { [pscustomobject]@{ Relay = $true; Reason = 'interactive' } }
        _ai-relay-run -CommandName claude -Arguments @('a b', '', 'x')
        $script:NodeArgs[0] | Should -Be 'terminal-host.cjs'
        $script:NodeArgs[1] | Should -Be '--relay-b64'
        $spec = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:NodeArgs[2])) | ConvertFrom-Json
        $spec[0] | Should -Be 'C:\fake\claude.exe'
        $spec[2] | Should -Be ''
        $LASTEXITCODE | Should -Be 7
        $script:CliArgs | Should -BeNullOrEmpty
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'runs the CLI untouched when the decision is direct, with exact args and exit code' {
        Mock Test-AiSilent { $true }
        _ai-relay-run -CommandName Capture-Cli -Arguments @('-p', 'a b', '')
        $script:NodeArgs | Should -BeNullOrEmpty
        $script:CliArgs.Count | Should -Be 3
        $script:CliArgs[1] | Should -Be 'a b'
        $script:CliArgs[2] | Should -Be ''
        $LASTEXITCODE | Should -Be 3
    }
    It 'forwards piped input on the direct path' {
        Mock Test-AiSilent { $true }
        'one', 'two' | _ai-relay-run -CommandName Capture-Cli -Arguments @('-p')
        $script:CliInput | Should -Be @('one', 'two')
    }
    It 'falls back to a direct run when the host or executable cannot be found' {
        Mock Test-AiSilent { $false }
        Mock _ai-relay-decision { [pscustomobject]@{ Relay = $true; Reason = 'interactive' } }
        Mock _ai-relay-host { $null }
        _ai-relay-run -CommandName Capture-Cli -Arguments @('x')
        $script:NodeArgs | Should -BeNullOrEmpty
        $script:CliArgs | Should -Be @('x')
    }
}

Describe 'Timestamp relay registration' {
    It 'installs nothing in a silent shell' {
        Mock Test-AiSilent { $true }
        $before = $ExecutionContext.InvokeCommand.PreCommandLookupAction
        Enable-AiTimestampRelay
        $ExecutionContext.InvokeCommand.PreCommandLookupAction | Should -Be $before
    }
    It 'installs only a lookup hook in an AI tab, wrapping no command, and removes it again' {
        Mock Test-AiSilent { $false }
        Mock Start-Process { throw 'Unexpected process launch' }
        $saved = @{ T = $env:AIAGENTS_TAB; O = $env:AIAGENTS_OWNER_PID }
        try {
            $env:AIAGENTS_TAB = '1'; $env:AIAGENTS_OWNER_PID = [string]$PID
            function Provider-Cmd { 'original' }
            $def = (Get-Command Provider-Cmd).Definition
            $before = $ExecutionContext.InvokeCommand.PreCommandLookupAction
            Enable-AiTimestampRelay
            try {
                $ExecutionContext.InvokeCommand.PreCommandLookupAction | Should -Not -BeNullOrEmpty
                (Get-Command Provider-Cmd).Definition | Should -Be $def
                Provider-Cmd | Should -Be 'original'
            } finally { Disable-AiTimestampRelay }
            $ExecutionContext.InvokeCommand.PreCommandLookupAction | Should -Be $before
            Should -Invoke Start-Process -Times 0 -Exactly
        } finally { $env:AIAGENTS_TAB = $saved.T; $env:AIAGENTS_OWNER_PID = $saved.O }
    }
}
