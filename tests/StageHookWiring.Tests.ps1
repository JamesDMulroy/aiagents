Describe 'queue.ps1' {
    BeforeAll {
        $binFolder = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin'
    }

    It 'calls the production stage hook inside a safely handled try block' {
        $text = Get-Content -LiteralPath (Join-Path $binFolder 'queue.ps1') -Raw

        $text | Should -Match 'stage-hook\.ps1'
        $text | Should -Match '\bproduction\b'
        $text | Should -Match '(?is)try\s*\{[^{}]*stage-hook\.ps1[^{}]*\}\s*catch\s*\{\s*(?:#.*|Write-(?:Host|Verbose|Warning|Error)[^\r\n]*\s*)*\}'
    }
}

Describe 'qc-tick.ps1' {
    BeforeAll {
        $binFolder = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin'
    }

    It 'calls the qc stage hook and handles qc rejection' {
        $text = Get-Content -LiteralPath (Join-Path $binFolder 'qc-tick.ps1') -Raw

        $text | Should -Match 'stage-hook\.ps1'
        $text | Should -Match '\bqc\b'
        $text | Should -Match '\bqc-reject\b'
    }
}

Describe 'close-tick.ps1' {
    BeforeAll {
        $binFolder = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin'
    }

    It 'calls the pushed and verified stage hooks' {
        $text = Get-Content -LiteralPath (Join-Path $binFolder 'close-tick.ps1') -Raw

        $text | Should -Match 'stage-hook\.ps1'
        $text | Should -Match '(?is)stage-hook\.ps1[^\r\n]*\bpushed\b'
        $text | Should -Match '(?is)stage-hook\.ps1[^\r\n]*\bverified\b'
    }
}

Describe 'stage-hook.ps1' {
    BeforeAll {
        $binFolder = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin'
    }

    It 'exists in the bin folder' {
        $hookPath = Join-Path $binFolder 'stage-hook.ps1'
        $hookPath | Should -Exist
    }
}
