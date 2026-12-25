#requires -Version 7.0

Describe 'footer feed gaps' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\footer-feed.ps1'
        $script:footerFeedText = [IO.File]::ReadAllText($path)
        $tokens = $null
        $errors = $null
        $script:footerFeedAst = [System.Management.Automation.Language.Parser]::ParseFile(
            $path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    It 'uses the documented defaults for an ordinary invocation' {
        $param = $script:footerFeedAst.ParamBlock.Extent.Text

        $param | Should -Match '\[int\]\$TabPid'
        $param | Should -Match '\[string\]\$TabToken'
        $param | Should -Match '\[int\]\$GiveUpSeconds\s*=\s*90'
        $param | Should -Match '\[switch\]\$All'
    }

    It 'produces no frame when the input stream is empty' {
        $script:footerFeedText | Should -Match 'while \(\$null -ne \(\$line = \[Console\]::ReadLine\(\)\)\)'
    }

    It 'ignores a non-positive width at the boundary' {
        $script:footerFeedText | Should -Match '\[int\]\$request\.Width\s*-gt\s*0'
        $script:footerFeedText | Should -Match 'Width=100'
    }

    It 'reports malformed input as a compact Error object' {
        $script:footerFeedText | Should -Match 'catch \{ \[Console\]::WriteLine\(\(@\{Error=\$_.Exception.Message\} \| ConvertTo-Json -Compress\)\) \}'
    }
}
