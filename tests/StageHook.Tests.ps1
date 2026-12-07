BeforeAll {
    $Hook = Join-Path $PSScriptRoot '..\bin\stage-hook.ps1'
    $Pwsh = [Environment]::ProcessPath
}

Describe 'stage hook' {
    BeforeEach {
        $TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('stage-hook-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $TestRoot | Out-Null
        $Recorder = Join-Path $TestRoot 'recorder.ps1'
        $Settings = Join-Path $TestRoot 'settings.json'
        $Log = Join-Path $TestRoot 'stage-hook.log'
        $env:STAGE_HOOK_RECORDER = Join-Path $TestRoot 'arguments.txt'
        @'
param([Parameter(ValueFromRemainingArguments = $true)][string[]] $Arguments)
if ($env:STAGE_HOOK_RECORDER_MODE -eq 'sleep') { Start-Sleep -Seconds 5 }
if ($env:STAGE_HOOK_RECORDER_MODE -eq 'fail') { exit 3 }
Add-Content -LiteralPath $env:STAGE_HOOK_RECORDER -Value ($Arguments -join '|')
'@ | Set-Content -LiteralPath $Recorder
    }

    AfterEach {
        Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Env:STAGE_HOOK_RECORDER -ErrorAction SilentlyContinue
        Remove-Item Env:STAGE_HOOK_RECORDER_MODE -ErrorAction SilentlyContinue
    }

    It 'passes all stage values in order, including an empty item id' {
        @{ onStage = "`"$Pwsh`" -NoProfile -File `"$Recorder`"" } | ConvertTo-Json | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId '' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
        (Get-Content -LiteralPath $env:STAGE_HOOK_RECORDER -Raw).Trim() | Should -Be 'queue|piece||stage'
    }

    It 'does nothing when onStage is absent' {
        '{}' | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
        Test-Path -LiteralPath $env:STAGE_HOOK_RECORDER | Should -BeFalse
        Test-Path -LiteralPath $Log | Should -BeFalse
    }

    It 'returns zero for a missing settings file' {
        & $Pwsh -NoProfile -File $Hook -Settings (Join-Path $TestRoot 'missing.json') -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
    }

    It 'returns zero for invalid JSON' {
        '{not-json' | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
    }

    It 'logs a failed recorder exit while returning zero' {
        $env:STAGE_HOOK_RECORDER_MODE = 'fail'
        @{ onStage = "`"$Pwsh`" -NoProfile -File `"$Recorder`"" } | ConvertTo-Json | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
        (Get-Content -LiteralPath $Log -Raw) | Should -Match 'failed'
    }

    It 'logs a missing program while returning zero' {
        @{ onStage = 'stage-hook-program-that-does-not-exist-12345' } | ConvertTo-Json | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
        (Get-Content -LiteralPath $Log -Raw) | Should -Match 'failed'
    }

    It 'times out and logs a failure while returning zero' {
        $env:STAGE_HOOK_RECORDER_MODE = 'sleep'
        @{ onStage = "`"$Pwsh`" -NoProfile -File `"$Recorder`""; onStageTimeoutSec = 1 } | ConvertTo-Json | Set-Content -LiteralPath $Settings
        & $Pwsh -NoProfile -File $Hook -Settings $Settings -LogFile $Log -QueueName 'queue' -PieceId 'piece' -ItemId 'item' -Stage 'stage'

        $LASTEXITCODE | Should -Be 0
        (Get-Content -LiteralPath $Log -Raw) | Should -Match 'failed'
    }
}
