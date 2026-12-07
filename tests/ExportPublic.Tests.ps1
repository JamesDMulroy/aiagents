BeforeAll {
    $scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/export-public.ps1'
}

Describe 'export-public' {
    BeforeEach {
        $repo = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $out = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $repo
        $config = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":["example-private-name"]}' -NoNewline
    }

    It 'exports every kept file from a clean repo' {
        Set-Content (Join-Path $repo 'one.txt') 'public one'
        Set-Content (Join-Path $repo 'two.txt') 'public two'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $out 'one.txt') | Should -BeTrue
        Test-Path (Join-Path $out 'two.txt') | Should -BeTrue
        ($result -join "`n") | Should -Match 'export-public: 2 files, 0 excluded, 0 with private names'
    }

    It 'writes a clean report' {
        Set-Content (Join-Path $repo 'one.txt') 'public one'
        Set-Content (Join-Path $repo 'two.txt') 'public two'
        $report = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) 'reports' 'result.json'
        & git -C $repo init -q
        & git -C $repo add -A
        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -Report $report 2>&1

        $LASTEXITCODE | Should -Be 0
        $summary = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
        $summary.clean | Should -BeTrue
        $summary.files | Should -Be 2
    }

    It 'flags private names in files' {
        Set-Content (Join-Path $repo 'example-private-name.txt') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE .*\(file name\)'
    }

    It 'flags private names in folders' {
        $folder = Join-Path $repo 'example-private-name'
        $null = New-Item -ItemType Directory -Path $folder
        Set-Content (Join-Path $folder 'clean.txt') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE .*\(file name\)'
    }

    It 'allows clean file and folder names' {
        $folder = Join-Path $repo 'public-folder'
        $null = New-Item -ItemType Directory -Path $folder
        Set-Content (Join-Path $folder 'clean.txt') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 0
    }

    It 'rejects a missing config' {
        Remove-Item -LiteralPath $config

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 2
        ($result -join "`n") | Should -Match 'config not found'
    }

    It 'rejects invalid JSON config' {
        Set-Content -LiteralPath $config -Value '{ not json' -NoNewline

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 2
        ($result -join "`n") | Should -Match 'not valid JSON'
    }

    It 'uses built-in patterns from a valid config' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'C:\Work\x'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Not -Be 0
        ($result -join "`n") | Should -Match 'PRIVATE'
    }

    It 'does not copy excluded globs and counts them' {
        Set-Content (Join-Path $repo 'keep.txt') 'public'
        Set-Content (Join-Path $repo 'secret.tmp') 'private'
        Set-Content -LiteralPath $config -Value '{"exclude":["*.tmp"],"privatePatterns":[]}' -NoNewline
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $out 'keep.txt') | Should -BeTrue
        Test-Path (Join-Path $out 'secret.tmp') | Should -BeFalse
        ($result -join "`n") | Should -Match 'export-public: 1 files, 1 excluded, 0 with private names'
    }

    It 'reports private pattern hits without printing matching lines' {
        $line = 'owner example-private-name confidential'
        Set-Content (Join-Path $repo 'names.txt') $line
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1
        $output = $result -join "`n"

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'PRIVATE names.txt 1 example-private-name'
        $output | Should -Not -Match ([regex]::Escape($line))
    }

    It 'writes a report for private reference hits' {
        Set-Content (Join-Path $repo 'names.txt') 'owner example-private-name confidential'
        $report = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) 'reports' 'result.json'
        & git -C $repo init -q
        & git -C $repo add -A
        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -Report $report 2>&1

        $LASTEXITCODE | Should -Be 1
        $summary = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
        $summary.clean | Should -BeFalse
        $summary.hitFiles | Should -Be 1
    }

    It 'flags internal paths by default' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') ('C:\' + 'Work\Summit' + 'Flux\x')
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE README.md'
    }

    It 'flags internal paths in UTF-16 files' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        [IO.File]::WriteAllText((Join-Path $repo 'README.md'), 'see C:\Work\x', [Text.Encoding]::Unicode)
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Not -Be 0
        ($result -join "`n") | Should -Match 'PRIVATE'
    }

    It 'flags configured private patterns in UTF-16 little endian files' {
        [IO.File]::WriteAllText((Join-Path $repo 'names.txt'), 'contains example-private-name', [Text.Encoding]::Unicode)
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE names.txt .*example-private-name'
    }

    It 'flags configured private patterns in UTF-16 big endian files' {
        [IO.File]::WriteAllText((Join-Path $repo 'names.txt'), 'contains example-private-name', [Text.Encoding]::BigEndianUnicode)
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
    }

    It 'allows clean UTF-16 files' {
        [IO.File]::WriteAllText((Join-Path $repo 'clean.txt'), 'public content', [Text.Encoding]::Unicode)
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 0
    }

    It 'flags canon and key-folder references' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'notes.md') @('.keys', 'canon')
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
    }

    It 'NoDefaults skips default patterns' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') ('C:\' + 'Work\Summit' + 'Flux\x')
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly -NoDefaults 2>&1

        $LASTEXITCODE | Should -Be 0
    }

    It 'config can disable built-in patterns' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":["zzsecret"],"useBuiltInPatterns":false}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'C:\Users\someone\x'
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 0
    }

    It 'config keeps built-in patterns when the setting is missing' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":["zzsecret"]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'C:\Users\someone\x'
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
    }

    It 'config still checks custom patterns when built-ins are disabled' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":["zzsecret"],"useBuiltInPatterns":false}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'zzsecret'
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
    }

    It 'refuses disabled built-ins with no private patterns' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[],"useBuiltInPatterns":false}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -NoDefaults 2>&1

        $LASTEXITCODE | Should -Be 2
        ($result -join "`n") | Should -Match 'no private patterns'
    }

    It 'refuses NoDefaults with no private patterns when the setting is missing' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -NoDefaults 2>&1

        $LASTEXITCODE | Should -Be 2
        ($result -join "`n") | Should -Match 'no private patterns'
    }

    It 'uses built-in patterns when custom patterns are empty' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'README.md') 'C:\Work\x'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Not -Be 2
        ($result -join "`n") | Should -Match 'PRIVATE'
    }

    It 'check-only scans the repo and writes nothing to Out' {
        Set-Content (Join-Path $repo 'one.txt') 'public'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 0
        Test-Path $out | Should -BeFalse
        ($result -join "`n") | Should -Match 'export-public: 1 files, 0 excluded, 0 with private names'
    }

    It 'refuses a non-empty Out directory with exit code 2' {
        Set-Content (Join-Path $repo 'one.txt') 'public'
        & git -C $repo init -q
        & git -C $repo add -A
        $null = New-Item -ItemType Directory -Path $out
        Set-Content (Join-Path $out 'existing.txt') 'keep'

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 2
    }

    It 'passes a reviewed built-in hit with the exact count' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'sample.txt') ('C:\' + 'Work\Demo')
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'tools')
        Set-Content (Join-Path $repo 'tools/public-export.reviewed.json') '[{"path":"sample.txt","rule":"work-folder","count":1}]'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 0
        ($result -join "`n") | Should -Match 'REVIEWED sample.txt 1 work-folder'
        ($result -join "`n") | Should -Match '0 with private names, 1 reviewed'
    }

    It 'stops when a reviewed file gains another hit' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'sample.txt') (('C:\' + 'Work\Demo'), ('C:\' + 'Work\Other'))
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'tools')
        Set-Content (Join-Path $repo 'tools/public-export.reviewed.json') '[{"path":"sample.txt","rule":"work-folder","count":1}]'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE sample.txt 2'
    }

    It 'still checks the other rules in a reviewed file' {
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content (Join-Path $repo 'sample.txt') (('C:\' + 'Work\Demo'), ('C:\' + 'Users\someone'))
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'tools')
        Set-Content (Join-Path $repo 'tools/public-export.reviewed.json') '[{"path":"sample.txt","rule":"work-folder","count":1}]'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE sample.txt 1'
    }

    It 'never passes a configured private name through the reviewed list' {
        Set-Content (Join-Path $repo 'sample.txt') 'owner example-private-name'
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'tools')
        Set-Content (Join-Path $repo 'tools/public-export.reviewed.json') '[{"path":"sample.txt","rule":"example-private-name","count":1}]'
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 1
        ($result -join "`n") | Should -Match 'PRIVATE sample.txt 1'
    }

    It 'refuses a reviewed list that is not valid JSON' {
        Set-Content (Join-Path $repo 'sample.txt') 'public'
        $null = New-Item -ItemType Directory -Path (Join-Path $repo 'tools')
        Set-Content (Join-Path $repo 'tools/public-export.reviewed.json') '[{'
        & git -C $repo init -q
        & git -C $repo add -A

        $null = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config -CheckOnly 2>&1

        $LASTEXITCODE | Should -Be 2
    }

    It 'copies binary files and skips private-pattern scanning' {
        $bytes = [byte[]](0, 101, 120, 97, 109, 112, 108, 101, 45, 112, 114, 105, 118, 97, 116, 101, 45, 110, 97, 109, 101)
        [IO.File]::WriteAllBytes((Join-Path $repo 'binary.bin'), $bytes)
        & git -C $repo init -q
        & git -C $repo add -A

        $result = & pwsh -NoProfile -File $scriptPath -Repo $repo -Out $out -Config $config 2>&1

        $LASTEXITCODE | Should -Be 0
        Test-Path (Join-Path $out 'binary.bin') | Should -BeTrue
        ($result -join "`n") | Should -Match 'export-public: 1 files, 0 excluded, 0 with private names'
    }
}
