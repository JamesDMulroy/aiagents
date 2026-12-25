#requires -Version 7.0

Describe 'piece helper gaps' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\piece.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $path, [ref]$tokens, [ref]$errors
        )

        foreach ($name in 'Resolve-PieceFiles', 'Get-AutoRetryMessage', 'Test-PieceLockFree', 'Get-PieceFinalResult') {
            $fn = $ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                    $node.Name -eq $name
            }, $true)
            if (-not $fn) { throw "$name was not found in bin/piece.ps1." }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
    }

    It 'resolves one plain file entry unchanged' {
        @(Resolve-PieceFiles -Files @('tests/example.Tests.ps1')) | Should -Be @('tests/example.Tests.ps1')
    }

    It 'returns no files for empty input entries' {
        @(Resolve-PieceFiles -Files @('', '   ', ',')) | Should -BeNullOrEmpty
    }

    It 'truncates a check command only above the 600-character boundary' {
        $atBoundary = Get-AutoRetryMessage -Result fail -Files 'a.ps1' -Check ('x' * 600) -CheckOut ''
        $aboveBoundary = Get-AutoRetryMessage -Result fail -Files 'a.ps1' -Check ('x' * 601) -CheckOut ''

        $atBoundary | Should -Not -Match '\(cut\)'
        $aboveBoundary | Should -Match '\(cut\)'
    }

    It 'treats malformed lock metadata as free and reports an invalid result with exit code 4' {
        Test-PieceLockFree -Contents '{not-json' -ProcessLookup { param($pid) $null } | Should -BeTrue

        $decision = Get-PieceFinalResult -Stop '' -CheckResult 'not-a-result' -OutsideEdits:$false -WorkerCode 1
        $decision.ExitCode | Should -Be 4
    }
}
