#requires -Version 7.0
Describe 'placement rules' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '..\bin\placement.ps1')
        $script:S = @'
{ "thisMachine": "box-a",
  "machines": { "box-a": { "available": ["worker-a", "worker-b", "worker-c"] },
                "box-b": { "available": ["worker-a"] },
                "box-c": { } },
  "helpers": { "browser-review": { "machine": "box-a" } } }
'@ | ConvertFrom-Json
    }
    It 'lets every piece run when there are no settings' {
        Get-PlacementBlock -Piece @{ to = 'worker-z'; pin = $true; helper = 'x' } -Settings $null -MachineId 'box-a' | Should -BeNullOrEmpty
    }
    It 'refuses a pinned worker that is not on the machine' {
        Get-PlacementBlock -Piece @{ to = 'worker-c'; pin = $true } -Settings $script:S -MachineId 'box-b' | Should -Be 'worker worker-c is not on box-b'
    }
    It 'allows a pinned worker that is on the machine' {
        Get-PlacementBlock -Piece @{ to = 'worker-a'; pin = $true } -Settings $script:S -MachineId 'box-b' | Should -BeNullOrEmpty
    }
    It 'does not check the worker of a piece that is still to be routed' {
        Get-PlacementBlock -Piece @{ to = 'worker-c' } -Settings $script:S -MachineId 'box-b' | Should -BeNullOrEmpty
    }
    It 'allows any worker on a machine with no list' {
        Get-PlacementBlock -Piece @{ to = 'worker-c'; pin = $true } -Settings $script:S -MachineId 'box-c' | Should -BeNullOrEmpty
    }
    It 'keeps a helper piece for the machine of the helper' {
        Get-PlacementBlock -Piece @{ to = 'worker-a'; helper = 'browser-review' } -Settings $script:S -MachineId 'box-b' | Should -Be 'helper browser-review is on box-a'
        Get-PlacementBlock -Piece @{ to = 'worker-a'; helper = 'browser-review' } -Settings $script:S -MachineId 'box-a' | Should -BeNullOrEmpty
    }
    It 'refuses a helper that is not in the settings, without a substitute' {
        Get-PlacementBlock -Piece @{ helper = 'scanner' } -Settings $script:S -MachineId 'box-a' | Should -Be 'helper scanner is not in the settings'
    }
    It 'refuses a helper piece on a machine that has no id' {
        Get-PlacementBlock -Piece @{ helper = 'browser-review' } -Settings $script:S -MachineId '' | Should -Match 'has no id'
    }
    It 'names the machine of a slot: the remote one first, then this machine' {
        Get-PlacementMachine -Settings $script:S -Machine 'box-b' | Should -Be 'box-b'
        Get-PlacementMachine -Settings $script:S -Machine '' | Should -Be 'box-a'
        Get-PlacementMachine -Settings $null -Machine '' | Should -Be ''
    }
    It 'lists the workers of a machine, and nothing for a machine with no list' {
        @(Get-MachineWorkers -Settings $script:S -MachineId 'box-b') | Should -Be @('worker-a')
        Get-MachineWorkers -Settings $script:S -MachineId 'box-c' | Should -BeNullOrEmpty
        Get-MachineWorkers -Settings $null -MachineId 'box-a' | Should -BeNullOrEmpty
    }
    It 'reads the settings file named in the environment' {
        $f = Join-Path $TestDrive 'machines.json'
        Set-Content -LiteralPath $f -Value '{ "thisMachine": "box-b" }'
        $old = $env:AIAGENTS_MACHINES
        try { $env:AIAGENTS_MACHINES = $f; (Get-PlacementSettings).thisMachine | Should -Be 'box-b' } finally { $env:AIAGENTS_MACHINES = $old }
    }
}
