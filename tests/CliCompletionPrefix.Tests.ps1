BeforeAll {
    $source = Join-Path $PSScriptRoot '../src/cli.ps1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw 'Fixture source could not be parsed' }
    $script:pure = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq '_ai-complete'
    }, $true)
    if (-not $script:pure) { throw 'Expected function not found' }
}

Describe 'Literal CLI prefix completion' {
    It 'treats brackets, asterisks and Unicode literally while preserving values and tips' {
        . ([scriptblock]::Create($script:pure.Extent.Text))
        $options = @('a[section', 'a*literal', 'alpha', 'Ångström')
        (_ai-complete -Values $options -Word 'A[').CompletionText | Should -BeExactly 'a[section'
        $literal = @(_ai-complete -Values $options -Word 'A*' -Tips @{'a*literal'='literal help'})
        $literal.Count | Should -Be 1
        $literal[0].CompletionText | Should -BeExactly 'a*literal'
        $literal[0].ToolTip | Should -BeExactly 'literal help'
        (_ai-complete -Values $options -Word 'ång').CompletionText | Should -BeExactly 'Ångström'
    }
}
