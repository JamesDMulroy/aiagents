Describe 'doc-check' {
    BeforeAll {
        $script:repoRoot = Split-Path -Parent $PSScriptRoot
        $script:checker = Join-Path $script:repoRoot 'bin/doc-check.ps1'
        $script:scratch = Join-Path $script:repoRoot '.tmp/doc-check-tests'
        New-Item -ItemType Directory -Path $script:scratch -Force | Out-Null
    }

    It 'passes a 2000 character file with three sections' {
        $path = Join-Path $script:scratch 'large-three.md'
        Set-Content -LiteralPath $path -Value ("## One`n## Two`n## Three`n" + ('x' * 1980)) -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 0
        $output | Should -Match '^doc ok: \d+ chars, 3 sections$'
    }

    It 'fails a large file with only two sections' {
        $path = Join-Path $script:scratch 'large-two.md'
        Set-Content -LiteralPath $path -Value ("## One`n## Two`n" + ('x' * 1985)) -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 1
        @($output)[0] | Should -Match '^doc too thin: \d+ chars, 2 sections\. It needs at least 1500 characters and at least 3 heading lines that start with ''## '' \(two hashes and a space; ''#'' and ''###'' do not count\)\. Describe the code in sentences; do not paste it\.$'
        @($output)[1] | Should -Match '^shortest sections: One \(\d+ chars\), Two \(\d+ chars\)$'
    }

    It 'fails a short file' {
        $path = Join-Path $script:scratch 'short.md'
        Set-Content -LiteralPath $path -Value ('x' * 100) -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 1
        @($output)[0] | Should -Match '^doc too thin: 100 chars, 0 sections\. It needs at least 1500 characters and at least 3 heading lines that start with ''## '' \(two hashes and a space; ''#'' and ''###'' do not count\)\. Describe the code in sentences; do not paste it\.$'
        @($output)[1] | Should -Be 'add at least 1700 more characters'
    }

    It 'reports a missing file' {
        $path = Join-Path $script:scratch 'missing.md'

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 2
        $output | Should -Be 'doc missing'
    }

    It 'uses custom minimums' {
        $path = Join-Path $script:scratch 'custom.md'
        Set-Content -LiteralPath $path -Value ("## One`n" + ('x' * 50)) -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path -MinChars 50 -MinSections 1 2>&1

        $LASTEXITCODE | Should -Be 0
        $output | Should -Match '^doc ok: \d+ chars, 1 sections$'
    }
}
