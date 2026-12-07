#requires -Version 7.0

Describe 'qc-tick queue name' {
    BeforeAll {
        $script:qcTick = Join-Path $PSScriptRoot '..\bin\qc-tick.ps1'
        $script:tempRoot = Join-Path (Join-Path $PSScriptRoot '..') '.tmp\qc-queue-name'
        $script:localAppData = Join-Path $script:tempRoot 'localappdata'
        $script:routingDir = Join-Path $script:localAppData 'AIAgents'
        New-Item -ItemType Directory -Path $script:routingDir -Force | Out-Null
        $script:routingFile = Join-Path $script:routingDir 'routing.json'

        $routing = [ordered]@{
            qc = [ordered]@{
                to = @('reviewer')
                model = 'test'
                effort = 'low'
            }
            leadOnly = '^$'
        }
        $routing | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:routingFile

        function Invoke-QcTickChild {
            param(
                [Parameter(Mandatory)][string]$Queue,
                [string[]]$Arguments
            )

            $hadLocalAppData = Test-Path Env:LOCALAPPDATA
            $oldLocalAppData = $env:LOCALAPPDATA
            try {
                $env:LOCALAPPDATA = $script:localAppData
                $output = @(
                    & ([Environment]::ProcessPath) -NoProfile -NonInteractive -File $script:qcTick -Queue $Queue @Arguments 2>&1 |
                        ForEach-Object { "$_" }
                )
                [pscustomobject]@{
                    ExitCode = $LASTEXITCODE
                    Output = $output -join [Environment]::NewLine
                }
            } finally {
                if ($hadLocalAppData) { $env:LOCALAPPDATA = $oldLocalAppData }
                else { Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue }
            }
        }
    }

    AfterAll {
        Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'resolves a bare queue name under LOCALAPPDATA' {
        $done = Join-Path $script:localAppData 'AIAgents\queues\named\done'
        New-Item -ItemType Directory -Path $done -Force | Out-Null

        $result = Invoke-QcTickChild -Queue 'named' -Arguments @('-To', 'cj')

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'qc-tick: 0 reviewed'
        $result.Output | Should -Not -Match 'no such queue'
    }

    It 'reports a missing bare queue name' {
        $result = Invoke-QcTickChild -Queue 'missing-queue' -Arguments @('-To', 'cj')

        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'no such queue'
        $result.Output | Should -Match 'missing-queue'
    }

    It 'accepts a full queue path' {
        $queue = Join-Path $script:tempRoot 'full-queue'
        New-Item -ItemType Directory -Path (Join-Path $queue 'done') -Force | Out-Null

        $result = Invoke-QcTickChild -Queue $queue -Arguments @('-To', 'cj')

        $result.ExitCode | Should -Be 0
        $result.Output | Should -Not -Match 'no such queue'
    }
}
