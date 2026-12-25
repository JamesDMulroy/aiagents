BeforeAll {
    $checkerPath = Join-Path $PSScriptRoot '..\bin\doc-check.ps1'

    function New-OperatorPage {
        param(
            [string] $Title = '# plan-rotate',
            [string[]] $Headings = @('## Purpose', '## Parameters', '## Exit codes and output', '## Example'),
            [string] $ExampleCommand = 'pwsh .\plan-rotate.ps1'
        )

        $bodyLines = [System.Collections.Generic.List[string]]::new()
        $bodyLines.Add($Title)
        foreach ($heading in $Headings) {
            $bodyLines.Add($heading)
            if ($heading -eq '## Parameters') {
                $bodyLines.Add('| Name | Type | Default | Meaning |')
                $bodyLines.Add('| --- | --- | --- | --- |')
                $bodyLines.Add('| example-tool | string | none | Example value |')
            }
        }
        $bodyLines.Add('Purpose: ' + ('This operator page explains the rotation workflow. ' * 70))
        $bodyLines.Add('```powershell')
        $bodyLines.Add('## Fake')
        $bodyLines.Add('```')
        $bodyLines.Add($ExampleCommand)
        $body = $bodyLines -join "`n"
        return $body.PadRight(1600, 'x')
    }

    function Invoke-Checker {
        param(
            [string] $PageText,
            [switch] $OperatorPage
        )

        $pagePath = Join-Path $TestDrive 'plan-rotate.md'
        Set-Content -LiteralPath $pagePath -Value $PageText -NoNewline
        $checkerOutput = if ($OperatorPage) {
            & pwsh -NoProfile -File $checkerPath -Path $pagePath -OperatorPage 2>&1 | Out-String
        } else {
            & pwsh -NoProfile -File $checkerPath -Path $pagePath 2>&1 | Out-String
        }
        [pscustomobject]@{
            Output = $checkerOutput
            ExitCode = $LASTEXITCODE
        }
    }
}

