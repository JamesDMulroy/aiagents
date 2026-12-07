#requires -Version 7.0

Describe 'oc-run dispatch gaps' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\oc-run.ps1'
        $tokens = $null
        $errors = $null
        $script:ocRunAst = [System.Management.Automation.Language.Parser]::ParseFile(
            $path, [ref]$tokens, [ref]$errors)
        $script:ocRunText = [IO.File]::ReadAllText($path)
        $errors | Should -BeNullOrEmpty
    }

    It 'keeps the plain invocation default model and list success branch' {
        $script:ocRunText | Should -Match "\[string\]\`$Model = 'kimi'"
        $script:ocRunText | Should -Match '\$List\) \{ oc-models; exit 0 \}'
    }

    It 'reports the empty-input requirement and exits with code 2' {
        $script:ocRunText | Should -Match 'if \(-not \$Prompt\)'
        $script:ocRunText | Should -Match "oc-run: -Prompt or -PromptFile is required\."
        $script:ocRunText | Should -Match "required\.'.*exit 2"
    }

    It 'preserves the boundary exit status returned by the underlying run' {
        $script:ocRunText | Should -Match 'exit \$LASTEXITCODE'
    }

    It 'rejects a prompt before attempting a run with the documented gate message and code' {
        $script:ocRunText | Should -Match 'if \(\$Prompt -or \$PromptFile\)'
        $script:ocRunText | Should -Match 'headless runs now go through the piece gate:'
        $script:ocRunText | Should -Match 'One small piece per call\. See docs\\AI-ROUTING\.md\.'
        $script:ocRunText | Should -Match 'piece gate:'
        $script:ocRunText | Should -Match 'exit 2'
    }
}
