Describe 'doc-check thin hints' {
    BeforeAll {
        $script:repoRoot = Split-Path -Parent $PSScriptRoot
        $script:checker = Join-Path $script:repoRoot 'bin/doc-check.ps1'
    }

    It 'reports the character shortfall and the two shortest section bodies' {
        $path = Join-Path $TestDrive 'thin-three.md'
        $page = "## Long`n`n## Medium`n" + ('m' * 200) + "`n## Short`n" + ('s' * 100)
        $page = $page.Replace("## Long`n", ("## Long`n" + ('l' * (1000 - $page.Length))))
        $page.Length | Should -Be 1000
        Set-Content -LiteralPath $path -Value $page -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 1
        $output[0] | Should -Match '^doc too thin: 1000 chars, 3 sections\.'
        $output | Should -Contain 'add at least 800 more characters'
        $output | Should -Contain 'shortest sections: Short (100 chars), Medium (201 chars)'
    }

    It 'does not suggest additions for a passing page' {
        $path = Join-Path $TestDrive 'large-three.md'
        Set-Content -LiteralPath $path -Value ("## One`n## Two`n## Three`n" + ('x' * 1980)) -NoNewline

        $output = & pwsh -NoProfile -File $script:checker -Path $path 2>&1

        $LASTEXITCODE | Should -Be 0
        $output | Should -Match '^doc ok: \d+ chars, 3 sections$'
        ($output -join "`n") | Should -Not -Match 'add at least|shortest sections'
    }
}
