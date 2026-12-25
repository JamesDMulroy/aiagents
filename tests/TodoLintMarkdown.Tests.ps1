Describe 'Markdown fence handling' {
    BeforeAll {
        $tool = Join-Path $PSScriptRoot '../tools/todo-lint.ps1'
        $testFile = Join-Path $TestDrive 'todo.md'
    }
    It 'ignores fenced headings and counts only actual cards' {
        @'
~~~~ markdown
## Fake example
~~~
## Still fenced
~~~~
## P1 — Actual item
**Details:** fixture
'@ | Set-Content $testFile
        $output = & pwsh -NoProfile -NonInteractive -File $tool -Todo $testFile -ItemPattern '^## ' -Require '**Details:**'
        $LASTEXITCODE | Should -Be 0
        $output | Should -Match 'ok, 1 items'
    }
    It 'does not accept a fenced required field on an actual card' {
        @'
## P1 — Actual item
```` markdown
**Details:** fixture
````
'@ | Set-Content $testFile
        $output = & pwsh -NoProfile -NonInteractive -File $tool -Todo $testFile -ItemPattern '^## ' -Require '**Details:**'
        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'lacks'
    }
}
