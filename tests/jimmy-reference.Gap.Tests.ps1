#requires -Version 7.0
Describe 'jimmy reference text selection' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\jimmy-reference.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $functionNode = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-JimmyReference' }, $true)
        if (-not $functionNode) { throw 'Get-JimmyReference was not found in bin/jimmy-reference.ps1.' }
        . ([scriptblock]::Create($functionNode.Extent.Text))
        $script:referenceRoot = Join-Path ([IO.Path]::GetTempPath()) ('jimmy-reference-' + [guid]::NewGuid().ToString('N'))
        [IO.Directory]::CreateDirectory((Join-Path $script:referenceRoot 'docs')) | Out-Null
        [IO.File]::WriteAllText((Join-Path $script:referenceRoot 'docs\sample.txt'), 'synthetic reference')
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:referenceRoot) {
            Remove-Item -LiteralPath $script:referenceRoot -Recurse -Force
        }
    }

    It 'returns the contents of a named reference file' {
        $referenceText = Get-JimmyReference -Dir $script:referenceRoot -Brief 'Read docs/sample.txt first.'
        $referenceText | Should -Be ("Contents of docs/sample.txt (reference only; do not return it):`nsynthetic reference")
    }

    It 'returns an empty string when the brief names no reference file' {
        Get-JimmyReference -Dir $script:referenceRoot -Brief 'Use synthetic values only.' | Should -Be ''
    }

    It 'throws the size-limit message when reference text exceeds the maximum' {
        { Get-JimmyReference -Dir $script:referenceRoot -Brief 'Read docs/sample.txt.' -MaxChars 1 } |
            Should -Throw 'the brief names docs/sample.txt and the reference text is 19 chars; jimmy cannot open files and takes at most 1.'
    }
}
