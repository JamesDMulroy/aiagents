#requires -Version 7.0
Describe 'placement settings' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..\bin\placement.ps1')
    }

    It 'throws a path-specific error for content that is not JSON' {
        $file = Join-Path $TestDrive 'invalid.json'
        Set-Content -LiteralPath $file -Value '{ not json'
        $old = $env:AIAGENTS_MACHINES
        try {
            $errorRecord = $null
            try { Get-PlacementSettings -Path $file -ErrorAction Stop } catch { $errorRecord = $_ }
            $errorRecord | Should -Not -BeNullOrEmpty
            $errorRecord.Exception.Message | Should -Match 'is not JSON'
            $errorRecord.Exception.Message | Should -Match ([regex]::Escape($file))
        } finally { $env:AIAGENTS_MACHINES = $old }
    }

    It 'uses Path before the environment variable' {
        $envFile = Join-Path $TestDrive 'environment.json'
        $pathFile = Join-Path $TestDrive 'path.json'
        Set-Content -LiteralPath $envFile -Value '{ "thisMachine": "box-a" }'
        Set-Content -LiteralPath $pathFile -Value '{ "thisMachine": "box-b" }'
        $old = $env:AIAGENTS_MACHINES
        try {
            $env:AIAGENTS_MACHINES = $envFile
            (Get-PlacementSettings -Path $pathFile).thisMachine | Should -Be 'box-b'
        } finally { $env:AIAGENTS_MACHINES = $old }
    }

    It 'returns nothing when the path does not exist' {
        $file = Join-Path $TestDrive 'missing.json'
        $old = $env:AIAGENTS_MACHINES
        try { Get-PlacementSettings -Path $file | Should -BeNullOrEmpty } finally { $env:AIAGENTS_MACHINES = $old }
    }

    It 'returns an empty object for an empty JSON object' {
        $file = Join-Path $TestDrive 'empty.json'
        Set-Content -LiteralPath $file -Value '{}'
        $old = $env:AIAGENTS_MACHINES
        try {
            $settings = Get-PlacementSettings -Path $file
            ($null -ne $settings) | Should -BeTrue
            $settings | Should -BeOfType [pscustomobject]
            $settings.thisMachine | Should -BeNullOrEmpty
            $settings.machines | Should -BeNullOrEmpty
            $settings.helpers | Should -BeNullOrEmpty
        } finally { $env:AIAGENTS_MACHINES = $old }
    }
}
