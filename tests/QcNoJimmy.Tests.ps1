#requires -Version 7.0

Describe 'qc-tick reviewer rule' {
    BeforeAll {
        $script:qcTick = Join-Path $PSScriptRoot '..\bin\qc-tick.ps1'
        $script:tempRoot = Join-Path (Join-Path $PSScriptRoot '..') '.tmp\qc-no-jimmy'
        $script:localAppData = Join-Path $script:tempRoot 'localappdata'
        $script:routingDir = Join-Path $script:localAppData 'AIAgents'
        New-Item -ItemType Directory -Path $script:routingDir -Force | Out-Null
        $script:routingFile = Join-Path $script:routingDir 'routing.json'

        function Set-TestRouting {
            param([string[]]$Reviewers)

            $routing = [ordered]@{
                qc = [ordered]@{
                    to = $Reviewers
                    model = 'test'
                    effort = 'low'
                }
                leadOnly = '^$'
            }
            $routing | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:routingFile
        }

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

        Set-TestRouting -Reviewers @('reviewer')
    }

    AfterAll {
        Remove-Item -LiteralPath $script:tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'refuses jimmy passed as the only reviewer' {
        $result = Invoke-QcTickChild -Queue (Join-Path $script:tempRoot 'only-jimmy') -Arguments @('-To', 'jimmy')

        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'jimmy never reviews'
    }

    It 'refuses jimmy in a comma-separated reviewer argument' {
        $result = Invoke-QcTickChild -Queue (Join-Path $script:tempRoot 'comma-jimmy') -Arguments @('-To', 'cj,jimmy')

        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'jimmy never reviews'
    }

    It 'refuses jimmy from qc.to when no reviewer is passed' {
        Set-TestRouting -Reviewers @('jimmy')
        $result = Invoke-QcTickChild -Queue (Join-Path $script:tempRoot 'config-jimmy')

        $result.ExitCode | Should -Be 2
        $result.Output | Should -Match 'jimmy never reviews'
    }

    It 'allows another reviewer on an empty queue' {
        Set-TestRouting -Reviewers @('reviewer')
        $result = Invoke-QcTickChild -Queue (Join-Path $script:tempRoot 'other-reviewer') -Arguments @('-To', 'cj')

        $result.Output | Should -Not -Match 'jimmy never reviews'
    }
}
