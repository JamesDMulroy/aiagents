#requires -Version 7.0

Describe 'doc-check' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\doc-check.ps1'
        $script:tempRoot = Join-Path (Join-Path $PSScriptRoot '..\.tmp') ('doc-check-gap-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tempRoot -Force | Out-Null
    }

    AfterAll {
        Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'accepts a document meeting the default requirements' {
        $path = Join-Path $script:tempRoot 'plain.md'
        $content = "## One`ncontent`n## Two`ncontent`n## Three`ncontent"
        $content += 'x' * (1501 - $content.Length)
        Set-Content -LiteralPath $path -Value $content -NoNewline

        $output = (& $scriptPath -Path $path | Out-String).Trim()

        $LASTEXITCODE | Should -Be 0
        $output | Should -Be 'doc ok: 1501 chars, 3 sections'
    }

    It 'rejects empty input with the parser error shown by the implementation' {
        $path = Join-Path $script:tempRoot 'empty.md'
        Set-Content -LiteralPath $path -Value '' -NoNewline

        { & $scriptPath -Path $path } | Should -Throw '*Value cannot be null*'
    }

    It 'accepts the exact minimum character and section boundary' {
        $path = Join-Path $script:tempRoot 'boundary.md'
        $content = "## One`n## Two`n## Three"
        $content += 'x' * (1500 - $content.Length)
        Set-Content -LiteralPath $path -Value $content -NoNewline

        $output = (& $scriptPath -Path $path | Out-String).Trim()

        $LASTEXITCODE | Should -Be 0
        $output | Should -Be 'doc ok: 1500 chars, 3 sections'
    }

    It 'reports a missing path with its documented exit code' {
        $path = Join-Path $script:tempRoot 'does-not-exist.md'

        $output = (& $scriptPath -Path $path | Out-String).Trim()

        $LASTEXITCODE | Should -Be 2
        $output | Should -Be 'doc missing'
    }
}
