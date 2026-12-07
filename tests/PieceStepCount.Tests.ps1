#requires -Version 7.0
Describe 'piece step counting' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-PieceStepCounts' }, $true)
        if (-not $fn) { throw 'Test-PieceStepCounts was not found in bin/piece.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
        $script:pattern = '(^|[\\/])\.tmp[\\/]worker_[^\\/]*\.json$'
    }

    It 'counts command executions' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'command_execution' }) $pattern | Should -BeTrue
    }

    It 'counts MCP tool calls and web searches' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'mcp_tool_call' }) $pattern | Should -BeTrue
        Test-PieceStepCounts ([pscustomobject]@{ type = 'web_search' }) $pattern | Should -BeTrue
    }

    It 'does not count agent messages' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'agent_message' }) $pattern | Should -BeFalse
    }

    It 'counts source file changes' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = 'addons/example/tests/test_a.py' }) }) $pattern | Should -BeTrue
    }

    It 'does not count a worker command file with forward slashes' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/worker_check.json' }) }) $pattern | Should -BeFalse
    }

    It 'does not count a worker command file with backslashes and a full path' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = 'C:\path\to\project\.tmp\worker_check.json' }) }) $pattern | Should -BeFalse
    }

    It 'counts a worker-looking file under a folder that only ends in .tmp' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = 'my.tmp/worker_check.json' }) }) $pattern | Should -BeTrue
    }

    It 'counts a file change touching a command file and a source file' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/worker_check.json' }, [pscustomobject]@{ path = 'bin/piece.ps1' }) }) $pattern | Should -BeTrue
    }

    It 'counts a file change with no changes list' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change' }) $pattern | Should -BeTrue
    }

    It 'counts every file change when the pattern is empty' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/worker_check.json' }) }) '' | Should -BeTrue
    }

    It 'counts every file change when the pattern is invalid' {
        { Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/worker_check.json' }) }) '[' } | Should -Not -Throw
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/worker_check.json' }) }) '[' | Should -BeTrue
    }

    It 'counts a non-worker JSON file' {
        Test-PieceStepCounts ([pscustomobject]@{ type = 'file_change'; changes = @([pscustomobject]@{ path = '.tmp/other.json' }) }) $pattern | Should -BeTrue
    }
}
