Describe 'token-report' {
    BeforeAll {
        $script:report = Join-Path $PSScriptRoot '..\bin\token-report.ps1'
        $script:usage = Join-Path $TestDrive 'usage.jsonl'
        $script:pieces = Join-Path $TestDrive 'pieces.jsonl'
        $now = [datetime]::UtcNow
        @(
            (@{at=$now.ToString('o');source='piece';agent='oc';model='kimi';effort='low';role='piece';job='dup';in=100;cached=25;out=20;reasoning=0;total=120;secs=8;result='pass'} | ConvertTo-Json -Compress),
            (@{at=$now.ToString('o');source='astrabridge';agent='cc';model='opus';effort='high';role='review';job='j2';in=200;cached=50;out=40;reasoning=10;total=250;secs=20;result='fail'} | ConvertTo-Json -Compress),
            (@{at=$now.AddDays(-10).ToString('o');source='piece';agent='cf';model='old';effort='low';role='piece';job='old';in=10;cached=0;out=5;reasoning=0;total=15;secs=1;result='pass'} | ConvertTo-Json -Compress)
        ) | Set-Content -LiteralPath $script:usage -Encoding utf8
        @(
            (@{at=$now.ToString('o');to='oc';model='kimi';effort='low';result='pass';steps=2;tokens=120;secs=8;session='dup'} | ConvertTo-Json -Compress),
            (@{at=$now.ToString('o');to='cj';model='qwen';effort='medium';result='stopped';steps=3;tokens=300;secs=11;session='p3'} | ConvertTo-Json -Compress)
        ) | Set-Content -LiteralPath $script:pieces -Encoding utf8
    }
    It 'groups, computes pass efficiency, de-duplicates, and filters by since' {
        $data = & $script:report -Since '7d' -By agent -Ledger $script:usage -PieceLedger $script:pieces -Json | ConvertFrom-Json
        ($data | Where-Object agent -eq 'oc').runs | Should -Be 1
        ($data | Where-Object agent -eq 'oc').pass_pct | Should -Be 100
        ($data | Where-Object agent -eq 'oc').total_per_pass | Should -Be 120
        ($data | Where-Object agent -eq 'cf').Count | Should -Be 0
        ($data | Where-Object agent -eq 'ALL').runs | Should -Be 3
    }
    It 'emits a JSON array with metric and grouping fields' {
        $data = & $script:report -Since '24h' -By model,effort -Ledger $script:usage -PieceLedger $script:pieces -Json | ConvertFrom-Json
        $data[0].PSObject.Properties.Name | Should -Contain 'model'
        $data[0].PSObject.Properties.Name | Should -Contain 'pass_pct'
        $data[0].PSObject.Properties.Name | Should -Contain 'model'
        $data[0].PSObject.Properties.Name | Should -Contain 'effort'
        ($data | Where-Object model -eq 'ALL').runs | Should -Be 3
    }
    It 'judges pass metrics only from rows with a result' {
        $ledger = Join-Path $TestDrive 'judged.jsonl'
        @(
            (@{at=$now.ToString('o');source='claude';agent='cc';model='opus';effort='high';result=$null;total=100} | ConvertTo-Json -Compress),
            (@{at=$now.ToString('o');source='mixed';agent='cc';model='opus';effort='high';result=$null;total=100} | ConvertTo-Json -Compress),
            (@{at=$now.ToString('o');source='mixed';agent='cc';model='opus';effort='high';result='pass';total=300} | ConvertTo-Json -Compress),
            (@{at=$now.ToString('o');source='mixed';agent='cc';model='opus';effort='high';result='fail';total=200} | ConvertTo-Json -Compress)
        ) | Set-Content -LiteralPath $ledger -Encoding utf8
        $data = & $script:report -Since '7d' -By source -Ledger $ledger -PieceLedger (Join-Path $TestDrive 'empty-pieces.jsonl') -Json | ConvertFrom-Json
        $nullGroup = $data | Where-Object source -eq 'claude'
        $nullGroup.runs | Should -Be 1
        $nullGroup.passed | Should -BeNullOrEmpty
        $nullGroup.pass_pct | Should -BeNullOrEmpty
        $nullGroup.total_per_pass | Should -BeNullOrEmpty
        $mixed = $data | Where-Object source -eq 'mixed'
        $mixed.runs | Should -Be 3
        $mixed.pass_pct | Should -Be 50
        $mixed.total_per_pass | Should -Be 500
    }
}
