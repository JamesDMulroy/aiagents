BeforeAll {
    $checkerPath = Join-Path $PSScriptRoot '..\bin\doc-check.ps1'

    function New-ParameterCase {
        param(
            [string[]] $ScriptParameters = @('Name', 'Force'),
            [string[]] $PageParameters = @('Name', 'Force'),
            [string] $ScriptText,
            [switch] $CreateDefaultScript
        )

        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $bin = Join-Path $root 'bin'
        $tools = Join-Path $root 'docs\tools'
        New-Item -ItemType Directory -Path $bin, $tools -Force | Out-Null
        if (-not $PSBoundParameters.ContainsKey('ScriptText')) {
            $declarations = $ScriptParameters | ForEach-Object { '[string] ${0}' -f $_ }
            $ScriptText = "param(`n    $($declarations -join ",`n    ")`n)`n"
        }
        if ($CreateDefaultScript) {
            Set-Content -LiteralPath (Join-Path $bin 'example-tool.ps1') -Value $ScriptText -NoNewline
        }

        $rows = @('| Name | Type | Default | Meaning |', '| --- | --- | --- | --- |')
        $rows += $PageParameters | ForEach-Object { '| {0} | string | none | Example value |' -f $_ }
        $page = @(
            '# example-tool',
            '## Purpose',
            ('This operator page explains the example workflow. ' * 70),
            '## Parameters'
        ) + $rows + @(
            '## Exit codes and output',
            'The command reports its result.',
            '## Example',
            'pwsh .\example-tool.ps1'
        )
        $pagePath = Join-Path $tools 'example-tool.md'
        Set-Content -LiteralPath $pagePath -Value ($page -join "`n") -NoNewline
        return $pagePath
    }

    function Invoke-Checker {
        param([string] $PagePath, [string] $ScriptPath, [switch] $WithoutOperatorPage)
        $arguments = @('-NoProfile', '-NonInteractive', '-File', $checkerPath, '-Path', $PagePath)
        if (-not $WithoutOperatorPage) { $arguments += '-OperatorPage' }
        if ($PSBoundParameters.ContainsKey('ScriptPath')) { $arguments += @('-Script', $ScriptPath) }
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = (Get-Command pwsh -CommandType Application).Source
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($argument in $arguments) { $startInfo.ArgumentList.Add($argument) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        try {
            $null = $process.Start()
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            $process.WaitForExit()
            [pscustomobject]@{
                Output = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()
                ExitCode = $process.ExitCode
            }
        } finally {
            $process.Dispose()
        }
    }
}

Describe 'doc-check operator parameter names' {
    It 'accepts a page whose table matches the script' {
        $page = New-ParameterCase -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'accepts names written with backticks and a leading dash' {
        $page = New-ParameterCase -PageParameters @('`- Name `', '`-Force`') -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'accepts names in other capitals' {
        $page = New-ParameterCase -PageParameters @('name', 'FORCE') -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'reports an invented parameter' {
        $page = New-ParameterCase -PageParameters @('Name', 'Force', 'Extra') -CreateDefaultScript
        $result = Invoke-Checker $page
        $result.ExitCode | Should -Be 1
        $result.Output.Trim() | Should -Be 'parameters: the table names parameters the script does not have: Extra'
    }

    It 'reports an omitted parameter' {
        $page = New-ParameterCase -PageParameters @('Name') -CreateDefaultScript
        $result = Invoke-Checker $page
        $result.ExitCode | Should -Be 1
        $result.Output.Trim() | Should -Be 'parameters: the table leaves out these script parameters: Force'
    }

    It 'reports both, invented first' {
        $page = New-ParameterCase -PageParameters @('Other', 'Extra') -CreateDefaultScript
        $result = Invoke-Checker $page
        $result.ExitCode | Should -Be 1
        $messages = @($result.Output.Trim() -split '\r?\n')
        $messages.Count | Should -Be 2
        $messages[0] | Should -Be 'parameters: the table names parameters the script does not have: Other, Extra'
        $messages[1] | Should -Be 'parameters: the table leaves out these script parameters: Name, Force'
    }

    It 'skips the rule when no script file exists' {
        $page = New-ParameterCase -PageParameters @('Extra')
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'skips the rule when the script has a parse error' {
        $page = New-ParameterCase -PageParameters @('Extra') -ScriptText 'param([string]$Name' -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'uses -Script when given' {
        $page = New-ParameterCase -PageParameters @('Custom') -CreateDefaultScript
        $scriptPath = Join-Path $TestDrive 'custom.ps1'
        Set-Content -LiteralPath $scriptPath -Value 'param([string]$Custom)' -NoNewline
        $result = Invoke-Checker $page $scriptPath
        $result.ExitCode | Should -Be 0
    }

    It 'does nothing without -OperatorPage' {
        $page = New-ParameterCase -PageParameters @('Extra') -CreateDefaultScript
        $result = Invoke-Checker $page -WithoutOperatorPage
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Not -Match 'parameters:'
    }

    It 'reads only the top-level parameters and never executes the script' {
        $page = New-ParameterCase -ScriptText 'param($Name, $Force); function example-tool { param($Nested) }; throw "must not execute"' -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'skips a script with no top-level param block' {
        $page = New-ParameterCase -ScriptText 'function example-tool { param($Nested) }' -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'accepts an empty param block and an empty table' {
        $page = New-ParameterCase -ScriptText 'param()' -PageParameters @() -CreateDefaultScript
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'reports script parameters when the table has no rows' {
        $page = New-ParameterCase -PageParameters @() -CreateDefaultScript
        $result = Invoke-Checker $page
        $result.ExitCode | Should -Be 1
        $result.Output.Trim() | Should -Be 'parameters: the table leaves out these script parameters: Name, Force'
    }

    It 'skips name comparison when the four-column header is absent' {
        $page = New-ParameterCase -PageParameters @('Extra') -CreateDefaultScript
        (Get-Content -LiteralPath $page -Raw).Replace('| Name | Type | Default | Meaning |', '| Name | Type | Meaning |') | Set-Content -LiteralPath $page -NoNewline
        $result = Invoke-Checker $page
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Match "parameters: under '## Parameters'"
        $result.Output | Should -Not -Match 'table names parameters|table leaves out'
    }

    It 'ignores fenced rows and rows after the next section heading' {
        $page = New-ParameterCase -CreateDefaultScript
        $extra = '| Extra | string | none | Example value |'
        $insert = @('```text', '## Ignored heading', $extra, '```', '## Exit codes and output', $extra) -join "`n"
        (Get-Content -LiteralPath $page -Raw).Replace('## Exit codes and output', $insert) | Set-Content -LiteralPath $page -NoNewline
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }

    It 'reads rows only after the parameter header and its separator' {
        $page = New-ParameterCase -CreateDefaultScript
        $prefix = @('| --- | --- | --- | --- |', '| Extra | string | none | Example value |', '| Name | Type | Default | Meaning |') -join "`n"
        (Get-Content -LiteralPath $page -Raw).Replace('| Name | Type | Default | Meaning |', $prefix) | Set-Content -LiteralPath $page -NoNewline
        (Invoke-Checker $page).ExitCode | Should -Be 0
    }
}
