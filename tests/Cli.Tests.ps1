BeforeAll { $src = Get-Content (Join-Path $PSScriptRoot '..\src\cli.ps1') -Raw }

Describe 'CLI flags' {
    It 'timer accepts opencode flags' {
        $timerCase = [regex]::Match($src, '(?is)["\x27]?timer["\x27]?\s*\{(?<case>.*?)(?=["\x27]?cron["\x27]?\s*\{)').Groups['case'].Value
        $timerCase | Should -Match '(?i)opencode'
        $timerCase | Should -Match '(?i)opencodemodel'
    }

    It 'cron accepts opencode flags' {
        $cronCase = [regex]::Match($src, '(?is)["\x27]?cron["\x27]?\s*\{(?<case>.*?)(?=\}\s*\}|\z)').Groups['case'].Value
        $cronCase | Should -Match '(?i)opencode'
        $cronCase | Should -Match '(?i)opencodemodel'
    }
}
