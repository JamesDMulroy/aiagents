#requires -Version 7.0
Describe 'queue validation helpers' {
    BeforeAll {
        $queuePath = Join-Path $PSScriptRoot '..\bin\queue.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($queuePath, [ref]$tokens, [ref]$errors)
        foreach ($name in 'Resolve-Queue', 'Find-State', 'Add-Piece') {
            $functionAst = $ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
                }, $true)
            if (-not $functionAst) { throw "$name was not found in bin/queue.ps1." }
            . ([scriptblock]::Create($functionAst.Extent.Text))
        }
    }

    It 'rejects a piece with an invalid item id' {
        { Add-Piece @{ id = 'good-id'; itemId = 'bad/id'; run = 'do-work' } } | Should -Throw 'itemId must be a canonical identifier: letters and digits followed by letters, digits, ., _, or -'
    }

    It 'rejects a piece without a run or gate fields' {
        { Add-Piece @{ id = 'good-id'; itemId = 'item-1' } } | Should -Throw "piece 'good-id' needs Run, or Dir + Files + BriefFile for the gate"
    }

    It 'rejects an unsafe check command' {
        { Add-Piece @{ id = 'good-id'; itemId = 'item-1'; check = 'echo $bad'; dir = $PSScriptRoot; files = @('x'); briefFile = $PSCommandPath } } | Should -Throw "piece 'good-id': unsafe check command: Cannot bind argument to parameter 'Path' because it is an empty string."
    }

    It 'rejects an invalid piece id with the validation message' {
        { Add-Piece @{ id = 'bad/id' } } | Should -Throw "bad id 'bad/id': letters, digits, . _ - only"
    }
}
