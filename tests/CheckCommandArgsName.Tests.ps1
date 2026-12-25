Describe 'check-command naming and behavior' {
    It 'has no parse errors and no forbidden assignment targets or parameters' {
        $scriptPath = [System.IO.Path]::GetFullPath((Join-Path (Get-Location) 'bin\check-command.ps1'))
        $source = Get-Content -LiteralPath $scriptPath -Raw
        $tokens = $null
        $parseErrors = $null
        $scriptAst = [System.Management.Automation.Language.Parser]::ParseInput(
            $source,
            [ref]$tokens,
            [ref]$parseErrors
        )
        $forbiddenNames = @('args', 'input', 'pid', 'host', 'error')

        @($parseErrors) | Should -HaveCount 0

        $forbiddenParameters = @(
            $scriptAst.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.ParameterAst]
            }, $true) |
                Where-Object { $_.Name.VariablePath.UserPath -in $forbiddenNames }
        )
        $forbiddenParameters | Should -HaveCount 0

        $forbiddenAssignments = @(
            $scriptAst.FindAll({ param($node)
                $node -is [System.Management.Automation.Language.AssignmentStatementAst]
            }, $true) |
                ForEach-Object { $_.Left } |
                Where-Object {
                    $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $_.VariablePath.UserPath -in $forbiddenNames
                }
        )
        $forbiddenAssignments | Should -HaveCount 0
    }

    It 'retains accepted and refused command exit codes and behavior' {
        $scriptPath = [System.IO.Path]::GetFullPath((Join-Path (Get-Location) 'bin\check-command.ps1'))
        $quotedScriptPath = $scriptPath.Replace("'", "''")
        $acceptedCommand = "& { . '$quotedScriptPath'; Assert-CheckCommandSafe 'pwsh -NoLogo'; exit 0 }"
        $acceptedOutput = (& pwsh -NoProfile -NonInteractive -Command $acceptedCommand 2>&1 | Out-String)
        $acceptedExitCode = $LASTEXITCODE

        $refusedCommand = "& { . '$quotedScriptPath'; try { Assert-CheckCommandSafe 'start-process data.txt'; exit 0 } catch { `$_.Exception.Message; exit 1 } }"
        $refusedOutput = (& pwsh -NoProfile -NonInteractive -Command $refusedCommand 2>&1 | Out-String)
        $refusedExitCode = $LASTEXITCODE

        $acceptedExitCode | Should -Be 0
        $acceptedOutput.Trim() | Should -Be ''
        $refusedExitCode | Should -Be 1
        $refusedOutput | Should -Match "Refusing start-process because it can launch a script or data file"
    }
}
