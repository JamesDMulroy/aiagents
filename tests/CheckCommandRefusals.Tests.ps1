Describe 'Assert-CheckCommandSafe refusals' {
    BeforeAll {
        $script:CheckCommandTargetPath = (Join-Path $PSScriptRoot '..\bin\check-command.ps1' | Resolve-Path).Path

        function New-CaseDir {
            $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString())
            New-Item -ItemType Directory -Path $dir | Out-Null
            return $dir
        }

        function Invoke-CheckCommand([string] $Command, [string] $WorkDir) {
            $childPath = Join-Path $WorkDir 'child.ps1'
            $targetLiteral = $script:CheckCommandTargetPath.Replace("'", "''")
            $commandLiteral = $Command.Replace("'", "''")
            @"
. '$targetLiteral'
try {
    Assert-CheckCommandSafe '$commandLiteral'
    [Console]::Out.WriteLine('ok')
    exit 0
} catch {
    [Console]::Error.WriteLine(`$_.Exception.Message)
    exit 1
}
"@ | Set-Content -LiteralPath $childPath -Encoding utf8NoBOM

            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = (Get-Command pwsh).Source
            $psi.ArgumentList.Add('-NoProfile')
            $psi.ArgumentList.Add('-NonInteractive')
            $psi.ArgumentList.Add('-File')
            $psi.ArgumentList.Add($childPath)
            $psi.WorkingDirectory = $WorkDir
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true

            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $psi
            [void] $process.Start()
            $stdout = $process.StandardOutput.ReadToEnd()
            $stderr = $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            [pscustomobject]@{
                ExitCode = $process.ExitCode
                StdOut   = $stdout.TrimEnd("`r", "`n")
                StdErr   = $stderr.TrimEnd("`r", "`n")
            }
        }
    }

    It 'allows pwsh -File' {
        $result = Invoke-CheckCommand 'pwsh -File a.ps1' (New-CaseDir)

        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Be 'ok'
        $result.StdErr | Should -Be ''
    }

    It 'refuses visible wscript' {
        $result = Invoke-CheckCommand 'wscript a.vbs' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Be 'Refusing wscript because it opens a window; use a hidden alternative such as wscript //B.'
    }

    It 'allows wscript with //B' {
        $result = Invoke-CheckCommand 'wscript //B a.vbs' (New-CaseDir)

        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Be 'ok'
        $result.StdErr | Should -Be ''
    }

    It 'refuses iex' {
        $result = Invoke-CheckCommand 'iex foo' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Match '^Refusing iex because it evaluates a command string;'
    }

    It 'refuses wt.exe' {
        $result = Invoke-CheckCommand 'wt.exe' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Match '^Refusing wt\.exe because it opens a window;'
    }

    It 'refuses cmd start shell association' {
        $result = Invoke-CheckCommand 'cmd /c start x' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Match '^Refusing cmd\.exe /c start shell-association dispatch;'
    }

    It 'refuses script paths' {
        $result = Invoke-CheckCommand './run.ps1' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Match "^Refusing to launch './run\.ps1' by path\."
    }

    It 'refuses an unresolved dynamic command target' {
        $result = Invoke-CheckCommand '& $command foo' (New-CaseDir)

        $result.ExitCode | Should -Be 1
        $result.StdOut | Should -Be ''
        $result.StdErr | Should -Be 'Refusing an unresolved dynamic command target; use an explicit executable or interpreter command.'
    }
}
