#requires -Version 7.0
Describe 'placement eligibility' {
    BeforeAll {
        $placementPath = Join-Path $PSScriptRoot '..\bin\placement.ps1'
        $placementTokens = $null; $parseErrors = $null
        $placementAst = [System.Management.Automation.Language.Parser]::ParseFile($placementPath, [ref]$placementTokens, [ref]$parseErrors)
        $placementFunction = $placementAst.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-PlacementBlock' }, $true)
        if (-not $placementFunction) { throw 'Get-PlacementBlock was not found in bin/placement.ps1.' }
        . ([scriptblock]::Create($placementFunction.Extent.Text))
    }
    It 'allows a pinned worker with its helper on the requested machine' {
        $placementSettings = [pscustomobject]@{
            machines = [pscustomobject]@{
                'machine-1' = [pscustomobject]@{ available = @('worker-1') }
            }
            helpers = [pscustomobject]@{
                'helper-1' = [pscustomobject]@{ machine = 'machine-1' }
            }
        }
        $pinnedPiece = @{ to = 'worker-1'; pin = $true; helper = 'helper-1' }
        Get-PlacementBlock -Piece $pinnedPiece -Settings $placementSettings -MachineId 'machine-1' | Should -BeNullOrEmpty
    }
    It 'allows an empty piece without settings or a machine id' {
        Get-PlacementBlock -Piece @{} -Settings $null -MachineId '' | Should -BeNullOrEmpty
    }
    It 'reports a requested helper missing from the settings' {
        $placementSettings = [pscustomobject]@{ helpers = [pscustomobject]@{} }
        $unknownHelperPiece = @{ helper = 'helper-missing' }
        Get-PlacementBlock -Piece $unknownHelperPiece -Settings $placementSettings -MachineId 'machine-1' | Should -Be 'helper helper-missing is not in the settings'
    }
}
