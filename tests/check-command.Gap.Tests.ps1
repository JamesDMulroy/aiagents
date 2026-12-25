#requires -Version 7.0

Describe 'Assert-CheckCommandSafe gaps' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\check-command.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Assert-CheckCommandSafe' }, $true)
        if (-not $fn) { throw 'Assert-CheckCommandSafe was not found in bin/check-command.ps1.' }
        . ([scriptblock]::Create($fn.Extent.Text))
    }

    It 'accepts a plain interpreter command' {
        { Assert-CheckCommandSafe 'pwsh -File script.ps1' } | Should -Not -Throw
    }

    It 'accepts empty input' {
        { Assert-CheckCommandSafe '' } | Should -Not -Throw
    }

    It 'accepts the boundary window-safe wscript form with //B' {
        { Assert-CheckCommandSafe 'wscript.exe //B worker.vbs' } | Should -Not -Throw
    }

    It 'rejects a script path with the implementation message' {
        { Assert-CheckCommandSafe 'worker.ps1' } | Should -Throw "Refusing to launch 'worker.ps1' by path. Use an explicit interpreter (for example, pwsh -File, python, or node) or a read command for data files."
    }
}
