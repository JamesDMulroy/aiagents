#requires -Version 7.0

Describe 'aipwsh parameter and launch guard behaviour' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\aipwsh.ps1'
    }

    It 'rejects a plain invocation before starting the AI shell' {
        { & $scriptPath } | Should -Throw 'AI PowerShell must be opened from an interactive Windows Terminal tab.'
    }

    It 'rejects an empty Launch value before starting the AI shell' {
        { & $scriptPath -Launch '' } | Should -Throw 'AI PowerShell must be opened from an interactive Windows Terminal tab.'
    }

    It 'accepts the PanelSize boundary value of zero during parameter binding' {
        { & $scriptPath -PanelSize 0 } | Should -Throw 'AI PowerShell must be opened from an interactive Windows Terminal tab.'
    }

    It 'reports a conversion error for a non-numeric PanelSize' {
        { & $scriptPath -PanelSize 'not-a-number' } | Should -Throw '*Cannot convert value*'
    }
}
