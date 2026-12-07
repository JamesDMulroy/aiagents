Describe 'piece ItemId' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $oldLocal = $env:LOCALAPPDATA
        $localFolder = Join-Path $TestDrive 'local'
        New-Item -ItemType Directory -Path $localFolder -Force | Out-Null
        $env:LOCALAPPDATA = $localFolder
        $logPath = Join-Path $localFolder 'AIAgents\pieces.jsonl'

        function Invoke-Case {
            param([string[]]$Extra)
            $dirPath = Join-Path $TestDrive ('dir-' + [guid]::NewGuid())
            New-Item -ItemType Directory -Path $dirPath -Force | Out-Null
            $output = @(& pwsh -NoProfile -File $scriptPath -To cf -Model m -Effort low -Dir $dirPath -Files 'a.txt,b.txt,c.txt,d.txt' -Brief x @Extra 2>&1 | ForEach-Object { $_.ToString() })
            $line = $null
            if (Test-Path $logPath) {
                $line = Get-Content $logPath | Select-Object -Last 1
                if ($line) { $line = $line | ConvertFrom-Json }
            }
            [pscustomobject]@{ Code = $LASTEXITCODE; Output = $output -join "`n"; Log = $line }
        }
    }

    AfterAll {
        $env:LOCALAPPDATA = $oldLocal
    }

    It 'declares an ItemId parameter' {
        $tokens = $null
        $parseErrors = $null
        $tree = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
        $names = @($tree.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Contain 'ItemId'
    }

    It 'logs a refused ItemId value' {
        $case = Invoke-Case @('-ItemId', '0.P12')
        $case.Code | Should -Not -Be 0
        $case.Log.result | Should -Be 'refused'
        $case.Log.itemId | Should -Be '0.P12'
    }

    It 'logs an empty ItemId when omitted' {
        $case = Invoke-Case
        $case.Log.PSObject.Properties.Name | Should -Contain 'itemId'
        $case.Log.itemId | Should -Be ''
    }

    It 'logs the exact ItemId value' {
        $case = Invoke-Case @('-ItemId', 'UP-AIA_2.b')
        $case.Log.itemId | Should -Be 'UP-AIA_2.b'
    }

    It 'rejects an invalid ItemId' {
        $case = Invoke-Case @('-ItemId', 'bad id!')
        $case.Code | Should -Be 2
        $case.Output | Should -Match 'ItemId'
    }
}
