#requires -Version 7.0

Describe 'aipwsh-init input handling' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\aipwsh-init.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $path, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw 'bin/aipwsh-init.ps1 did not parse.' }

        $script:launchB64Statement = $ast.Find({ param($node)
            $node -is [System.Management.Automation.Language.IfStatementAst] -and
            $node.Extent.Text -match '\$LaunchB64'
        }, $true).Extent.Text
        $script:wtId = '^\{?[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}?$'
    }

    It 'decodes a plain base64 launch value as UTF-8' {
        $LaunchB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('Write-Output plain'))
        $Launch = $null
        . ([scriptblock]::Create($script:launchB64Statement))

        $Launch | Should -Be 'Write-Output plain'
    }

    It 'leaves launch empty when the input is empty' {
        $LaunchB64 = ''
        $Launch = $null
        . ([scriptblock]::Create($script:launchB64Statement))

        $Launch | Should -BeNullOrEmpty
    }

    It 'accepts the boundary UUID forms shown by the initializer pattern' {
        '00000000-0000-0000-0000-000000000000',
        '{FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF}' | ForEach-Object {
            $_ -match $script:wtId | Should -BeTrue
        }
    }

    It 'rejects a bad UUID input' {
        'not-a-session-id' -match $script:wtId | Should -BeFalse
    }
}
