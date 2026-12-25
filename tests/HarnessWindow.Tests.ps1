Describe 'Configured harness use' {
    BeforeEach {
        $tool = Join-Path $PSScriptRoot '../bin/harness-use-check.ps1'
        $log = Join-Path $TestDrive 'log'
        $cfg = Join-Path $TestDrive 'settings'
        @('bad','{"w":"CF","t":"2026-12-01T11:00:00Z"}','{"w":"cf","t":"2026-12-01T12:00:00Z"}',
          '{"w":"cj","t":"2026-12-01T12:00:01Z"}','{"w":"cj","t":"2026-12-01T10:59:59Z"}',
          '{"w":"other","t":"2026-12-01T11:30:00Z"}') | Set-Content $log
        $config = @{ workers = @('cj','cf'); workerKey = 'w'; timeKey = 't'; windowHours = 1; minPieces = 2 }
        $arguments = @('-NoProfile','-File',$tool,'-LogFile',$log,'-ConfigPath',$cfg,'-Now','2026-12-01T12:00:00Z')
    }
    It 'counts both boundaries in configured order' {
        $config | ConvertTo-Json | Set-Content $cfg
        $result = & pwsh @arguments
        $LASTEXITCODE | Should -Be 1
        $result | Should -BeExactly '{"unused":["cj"],"counts":{"cj":0,"cf":2}}'
    }
    It 'refuses invalid thresholds' {
        $config.minPieces = 0
        $config | ConvertTo-Json | Set-Content $cfg
        & pwsh @arguments | Should -Match minPieces
        $LASTEXITCODE | Should -Be 2
    }
    It 'uses UTC for timestamps without an offset and returns zero when all quotas are met' {
        $config.minPieces = 1
        $config | ConvertTo-Json | Set-Content $cfg
        @('{"w":"CJ","t":"2026-12-01T11:00:00"}',
          '{"w":"CF","t":"2026-12-01T04:00:00-08:00"}',
          '{"w":"CF","t":"not-a-time"}', '{"w":"CJ"}', '{"t":"2026-12-01T12:00:00Z"}',
          '{"w":"cf","t":"2026-12-01T04:00:01-08:00"}','bad') | Set-Content $log
        $result = & $tool -LogFile $log -ConfigPath $cfg -Now '2026-12-01T12:00:00Z'
        $LASTEXITCODE | Should -Be 0
        $result | Should -BeExactly '{"unused":[],"counts":{"cj":1,"cf":1}}'
    }

    It 'rejects a missing or null <field> by name' -ForEach @(
        @{field='workerKey'}, @{field='timeKey'}, @{field='windowHours'},
        @{field='minPieces'}, @{field='workers'}
    ) {
        $config.Remove($field)
        foreach ($nullValue in $false,$true) {
            if ($nullValue) { $config[$field] = $null }
            $config | ConvertTo-Json | Set-Content $cfg
            $result = & $tool -LogFile $log -ConfigPath $cfg -Now '2026-12-01T12:00:00Z'
            $LASTEXITCODE | Should -Be 2
            $result | Should -Match $field
        }
    }

    It 'rejects invalid files and a missing or invalid end time by name' {
        $config | ConvertTo-Json | Set-Content $cfg
        $params = @{LogFile=$log; ConfigPath=$cfg; Now='2026-12-01T12:00:00Z'}
        foreach ($key in 'LogFile','ConfigPath','Now') {
            $bad = $params.Clone()
            $bad.Remove($key)
            $result = & $tool @bad
            $LASTEXITCODE | Should -Be 2
            $result | Should -Match $key
            $bad[$key] = 'invalid-value'
            $result = & $tool @bad
            $LASTEXITCODE | Should -Be 2
            $result | Should -Match $key
        }
        '{bad' | Set-Content $cfg
        $result = & $tool @params
        $LASTEXITCODE | Should -Be 2
        $result | Should -Match ConfigPath
    }

    It 'rejects nonpositive and nonnumeric <field> values' -ForEach @(
        @{field='windowHours'}, @{field='minPieces'}
    ) {
        foreach ($bad in 0,-1,$false,'5') {
            $config[$field] = $bad
            $config | ConvertTo-Json | Set-Content $cfg
            $result = & $tool -LogFile $log -ConfigPath $cfg -Now '2026-12-01T12:00:00Z'
            $LASTEXITCODE | Should -Be 2
            $result | Should -Match $field
        }
    }
}
