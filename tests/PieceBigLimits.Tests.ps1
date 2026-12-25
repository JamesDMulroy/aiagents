BeforeAll {
    $script:gate = Join-Path (Split-Path $PSScriptRoot) 'bin\piece.ps1'
    $script:dir = Join-Path $TestDrive 'piece-limit-dir'
    $null = New-Item -ItemType Directory -Force -Path $script:dir
    $script:oldLocal = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = Join-Path $TestDrive 'local'

    function Invoke-SizeGate {
        param([string]$Files, [string]$Brief)
        $out = & pwsh -NoProfile -NonInteractive -File $script:gate -To cj -Model gpt-reserve -Effort low -Dir $script:dir -Files $Files -Check 'exit 0' -Brief $Brief -CheckTimeoutMin 0 2>$null
        [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out -join "`n") }
    }
}

AfterAll { $env:LOCALAPPDATA = $script:oldLocal }

Describe 'piece size gate boundaries' {
    It 'accepts 12 files through the size gate' {
        $files = (1..12 | ForEach-Object { "file$_.ps1" }) -join ','
        $result = Invoke-SizeGate -Files $files -Brief 'a brief'
        $result.Code | Should -Be 2
        $result.Text | Should -Match 'CheckTimeoutMin 0 must be between 1 and 60'
    }

    It 'refuses 13 files at the size gate' {
        $files = (1..13 | ForEach-Object { "file$_.ps1" }) -join ','
        $result = Invoke-SizeGate -Files $files -Brief 'a brief'
        $result.Code | Should -Be 2
        $result.Text | Should -Match '13 files.*at most 12'
    }

    It 'accepts a 12000-character brief through the size gate' {
        $result = Invoke-SizeGate -Files 'file.ps1' -Brief ('x' * 12000)
        $result.Code | Should -Be 2
        $result.Text | Should -Match 'CheckTimeoutMin 0 must be between 1 and 60'
    }

    It 'refuses a 12001-character brief at the size gate' {
        $result = Invoke-SizeGate -Files 'file.ps1' -Brief ('x' * 12001)
        $result.Code | Should -Be 2
        $result.Text | Should -Match 'brief is 12001 chars \(max 12000\)'
    }
}
