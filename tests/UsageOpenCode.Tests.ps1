. "$PSScriptRoot\..\src\usage-opencode.ps1"

Describe 'ConvertFrom-OcPlanUsage' {
    It 'maps rolling, weekly, and monthly plan windows to usage rows' {
        $response = [pscustomobject]@{
            windows = @(
                [pscustomobject]@{ window = 'rolling'; percent = 10; status = 'ok'; resetsAt = '2026-12-01T12:00:00Z' }
                [pscustomobject]@{ window = 'weekly';  percent = 40; status = 'ok'; resetsAt = '2026-12-08T12:00:00Z' }
                [pscustomobject]@{ window = 'monthly'; percent = 70; status = 'ok'; resetsAt = '2027-01-01T12:00:00Z' }
            )
        }

        $rows = @(ConvertFrom-OcPlanUsage -Response $response)

        $rows | Should -HaveCount 3
        $rows.Provider | Should -Be @('opencode', 'opencode', 'opencode')
        $rows.Pool | Should -Be @('opencode', 'opencode', 'opencode')
        $rows.UsedPct | Should -Be @(10, 40, 70)
        $rows.Window | Should -Be @('rolling', 'weekly', 'monthly')
        $rows.ResetsAt | Should -Be @(
            '2026-12-01T12:00:00Z',
            '2026-12-08T12:00:00Z',
            '2027-01-01T12:00:00Z'
        )
    }

    It 'returns no rows for an empty or null response' {
        @(ConvertFrom-OcPlanUsage -Response $null) | Should -HaveCount 0
        @(ConvertFrom-OcPlanUsage -Response ([pscustomobject]@{})) | Should -HaveCount 0
    }
} 

Describe 'Update-AiUsageCache OpenCode integration' {
    It 'includes OpenCode usage and loads the OpenCode adapter from the module list' {
        $usageSource = Get-Content -Raw -LiteralPath "$PSScriptRoot\..\src\usage.ps1"
        $usageSource | Should -Match '''usage-opencode\.ps1'''

        $cacheMatch = [regex]::Match(
            $usageSource,
            '(?ms)^function\s+Update-AiUsageCache\b.*?(?=^function\s+|\z)'
        )
        $cacheMatch.Success | Should -BeTrue
        $cacheMatch.Value | Should -Match 'Get-AiOpenCodeUsage'
    }
}

Describe 'Get-AiOpenCodeUsage' {
    BeforeEach {
        $script:originalOpenCodeApiKey = $env:OPENCODE_API_KEY
        $env:OPENCODE_API_KEY = 'test-opencode-key'
    }

    AfterEach {
        if ($null -eq $script:originalOpenCodeApiKey) {
            Remove-Item Env:OPENCODE_API_KEY -ErrorAction SilentlyContinue
        }
        else {
            $env:OPENCODE_API_KEY = $script:originalOpenCodeApiKey
        }
        Remove-Variable originalOpenCodeApiKey -Scope Script -ErrorAction SilentlyContinue
    }

    It 'returns rows from the OpenCode usage response' {
        Mock Invoke-RestMethod {
            [pscustomobject]@{
                windows = @(
                    [pscustomobject]@{ window = 'rolling'; percent = 10; status = 'ok'; resetsAt = '2026-12-01T12:00:00Z' }
                    [pscustomobject]@{ window = 'weekly'; percent = 40; status = 'ok'; resetsAt = '2026-12-08T12:00:00Z' }
                    [pscustomobject]@{ window = 'monthly'; percent = 70; status = 'ok'; resetsAt = '2027-01-01T12:00:00Z' }
                )
            }
        }

        $rows = @(Get-AiOpenCodeUsage)

        $rows | Should -HaveCount 3
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly
    }

    It 'returns no rows without an API key' {
        Remove-Item Env:OPENCODE_API_KEY -ErrorAction SilentlyContinue
        Mock Test-Path { $false }
        Mock Invoke-RestMethod

        { @(Get-AiOpenCodeUsage) } | Should -Not -Throw
        @(Get-AiOpenCodeUsage) | Should -HaveCount 0
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }
}
Describe 'Get-AiOpenCodeUsage' {
    BeforeEach {
        Mock Get-Content { @() }
        Mock Invoke-RestMethod {}
    }

    It 'returns one row for each usage window' {
        $savedKey = $env:OPENCODE_API_KEY
        try {
            $env:OPENCODE_API_KEY = 'test-key'
            $mockResponse = [pscustomobject]@{
                windows = @(
                    [pscustomobject]@{ name = 'short'; used = 1; limit = 10 }
                    [pscustomobject]@{ name = 'daily'; used = 2; limit = 20 }
                    [pscustomobject]@{ name = 'weekly'; used = 3; limit = 30 }
                )
            }
            Mock Invoke-RestMethod { $mockResponse }

            $rows = @(Get-AiOpenCodeUsage)

            $rows.Count | Should -Be 3
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
        }
        finally {
            $env:OPENCODE_API_KEY = $savedKey
        }
    }

    It 'returns no rows when no API key is available' {
        $savedKey = $env:OPENCODE_API_KEY
        try {
            $env:OPENCODE_API_KEY = $null

            $rows = @(Get-AiOpenCodeUsage)

            $rows.Count | Should -Be 0
            Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        }
        finally {
            $env:OPENCODE_API_KEY = $savedKey
        }
    }
}