Describe 'doc-check operator pages' {
    It 'accepts a correct page' {
        $result = Invoke-Checker (New-OperatorPage) -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'accepts a title with the script extension' {
        $result = Invoke-Checker (New-OperatorPage -Title '# plan-rotate.ps1') -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'reports a title with another extension' {
        $result = Invoke-Checker (New-OperatorPage -Title '# plan-rotate.py') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^title:'
    }

    It 'reports a title with extra words' {
        $result = Invoke-Checker (New-OperatorPage -Title '# plan-rotate operator page') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^title:'
    }

    It 'accepts a title with trailing spaces' {
        $result = Invoke-Checker (New-OperatorPage -Title '# plan-rotate   ') -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'reports a title with two hashes' {
        $result = Invoke-Checker (New-OperatorPage -Title '## plan-rotate') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^title:'
    }

    It 'reports a title without the base name' {
        $result = Invoke-Checker (New-OperatorPage -Title '# Rotation tool') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^title:'
    }

    It 'reports a misspelled heading' {
        $headings = @('## Purpose', '## Usage', '## Exit codes and output', '## Example')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match "headings: delete these heading lines.*'## Usage'"
        $result.Output | Should -Match "headings: add these heading lines.*'## Parameters'"
    }

    It 'reports headings out of order' {
        $headings = @('## Purpose', '## Example', '## Parameters', '## Exit codes and output')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^headings:'
    }

    It 'reports an extra heading' {
        $headings = @('## Purpose', '## Parameters', '## Exit codes and output', '## Example', '## Notes')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match "headings: delete these heading lines.*'## Notes'"
    }

    It 'reports an extra heading after Example' {
        $headings = @('## Purpose', '## Parameters', '## Exit codes and output', '## Example', '## Validation Rules')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Match "headings: delete these heading lines.*'## Validation Rules'"
        $result.Output | Should -Not -Match 'add these heading lines'
    }

    It 'reports wrong heading capitals as extra and missing' {
        $headings = @('## Purpose', '## Parameters', '## Exit Codes and Output', '## Example')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.Output | Should -Match "headings: delete these heading lines.*'## Exit Codes and Output'"
        $result.Output | Should -Match "headings: add these heading lines.*'## Exit codes and output'"
    }

    It 'reports order-only heading faults with the exact order message' {
        $headings = @('## Purpose', '## Example', '## Parameters', '## Exit codes and output')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        $result.Output | Should -Match 'headings: use each heading exactly once, in this order:'
        $result.Output | Should -Not -Match 'delete these heading lines'
        $result.Output | Should -Not -Match 'add these heading lines'
    }

    It 'lists a duplicated extra heading only once' {
        $headings = @('## Purpose', '## Parameters', '## Exit codes and output', '## Example', '## Notes', '## Notes')
        $result = Invoke-Checker (New-OperatorPage -Headings $headings) -OperatorPage
        ([regex]::Matches($result.Output, "'## Notes'")).Count | Should -Be 1
    }

    It 'guides thin operator pages not to add headings' {
        $page = @('# plan-rotate', '## Purpose', '## Parameters', '## Exit codes and output', '## Example', 'pwsh .\plan-rotate.ps1') -join "`n"
        $result = Invoke-Checker $page -OperatorPage
        $result.Output.TrimEnd() | Should -Match 'do not add headings\.$'
    }

    It 'does not add the operator heading guidance without the switch' {
        $page = @('# plan-rotate', '## Purpose', '## Parameters', '## Exit codes and output', '## Example', 'pwsh .\plan-rotate.ps1') -join "`n"
        $result = Invoke-Checker $page
        $result.Output | Should -Not -Match 'do not add headings'
    }

    It 'reports third-level headings' {
        $page = (New-OperatorPage) -replace '```powershell\n## Fake\n```', '### Details'
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '###'
    }

    It 'reports a missing command line' {
        $result = Invoke-Checker (New-OperatorPage -ExampleCommand 'pwsh .\other-tool.ps1') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^example:'
    }

    It 'reports a missing parameters table' {
        $page = New-OperatorPage
        $page = $page -replace '(?m)^\| Name \| Type \| Default \| Meaning \|\r?\n\| --- \| --- \| --- \| --- \|\r?\n\| example-tool .*\r?\n', ''
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match "parameters: under '## Parameters' add a table"
    }

    It 'reports a table with a fifth column' {
        $page = (New-OperatorPage) -replace ' \|\r?\n\| ---', ' | Extra |`n| ---'
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^parameters:'
    }

    It 'reports a table missing the Default column' {
        $page = (New-OperatorPage) -replace '\| Name \| Type \| Default \| Meaning \|', '| Name | Type | Meaning |'
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^parameters:'
    }

    It 'accepts header cells in other capitals' {
        $page = (New-OperatorPage) -replace '\| Name \| Type \| Default \| Meaning \|', '| name | type | default | meaning |'
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'ignores a table inside a fenced block' {
        $page = New-OperatorPage
        $table = "| Name | Type | Default | Meaning |`n| --- | --- | --- | --- |`n| example-tool | string | none | Example value |"
        $fencedTable = ('```text' + "`n" + $table + "`n" + '```')
        $page = $page -replace [regex]::Escape($table), $fencedTable
        $result = Invoke-Checker $page -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^parameters:'
    }

    It 'reports a machine path with its line number' {
        $result = Invoke-Checker ((New-OperatorPage) + "`nSee C:\" + "Work\Example for details.") -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'path: line 14 has a machine path'
    }

    It 'reports a machine path inside a fenced block' {
        $fencedPath = ('```powershell' + "`nC:\Users\Example")
        $result = Invoke-Checker ((New-OperatorPage) -replace '```powershell', $fencedPath) -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match 'path: line 11 has a machine path'
    }

    It 'accepts /path/to/project' {
        $result = Invoke-Checker ((New-OperatorPage) + "`nSee /path/to/project for details.") -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'reports only one path violation when two lines have one' {
        $page = (New-OperatorPage) + "`nC:\Work\Example`nC:\Users\Example"
        $result = Invoke-Checker $page -OperatorPage
        ([regex]::Matches($result.Output, '(?m)^path:')).Count | Should -Be 1
    }

    It 'reports all broken rules together' {
        $result = Invoke-Checker (New-OperatorPage -Title '# Rotation tool' -ExampleCommand 'pwsh .\other-tool.ps1') -OperatorPage
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match '(?m)^title:'
        $result.Output | Should -Match '(?m)^example:'
    }

    It 'ignores headings inside fenced code blocks' {
        $result = Invoke-Checker (New-OperatorPage) -OperatorPage
        $result.ExitCode | Should -Be 0
    }

    It 'keeps the old behavior without the switch' {
        $result = Invoke-Checker (New-OperatorPage -Title '## wrong title')
        $result.ExitCode | Should -Be 0
    }

    It 'returns two for a missing file' {
        $missingPath = Join-Path $TestDrive 'missing.md'
        $output = & pwsh -NoProfile -File $checkerPath -Path $missingPath -OperatorPage 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
        $exitCode | Should -Be 2
    }
}
