BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot '..\bin\piece.ps1'
    $scriptText = Get-Content -LiteralPath $scriptPath -Raw
    $testDir = Join-Path $TestDrive 'piece'
    $null = New-Item -ItemType Directory -Force -Path $testDir
    $script:LocalAppData = Join-Path $TestDrive 'localappdata'
    $null = New-Item -ItemType Directory -Force -Path $script:LocalAppData
    function Invoke-PieceGate {
        param([int]$checkTimeout)
        $savedLocalAppData = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -To oc -Model kimi -Dir $testDir -Files 'example.ps1' -Check 'exit 0' -Brief example -CheckTimeoutMin $checkTimeout 2>&1
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
        } finally {
            $env:LOCALAPPDATA = $savedLocalAppData
        }
    }
}

Describe 'piece check timeout setting' {
    It 'refuses a check timeout below one minute without starting a worker' {
        $result = Invoke-PieceGate 0
        $result.Code | Should -Be 2
        $result.Text | Should -Match 'CheckTimeoutMin'
    }

    It 'refuses a check timeout above sixty minutes without starting a worker' {
        $result = Invoke-PieceGate 61
        $result.Code | Should -Be 2
        $result.Text | Should -Match 'CheckTimeoutMin'
    }

    It 'uses the configurable timeout expression for the check wait' {
        $scriptText | Should -Not -Match 'WaitForExit\(300000\)'
        $scriptText | Should -Match 'CheckTimeoutMin \* 60000'
    }

    It 'defaults the check timeout to five minutes' {
        $scriptText | Should -Match '\[int\]\$CheckTimeoutMin\s*=\s*5'
    }
}
