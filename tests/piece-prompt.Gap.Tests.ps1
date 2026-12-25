#requires -Version 7.0

Describe 'New-PiecePrompt gap coverage' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece-prompt.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $path,
            [ref]$tokens,
            [ref]$errors
        )
        $fn = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                $node.Name -eq 'New-PiecePrompt'
        }, $true)
        if (-not $fn) { throw 'New-PiecePrompt was not found in bin/piece-prompt.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
    }

    It 'renders a plain piece prompt with its values' {
        $result = New-PiecePrompt -Dir 'C:\work' -Files 'src\one.ps1' -Check 'pwsh -File check.ps1' `
            -ExecutionProse 'Run the check.' -Brief 'Make the small change.'

        $result | Should -Match 'THIS PIECE:'
        $result | Should -Match 'Work folder: C:\\work'
        $result | Should -Match '  - src\\one\.ps1'
        $result | Should -Match 'Check: pwsh -File check\.ps1'
        $result | Should -Match 'Run the check\.'
        $result | Should -Match 'Make the small change\.'
    }

    It 'uses the no-check fallback for empty input' {
        $result = New-PiecePrompt -Dir '' -Files @() -Check '' -ExecutionProse '' -Brief ''

        $result | Should -Match 'Check: none \(prose piece: write it and stop\)\.'
        $result | Should -Not -Match '  - '
    }

    It 'keeps all three file entries at the file-list boundary' {
        $result = New-PiecePrompt -Dir 'D:\repo' -Files @('a.ps1', 'b.ps1', 'c.ps1') -Check 'check' `
            -ExecutionProse 'prose' -Brief 'brief'

        $result | Should -Match '(?m)^  - a\.ps1$'
        $result | Should -Match '(?m)^  - b\.ps1$'
        $result | Should -Match '(?m)^  - c\.ps1$'
    }

    It 'reports a missing argument with a parameter error message' {
        $errorText = try {
            New-PiecePrompt -Dir
        }
        catch {
            $_ | Out-String
        }

        $errorText | Should -BeLike "*Missing an argument for parameter*Dir*"
    }
}
