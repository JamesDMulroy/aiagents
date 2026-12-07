Describe 'mirror-to-github' {
    BeforeEach {
        $script:MirrorScript = Join-Path $PSScriptRoot '..\tools\mirror-to-github.ps1'
    }
    BeforeAll {
        function Invoke-MirrorScript {
            param([string[]] $Arguments)

            $outputFile = Join-Path $TestDrive ([guid]::NewGuid().ToString() + '.out')
            $errorFile = Join-Path $TestDrive ([guid]::NewGuid().ToString() + '.err')
            $shellName = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
            $shellPath = Join-Path $PSHOME $shellName
            $quoted = @("-NoProfile", '-NonInteractive', '-File', $script:MirrorScript) + $Arguments |
                ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }
            $process = Start-Process -FilePath $shellPath -ArgumentList $quoted -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $outputFile -RedirectStandardError $errorFile
            [pscustomobject]@{
                ExitCode = $process.ExitCode
                Output = (Get-Content -LiteralPath $outputFile -Raw) + (Get-Content -LiteralPath $errorFile -Raw)
            }
        }
    }

    It 'dry-runs a clean repository after the key gate passes' {
        $repo = Join-Path $TestDrive 'clean'
        $config = Join-Path $TestDrive 'config.json'
        $keyFile = Join-Path $TestDrive 'ghmirror.key'
        New-Item -ItemType Directory -Path $repo | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'README.md') -Value 'public' -NoNewline
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content -LiteralPath $keyFile -Value 'secret-key-content' -NoNewline
        & git -C $repo init -q
        & git -C $repo add -A

        $result = Invoke-MirrorScript @('-Repo', $repo, '-Remote', 'https://github.com/example/mirror.git', '-KeyFile', $keyFile, '-Config', $config)

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'DRY-RUN: git push'
        $result.Output | Should -Match 'https://github.com/example/mirror.git'
        $result.Output | Should -Not -Match 'secret-key-content'
    }

    It 'rejects a repository containing a private path' {
        $repo = Join-Path $TestDrive 'private'
        $config = Join-Path $TestDrive 'private-config.json'
        $keyFile = Join-Path $TestDrive 'private.key'
        New-Item -ItemType Directory -Path $repo | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'notes.txt') -Value 'C:\Work\x:' -NoNewline
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline
        Set-Content -LiteralPath $keyFile -Value 'secret-key-content' -NoNewline
        & git -C $repo init -q
        & git -C $repo add -A

        $result = Invoke-MirrorScript @('-Repo', $repo, '-Remote', 'https://github.com/example/mirror.git', '-KeyFile', $keyFile, '-Config', $config)

        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'PRIVATE'
        $result.Output | Should -Not -Match 'DRY-RUN'
    }

    It 'fails when the key file is missing' {
        $repo = Join-Path $TestDrive 'missing-key'
        $config = Join-Path $TestDrive 'missing-key-config.json'
        New-Item -ItemType Directory -Path $repo | Out-Null
        Set-Content -LiteralPath (Join-Path $repo 'README.md') -Value 'public' -NoNewline
        Set-Content -LiteralPath $config -Value '{"exclude":[],"privatePatterns":[]}' -NoNewline

        $result = Invoke-MirrorScript @('-Repo', $repo, '-Remote', 'https://github.com/example/mirror.git', '-KeyFile', (Join-Path $TestDrive 'absent.key'), '-Config', $config)

        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'key file not found'
    }

}
