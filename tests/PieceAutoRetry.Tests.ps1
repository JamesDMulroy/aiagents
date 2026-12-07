#requires -Version 7.0
# A failed check gets one continuation in the same worker session, with the check output in the message.
Describe 'piece auto retry on a failed check' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        foreach ($name in 'Test-ShouldAutoRetry', 'Get-AutoRetryMessage') {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (-not $fn) { throw "$name was not found in bin/piece.ps1." }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        $script:pieceText = [IO.File]::ReadAllText($path)
    }
    It 'retries a failed check for cj and cf with a session' {
        Test-ShouldAutoRetry cj fail session-1 | Should -BeTrue
        Test-ShouldAutoRetry cf fail session-1 | Should -BeTrue
    }
    It 'still retries no-change' {
        Test-ShouldAutoRetry cj no-change session-1 | Should -BeTrue
    }
    It 'does not retry a failed check without a session, for other workers, or when disabled' {
        Test-ShouldAutoRetry cj fail '' | Should -BeFalse
        Test-ShouldAutoRetry oc fail session-1 | Should -BeFalse
        Test-ShouldAutoRetry jimmy fail session-1 | Should -BeFalse
        Test-ShouldAutoRetry cj fail session-1 -NoAutoRetry | Should -BeFalse
    }
    It 'does not retry a failed check when the run hit a cap or edited outside its files' {
        Test-ShouldAutoRetry cj fail session-1 -Stop 'step cap (30)' | Should -BeFalse
        Test-ShouldAutoRetry cj fail session-1 -Outside | Should -BeFalse
    }
    It 'does not retry pass, stopped, error or check-timeout' {
        foreach ($r in 'pass', 'done', 'stopped', 'error', 'check-timeout', 'ok-over-cap') {
            Test-ShouldAutoRetry cj $r session-1 | Should -BeFalse
        }
    }
    It 'keeps the no-change message' {
        $m = Get-AutoRetryMessage -Result 'no-change' -Files 'a.ps1', 'b.ps1' -Check 'x' -CheckOut ''
        $m | Should -Match "didn't land"
        $m | Should -Match 'a\.ps1, b\.ps1'
    }
    It 'puts the command, the output tail and the files in the failed-check message' {
        $out = (1..40 | ForEach-Object { "line $_" }) -join "`n"
        $m = Get-AutoRetryMessage -Result 'fail' -Files 'tests/A.Tests.ps1' -Check 'pwsh -File run.ps1' -CheckOut $out
        $m | Should -Match 'The check failed'
        $m | Should -Match 'pwsh -File run\.ps1'
        $m | Should -Match 'line 40'
        $m | Should -Not -Match 'line 25\b'
        $m | Should -Match 'tests/A\.Tests\.ps1'
    }
    It 'bounds the failed-check message and says so when there was no output' {
        $m = Get-AutoRetryMessage -Result 'fail' -Files 'a.ps1' -Check 'c' -CheckOut ('x' * 20000)
        $m.Length | Should -BeLessThan 3200
        (Get-AutoRetryMessage -Result 'fail' -Files 'a.ps1' -Check 'c' -CheckOut '') | Should -Match 'no output captured'
    }
    It 'keeps the retry message under the brief cap for a very long check' {
        $message = Get-AutoRetryMessage -Result fail -Files @('VERDICT.txt') -Check ('x' * 6500) -CheckOut ('y' * 3000)
        $message.Length | Should -BeLessThan 4000
        $message | Should -Match '\(cut\)'
    }
    It 'makes the retry a single continuation' {
        $script:pieceText | Should -Match "retryArgs\['NoAutoRetry'\] = \`$true"
        $script:pieceText | Should -Match 'Get-AutoRetryMessage -Result \$result'
    }
}
