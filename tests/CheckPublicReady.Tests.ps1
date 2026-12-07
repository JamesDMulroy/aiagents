Describe 'check-public-ready' {
    BeforeEach {
        $script = Join-Path $PSScriptRoot '..\tools\check-public-ready.ps1'
        $testRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $testRoot | Out-Null
        $config = Join-Path $testRoot 'config.json'
        @{
            exclude = @()
            privatePatterns = @()
        } | ConvertTo-Json | Set-Content -LiteralPath $config

        $repoA = Join-Path $testRoot 'repo-a'
        $repoB = Join-Path $testRoot 'repo-b'
        $repoArgument = @($repoA, $repoB) -join ','
        foreach ($repo in @($repoA, $repoB)) {
            New-Item -ItemType Directory -Path $repo | Out-Null
            Push-Location $repo
            try {
                git init | Out-Null
                git config user.email 'tests@example.com'
                git config user.name 'Tests'
                'clean' | Set-Content -LiteralPath (Join-Path $repo 'README.md')
                git add README.md
                git commit -m 'initial' | Out-Null
            }
            finally {
                Pop-Location
            }
        }
    }

    It 'runs the mirror gate on every clean repo' {
        $output = & pwsh -NoProfile -File $script -Repos (@($repoA, $repoB) -join ',') -Config $config 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 0 -Because $output
        $output | Should -Match "OK $([regex]::Escape($repoA))"
        $output | Should -Match "OK $([regex]::Escape($repoB))"
    }

    It 'reports a failing repo and continues to the other repo' {
        'C:\Work\x' | Set-Content -LiteralPath (Join-Path $repoA 'private.txt')
        Push-Location $repoA
        try {
            git add private.txt
            git commit -m 'private reference' | Out-Null
        }
        finally {
            Pop-Location
        }

        $output = & pwsh -NoProfile -File $script -Repos (@($repoA, $repoB) -join ',') -Config $config 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match "FAIL $([regex]::Escape($repoA))"
        $output | Should -Match "OK $([regex]::Escape($repoB))"
    }

    It 'reports a path that is not a git repo' {
        $notRepo = Join-Path $testRoot 'not-a-repo'
        New-Item -ItemType Directory -Path $notRepo | Out-Null

        $output = & pwsh -NoProfile -File $script -Repos $notRepo -Config $config 2>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match "FAIL $([regex]::Escape($notRepo)) not a git repo"
    }
}
