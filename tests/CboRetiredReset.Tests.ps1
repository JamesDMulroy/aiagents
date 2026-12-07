Describe 'reset-check retired cbo account' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\reset-check.ps1'
        $scriptText = Get-Content -LiteralPath $scriptPath -Raw
    }

    It 'does not mention cbo' {
        $scriptText | Should -Not -Match '\bcbo\b'
    }

    It 'parses and has exactly the supported ValidateSet values' {
        [System.Management.Automation.Language.Token[]]$tokens = $null
        [System.Management.Automation.Language.ParseError[]]$parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $scriptPath,
            [ref]$tokens,
            [ref]$parseErrors
        )

        @($parseErrors).Count | Should -Be 0
        $toParameter = @($ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.ParameterAst] -and
                    $node.Name.VariablePath.UserPath -eq 'To'
            }, $true))
        $toParameter.Count | Should -Be 1

        $validateSet = @($toParameter[0].Attributes | Where-Object {
                $_.TypeName.Name -eq 'ValidateSet'
            })
        $validateSet.Count | Should -Be 1
        (($validateSet[0].PositionalArguments | ForEach-Object Value) -join ',') | Should -Be 'cc,cf,cj,oc'
    }

    It 'keeps the remaining account mappings' {
        $scriptText | Should -Match "cj = 'codex cj'"
        $scriptText | Should -Match "cf = 'codex cf'"
        $scriptText | Should -Match "cc = 'claude sf'"
    }
}
