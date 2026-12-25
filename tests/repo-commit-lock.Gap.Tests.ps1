#requires -Version 7.0
# Releasing a lock disposes it, tolerates an empty handle, and reports invalid handles.
Describe 'repository lock release' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\repo-commit-lock.ps1'
        $tokens = $null; $parseErrors = $null
        $syntaxTree = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
        $functionDefinition = $syntaxTree.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Exit-RepoLock' }, $true)
        if (-not $functionDefinition) { throw 'Exit-RepoLock was not found in bin/repo-commit-lock.ps1.' }
        . ([scriptblock]::Create($functionDefinition.Extent.Text))
    }
    It 'disposes a supplied lock handle' {
        $lockHandle = [IO.MemoryStream]::new()
        try {
            $lockHandle.CanRead | Should -BeTrue
            Exit-RepoLock $lockHandle
            $lockHandle.CanRead | Should -BeFalse
        } finally {
            $lockHandle.Dispose()
        }
    }
    It 'accepts an empty handle without returning a value' {
        $releaseOutput = @(Exit-RepoLock $null)
        $releaseOutput.Count | Should -Be 0
    }
    It 'reports a missing Dispose method for an invalid handle' {
        { Exit-RepoLock 'invalid-lock-handle' } | Should -Throw "*does not contain a method named 'Dispose'*"
    }
}
