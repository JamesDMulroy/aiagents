#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:OriginalLocalAppData = $env:LOCALAPPDATA
    $script:Roots = [Collections.Generic.List[string]]::new()

    function New-Scenario {
        param([int]$ToolCount, [int]$AppCount, [switch]$WithHarness)

        $root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-harness-share-" + [guid]::NewGuid().ToString('n'))
        $local = Join-Path $root 'localappdata'
        $agents = Join-Path $local 'AIAgents'
        New-Item -ItemType Directory -Force -Path (Join-Path $agents 'queues\tool') | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $agents 'queues\app') | Out-Null

        $routing = Get-Content -Raw -LiteralPath (Join-Path $script:Repo 'config\routing.default.json') | ConvertFrom-Json -AsHashtable
        $routing.Remove('harnessQueues')
        if ($WithHarness) { $routing.harnessQueues = @('tool') }
        $routing | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $agents 'routing.json') -Encoding utf8NoBOM

        $stamp = [DateTime]::UtcNow.AddHours(-1).ToString('o')
        foreach ($entry in @(
            @{ Name = 'tool'; Count = $ToolCount },
            @{ Name = 'app'; Count = $AppCount }
        )) {
            $lines = @(
                for ($i = 1; $i -le $entry.Count; $i++) {
                    @{ ts = $stamp; event = 'passed'; id = "$($entry.Name)-$i" } | ConvertTo-Json -Compress
                }
            )
            $eventFile = Join-Path $agents "queues\$($entry.Name)\events.jsonl"
            [IO.File]::WriteAllLines($eventFile, [string[]]$lines, [Text.UTF8Encoding]::new($false))
        }

        $script:Roots.Add($root)
        [pscustomobject]@{ Root = $root; LocalAppData = $local }
    }

    function Invoke-Watch {
        param([pscustomobject]$Scenario, [string[]]$Extra = @())

        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $Scenario.LocalAppData
            $arguments = @('-NoProfile', '-NonInteractive', '-File', $script:Tool, 'watch', '-Queue', 'app', '-Once', '-LowWater', '0') + $Extra
            $output = & $script:Pwsh @arguments 2>&1
            $code = $LASTEXITCODE
        } finally {
            $env:LOCALAPPDATA = $saved
        }
        $text = ($output | ForEach-Object { [string]$_ }) -join "`n"
        $jsonLine = @($text -split '\r?\n' | Where-Object { $_.Trim() })[-1]
        [pscustomobject]@{
            Code = $code
            Text = $text
            Json = $jsonLine | ConvertFrom-Json
        }
    }
}

AfterAll {
    $env:LOCALAPPDATA = $script:OriginalLocalAppData
    foreach ($root in $script:Roots) {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'watch harness share' {
    It 'reports a harness share once per day when the share is over ten percent' {
        $scenario = New-Scenario -ToolCount 12 -AppCount 0 -WithHarness
        $first = Invoke-Watch $scenario
        $first.Code | Should -Be 0
        $first.Json.reasons | Should -Contain 'harness'
        $first.Json.harnessShare | Should -Be 100

        $second = Invoke-Watch $scenario
        $second.Code | Should -Be 0
        $second.Json.reasons | Should -Not -Contain 'harness'
        $second.Json.harnessShare | Should -Be 100
    }

    It 'does not report a harness share at or below ten percent' {
        $scenario = New-Scenario -ToolCount 1 -AppCount 19 -WithHarness
        $result = Invoke-Watch $scenario
        $result.Code | Should -Be 0
        $result.Json.reasons | Should -Not -Contain 'harness'
        $result.Json.harnessShare | Should -Be 5
    }

    It 'does not calculate a share when fewer than ten pieces finished' {
        $scenario = New-Scenario -ToolCount 5 -AppCount 0 -WithHarness
        $result = Invoke-Watch $scenario
        $result.Code | Should -Be 0
        $result.Json.reasons | Should -Not -Contain 'harness'
        $result.Json.harnessShare | Should -Be $null
    }

    It 'does not calculate a share without harness queues' {
        $scenario = New-Scenario -ToolCount 12 -AppCount 0
        $result = Invoke-Watch $scenario
        $result.Code | Should -Be 0
        $result.Json.reasons | Should -Not -Contain 'harness'
        $result.Json.harnessShare | Should -Be $null
    }

    It 'does not mark the share seen when harness is ignored' {
        $scenario = New-Scenario -ToolCount 12 -AppCount 0 -WithHarness
        $ignored = Invoke-Watch $scenario @('-Ignore', 'harness')
        $ignored.Code | Should -Be 0
        $ignored.Json.reasons | Should -Not -Contain 'harness'

        $following = Invoke-Watch $scenario
        $following.Code | Should -Be 0
        $following.Json.reasons | Should -Contain 'harness'
    }
}
