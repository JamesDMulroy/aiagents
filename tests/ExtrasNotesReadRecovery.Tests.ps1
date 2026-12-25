BeforeAll {
    $source = Join-Path $PSScriptRoot '../src/extras.ps1'
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw 'Fixture source could not be parsed' }
    $script:pure = $ast.Find({ param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -ceq 'Get-AiNote'
    }, $true)
    if (-not $script:pure) { throw 'Expected function not found' }
}

Describe 'Synthetic unreadable notes' {
    It 'reports malformed content without consuming its exact bytes' {
        . ([scriptblock]::Create($script:pure.Extent.Text))
        $script:AiNotesFile = Join-Path $TestDrive 'notes.json'
        $script:AiNotesMutexName = 'NotesFixture-' + [guid]::NewGuid()
        [IO.File]::WriteAllText($script:AiNotesFile, '[{"text":"未完"')
        $before = [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AiNotesFile))
        (Get-AiNote -Json | ConvertFrom-Json).error | Should -Match 'preserved'
        { Get-AiNote -ErrorAction Stop } | Should -Throw '*preserved*'
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:AiNotesFile)) |
            Should -BeExactly $before
    }
}
