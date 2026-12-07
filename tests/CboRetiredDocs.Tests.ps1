Describe 'cbo is retired in the docs' {
    BeforeAll {
        $readmeLines = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../README.md')
        $routingLines = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../docs/AI-ROUTING.md')
    }

    Context 'README.md' {
        It 'has no -To cbo line' {
            $readmeLines | Should -Not -Match '-To cbo'
        }

        It 'marks every cbo line as retired' {
            $cboLines = $readmeLines | Where-Object { $_ -cmatch '\bcbo\b' }
            $cboLines | Should -Not -BeNullOrEmpty
            $cboLines | ForEach-Object { $_ | Should -Match '\bretired\b' }
        }

        It 'states that cbo is retired' {
            ($readmeLines -match 'cbo is retired') | Should -Not -BeNullOrEmpty
        }
    }

    Context 'docs/AI-ROUTING.md' {
        It 'has no -To cbo line' {
            $routingLines | Should -Not -Match '-To cbo'
        }

        It 'marks every cbo line as retired' {
            $cboLines = $routingLines | Where-Object { $_ -cmatch '\bcbo\b' }
            $cboLines | Should -Not -BeNullOrEmpty
            $cboLines | ForEach-Object { $_ | Should -Match '\bretired\b' }
        }

        It 'states that cbo is retired' {
            ($routingLines -match 'cbo is retired') | Should -Not -BeNullOrEmpty
        }

        It 'still names the active workers' {
            $routingLines -join "`n" | Should -Match '\bcj\b'
            $routingLines -join "`n" | Should -Match '\bcf\b'
            $routingLines -join "`n" | Should -Match '\boc\b'
            $routingLines -join "`n" | Should -Match '\bjimmy\b'
        }
    }
}
