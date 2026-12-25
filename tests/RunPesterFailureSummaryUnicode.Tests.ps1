BeforeAll {
    $source = Join-Path $PSScriptRoot '../bin/run-pester.ps1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw 'Fixture source could not be parsed' }
    $script:pure = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq 'Get-FailureReason'
    }, $true)
    if (-not $script:pure) { throw 'Expected function not found' }
}

Describe 'Unicode failure reason text only' {
    It 'retains valid UTF-16 when a pair crosses the existing limit' {
        . ([scriptblock]::Create($script:pure.Extent.Text))
        $text = ('x' * 299) + [char]::ConvertFromUtf32(0x1F642) + 'tail'
        $item = [pscustomobject]@{ ErrorRecord=@([pscustomobject]@{
            Exception=[pscustomobject]@{Message=$text}
        }) }
        $snippet = Get-FailureReason $item
        $snippet | Should -BeExactly ('  why: ' + ('x' * 299))
        $strict = [Text.UTF8Encoding]::new($false, $true)
        { $null = $strict.GetBytes($snippet) } | Should -Not -Throw
    }
}
