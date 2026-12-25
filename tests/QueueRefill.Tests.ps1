#requires -Version 7.0
# queue.ps1 refill: the decision is a pure function; nothing is launched here.
BeforeAll {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\bin\queue.ps1'), [ref]$null, [ref]$null)
    $def = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-RefillDue' }, $true)
    . ([scriptblock]::Create($def.Extent.Text))
    $script:Now = [DateTime]::UtcNow
}
Describe 'Test-RefillDue' {
    It 'is due when low, a backlog exists, nothing runs and none started recently' {
        (Test-RefillDue -Lined 2 -LowWater 6 -Backlog 'b.md' -NowUtc $Now).due | Should -BeTrue
    }
    It 'does nothing without a backlog (behaves as today)' {
        (Test-RefillDue -Lined 0 -LowWater 6 -Backlog '' -NowUtc $Now).due | Should -BeFalse
    }
    It 'does nothing when the backlog file is missing' {
        (Test-RefillDue -Lined 0 -LowWater 6 -Backlog 'b.md' -BacklogExists $false -NowUtc $Now).due | Should -BeFalse
    }
    It 'does nothing when the queue is not low' {
        (Test-RefillDue -Lined 6 -LowWater 6 -Backlog 'b.md' -NowUtc $Now).due | Should -BeFalse
    }
    It 'never starts two at once' {
        (Test-RefillDue -Lined 0 -LowWater 6 -Backlog 'b.md' -RunningAlive $true -NowUtc $Now).due | Should -BeFalse
    }
    It 'starts at most once per 15 minutes' {
        (Test-RefillDue -Lined 0 -LowWater 6 -Backlog 'b.md' -LastStartUtc $Now.AddMinutes(-14).ToString('o') -NowUtc $Now).due | Should -BeFalse
        (Test-RefillDue -Lined 0 -LowWater 6 -Backlog 'b.md' -LastStartUtc $Now.AddMinutes(-16).ToString('o') -NowUtc $Now).due | Should -BeTrue
    }
}
