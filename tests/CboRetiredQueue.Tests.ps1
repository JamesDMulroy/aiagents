BeforeAll {
    $queuePath = Join-Path $PSScriptRoot '..\bin\queue.ps1'
    $queueText = [System.IO.File]::ReadAllText($queuePath)
}

Describe 'retired cbo queue routing' {
    It 'does not mention cbo' {
        $queueText | Should -Not -Match '\bcbo\b'
    }

    It 'keeps all active worker lists' {
        ([regex]::Matches($queueText, "@\('cj','cf','oc'\)")).Count | Should -Be 2
    }

    It 'still parses' {
        $parseTokens = $null
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            $queuePath,
            [ref]$parseTokens,
            [ref]$parseErrors
        ) | Out-Null
        $parseErrors.Count | Should -Be 0
    }
}
