Describe 'New-PiecePrompt' {
    BeforeAll {
        $script:TargetPath = (Join-Path $PSScriptRoot '..\bin\piece-prompt.ps1' | Resolve-Path).Path
        $script:RulesPrefix = "You are a worker doing ONE small, fully specified piece. Rules:`n- Work only in the work folder named below."
        $script:RulesLastLine = '- Finish with at most 3 lines: what you changed and the check result.'

        function Invoke-PiecePrompt([string] $Dir, [string[]] $Files, [string] $Check, [string] $ExecutionProse, [string] $Brief) {
            $caseDir = Join-Path $TestDrive ([guid]::NewGuid().ToString())
            New-Item -ItemType Directory -Path $caseDir | Out-Null
            $argsPath = Join-Path $caseDir 'args.json'
            $outPath = Join-Path $caseDir 'out.txt'
            $childPath = Join-Path $caseDir 'child.ps1'
            [pscustomobject]@{ Dir = $Dir; Files = @($Files); Check = $Check; Prose = $ExecutionProse; Brief = $Brief } |
                ConvertTo-Json | Set-Content -LiteralPath $argsPath -Encoding utf8NoBOM
            $targetLiteral = $script:TargetPath.Replace("'", "''")
            $argsLiteral = $argsPath.Replace("'", "''")
            $outLiteral = $outPath.Replace("'", "''")
            @"
. '$targetLiteral'
`$a = Get-Content -LiteralPath '$argsLiteral' -Raw | ConvertFrom-Json
`$text = New-PiecePrompt -Dir `$a.Dir -Files @(`$a.Files) -Check `$a.Check -ExecutionProse `$a.Prose -Brief `$a.Brief
[IO.File]::WriteAllText('$outLiteral', [string]`$text, [Text.UTF8Encoding]::new(`$false))
"@ | Set-Content -LiteralPath $childPath -Encoding utf8NoBOM

            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = (Get-Command pwsh).Source
            foreach ($a in @('-NoProfile', '-NonInteractive', '-File', $childPath)) { $psi.ArgumentList.Add($a) }
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $psi
            [void] $process.Start()
            [void] $process.StandardOutput.ReadToEnd()
            [void] $process.StandardError.ReadToEnd()
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) { throw "child failed with exit code $($process.ExitCode)" }
            return [IO.File]::ReadAllText($outPath)
        }
    }

    It 'builds the piece block for a folder, two files, no check and a padded brief' {
        $text = Invoke-PiecePrompt 'D:x' @('a', 'b') '' '' ' hello '

        $expectedTail = "THIS PIECE:`nWork folder: D:x`nFiles:`n  - a`n  - b`nCheck: none (prose piece: write it and stop).`n`nhello`n"
        $text.EndsWith($expectedTail, [StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'starts with the fixed rules prefix' {
        $text = Invoke-PiecePrompt 'D:x' @('a') '' '' 'b'

        $text.StartsWith($script:RulesPrefix, [StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'ends with exactly one LF' {
        $text = Invoke-PiecePrompt 'D:x' @('a') '' '' "b`n`n`n"

        $text.EndsWith("`n") | Should -BeTrue
        $text.EndsWith("`n`n") | Should -BeFalse
        $text.EndsWith("`nb`n", [StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'prints a given check on the Check line' {
        $text = Invoke-PiecePrompt 'D:x' @('a') 'run it' '' 'b'

        $text | Should -Match '(?m)^Check: run it$'
        $text | Should -Not -Match 'Check: none'
    }

    It 'places trimmed execution prose after the rules and before THIS PIECE' {
        $text = Invoke-PiecePrompt 'D:x' @('a') '' ' PROSE ' 'b'

        $text | Should -Match "(?s)$([regex]::Escape($script:RulesLastLine))`nPROSE`nTHIS PIECE:`n"
    }

    It 'leaves a blank line before THIS PIECE when there is no prose' {
        $text = Invoke-PiecePrompt 'D:x' @('a') '' '' 'b'

        $text | Should -Match "(?s)$([regex]::Escape($script:RulesLastLine))`n`nTHIS PIECE:`n"
    }
}
