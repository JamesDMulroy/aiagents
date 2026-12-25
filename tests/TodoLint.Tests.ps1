BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot '..\tools\todo-lint.ps1'
    function Invoke-TodoLint {
        param([string]$File, [string[]]$Arguments)
        $output = & pwsh -NoProfile -NonInteractive -File $scriptPath -Todo $File @Arguments 2>&1
        [pscustomobject]@{ Output = $output -join "`n"; Code = $LASTEXITCODE }
    }
    function Write-TodoBytes {
        param([string]$File, [string]$Text, [bool]$Bom)
        [System.IO.File]::WriteAllBytes($File, [System.Text.UTF8Encoding]::new($Bom).GetBytes($Text))
    }
}

Describe 'todo-lint' {
    It 'accepts a clean list' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "### One`n**Project:** P`n**What it is:** W`n**Details:** D`n" $false
        $result = Invoke-TodoLint $file -Arguments @('-MaxBlank', '1')
        $result.Code | Should -Be 0
        $result.Output | Should -Match 'todo-lint: ok, 1 items'
    }

    It 'reports missing text with the heading line' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "### One`n**Project:** P`n**What it is:** W`n" $false
        $result = Invoke-TodoLint $file
        $result.Code | Should -Be 1
        $result.Output | Should -Match "^1: item 'One' lacks \*\*Details:\*\*"
    }

    It 'treats an empty Details value as missing' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "### One`n**Project:** P`n**What it is:** W`n**Details:**   `n" $false
        (Invoke-TodoLint $file).Output | Should -Match 'lacks \*\*Details:\*\*'
    }

    It 'reports a gap of five' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "### One`n**Project:** P`n**What it is:** W`n**Details:** D`n`n`n`n`n`n### Two`n**Project:** P`n**What it is:** W`n**Details:** D`n" $false
        $result = Invoke-TodoLint $file
        $result.Code | Should -Be 1
        $result.Output | Should -Match '5 blank lines in a row'
    }

    It 'fixes gaps while preserving one blank line and other bytes' {
        $file = Join-Path $TestDrive 'TODO.md'
        $before = "### One`r`n**Project:** P`r`n**What it is:** W`r`n**Details:** D`r`n`r`n`r`n### Two`r`n**Project:** P`r`n**What it is:** W`r`n**Details:** D`r`n"
        Write-TodoBytes $file $before $true
        $result = Invoke-TodoLint $file -Arguments @('-Fix')
        $result.Code | Should -Be 0
        $result.Output | Should -Match 'fixed 1 gaps'
        $afterText = [System.Text.UTF8Encoding]::new($true).GetString([System.IO.File]::ReadAllBytes($file))
        $afterText | Should -Be "### One`r`n**Project:** P`r`n**What it is:** W`r`n**Details:** D`r`n`r`n### Two`r`n**Project:** P`r`n**What it is:** W`r`n**Details:** D`r`n"
    }

    It 'keeps gaps in fenced code blocks' {
        $file = Join-Path $TestDrive 'TODO.md'
        $fence = '```'
        Write-TodoBytes $file ("### One`n**Project:** P`n**What it is:** W`n**Details:** D`n${fence}text`n`n`n`n${fence}`n") $false
        $result = Invoke-TodoLint $file -Arguments @('-MaxBlank', '1')
        $result.Code | Should -Be 0
    }

    It 'keeps LF endings' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "### One`n**Project:** P`n**What it is:** W`n**Details:** D`n`n`n" $false
        $null = Invoke-TodoLint $file -Arguments @('-Fix')
        ([System.Text.UTF8Encoding]::new($false).GetString([System.IO.File]::ReadAllBytes($file))) | Should -Not -Match "`r"
    }

    It 'supports custom item and required patterns' {
        $file = Join-Path $TestDrive 'TODO.md'
        Write-TodoBytes $file "## One`nName: yes`n" $false
        $result = & pwsh -NoProfile -NonInteractive -File $scriptPath -Todo $file -ItemPattern '^## ' -Require 'Name:' 2>&1
        $LASTEXITCODE | Should -Be 0
        ($result -join "`n") | Should -Match 'ok, 1 items'
    }

    It 'returns 2 for a missing file' {
        $result = Invoke-TodoLint (Join-Path $TestDrive 'absent.md')
        $result.Code | Should -Be 2
        $result.Output | Should -Match '^todo-lint: missing Todo'
    }
}
