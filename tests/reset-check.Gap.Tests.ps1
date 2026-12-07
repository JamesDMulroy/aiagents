#requires -Version 7.0
Describe 'reset check' {
    BeforeAll {
        $script:resetCheckPath = Join-Path (Get-Location) 'bin\reset-check.ps1'
        # A CRLF checkout hides the param line from the (?m)^...$ replace below; read as LF.
        $script:resetCheckText = [IO.File]::ReadAllText($script:resetCheckPath) -replace "`r`n", "`n"
    }

    It 'allows a provider whose weekly reset is beyond the minimum' {
        Remove-Alias aiagents -Force -ErrorAction SilentlyContinue
        Remove-Item Alias:\aiagents -Force -ErrorAction SilentlyContinue
        function Import-Module { }
        function aiagents {
            [pscustomobject]@{ Provider = 'claude sf'; What = 'weekly'; Left = '2d' } |
                ConvertTo-Json -Compress
        }
        $testScript = [regex]::Replace($script:resetCheckText, '(?m)^(param\(.*\))$', { param($match) "$($match.Value)`n`$PSScriptRoot = (Join-Path (Get-Location) 'bin')" }) -replace '\bexit 0\b', 'return' -replace '\bexit 1\b', "throw 'reset-check failed'"

        (& ([scriptblock]::Create($testScript)) -To cc | Out-String) |
            Should -Match 'reset-check: cc resets in at least 48 h'
    }

    It 'rejects an empty account value' {
        $testScript = [scriptblock]::Create($script:resetCheckText)

        { & $testScript -To '' } | Should -Throw
    }

    It 'allows cj at the exact sixty-hour boundary' {
        Remove-Alias aiagents -Force -ErrorAction SilentlyContinue
        Remove-Item Alias:\aiagents -Force -ErrorAction SilentlyContinue
        function Import-Module { }
        function aiagents {
            [pscustomobject]@{ Provider = 'codex cj'; What = 'weekly'; Left = '60h' } |
                ConvertTo-Json -Compress
        }
        $testScript = [regex]::Replace($script:resetCheckText, '(?m)^(param\(.*\))$', { param($match) "$($match.Value)`n`$PSScriptRoot = (Join-Path (Get-Location) 'bin')" }) -replace '\bexit 0\b', 'return' -replace '\bexit 1\b', "throw 'reset-check failed'"

        (& ([scriptblock]::Create($testScript)) -To cj | Out-String) |
            Should -Match 'reset-check: cj resets in at least 60 h'
    }

    It 'rejects an account outside the allowed set with a validation message' {
        $testScript = [scriptblock]::Create($script:resetCheckText)

        { & $testScript -To zz } | Should -Throw '*cc*cf*cj*oc*'
    }
}
