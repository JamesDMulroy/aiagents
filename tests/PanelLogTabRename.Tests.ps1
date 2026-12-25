BeforeAll {
    $source = Join-Path $PSScriptRoot '../src/tab.ps1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw 'Fixture source could not be parsed' }
    $script:pure = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq '_ai-panel-shape'
    }, $true)
    if (-not $script:pure) { throw 'Expected function not found' }
}

Describe 'Tab name in pure frame signature' {
    It 'distinguishes a renamed tab but does not report identical frames as changed' {
        . ([scriptblock]::Create($script:pure.Extent.Text))
        $a = [pscustomobject]@{Pid=1; TabPid=10; TabName='original'; Brand='fixture'}
        $original = _ai-panel-shape -Agents @($a) -Sessions @()
        (_ai-panel-shape -Agents @($a) -Sessions @()) | Should -BeExactly $original
        $a.TabName = 'renamed'
        (_ai-panel-shape -Agents @($a) -Sessions @()) | Should -Not -BeExactly $original
    }
}
