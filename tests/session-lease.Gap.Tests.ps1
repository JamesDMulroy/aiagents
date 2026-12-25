#requires -Version 7.0
Describe 'session lease gap coverage' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\session-lease.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        foreach ($name in 'Enter-SessionLease', 'Exit-SessionLease') {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (-not $fn) { throw "$name was not found in bin/session-lease.ps1." }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
    }

    It 'acquires and releases a lease for a plain account and session' {
        $lease = Enter-SessionLease -Account 'example-user' -SessionId 'worker-plain-20261205'
        try {
            $lease | Should -BeOfType ([System.Threading.Mutex])
        }
        finally {
            Exit-SessionLease -Lease $lease
        }
    }

    It 'rejects an empty account' {
        { Enter-SessionLease -Account '' -SessionId 'worker-empty-20261205' } |
            Should -Throw "*Cannot validate argument on parameter 'Account'.*"
    }

    It 'accepts a control character other than NUL at the input boundary' {
        $lease = Enter-SessionLease -Account "example-user`u{1}" -SessionId 'worker-boundary-20261205'
        try {
            $lease | Should -BeOfType ([System.Threading.Mutex])
        }
        finally {
            Exit-SessionLease -Lease $lease
        }
    }

    It 'rejects an account containing NUL with the documented message' {
        { Enter-SessionLease -Account "example-user$([char]0)" -SessionId 'worker-bad-20261205' } |
            Should -Throw '*Account must not contain NUL.*'
    }
}
