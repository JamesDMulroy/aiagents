param(
    [Parameter(Mandatory = $true)]
    [string] $Path,

    [int] $MinChars = 1500,

    [int] $MinSections = 3,

    [switch] $OperatorPage,

    [string] $Script
)

if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    Write-Output 'doc missing'
    exit 2
}

$content = Get-Content -LiteralPath $Path -Raw
$chars = $content.Length
$sections = @(
    [regex]::Matches($content, '(?m)^## ')
).Count

if ($chars -ge $MinChars -and $sections -ge $MinSections) {
    if ($OperatorPage) {
        $base = [IO.Path]::GetFileNameWithoutExtension($Path)
        $lines = $content -split "\r?\n"
        $expectedTitle = "# $base"
        $violations = [System.Collections.Generic.List[string]]::new()

        if (-not ($lines.Count -gt 0 -and ($lines[0].TrimEnd() -ceq $expectedTitle -or $lines[0].TrimEnd() -ceq "$expectedTitle.ps1"))) {
            $foundTitle = if ($lines.Count -gt 0) { $lines[0] } else { '' }
            $violations.Add("title: the first line must be '$expectedTitle' or '$expectedTitle.ps1'; found '$foundTitle'")
        }

        $expectedHeadings = @('## Purpose', '## Parameters', '## Exit codes and output', '## Example')
        $visibleLines = [System.Collections.Generic.List[object]]::new()
        $fenced = $false
        for ($lineIndex = 0; $lineIndex -lt $lines.Count; $lineIndex++) {
            $line = $lines[$lineIndex]
            if ($line.StartsWith('```')) {
                $fenced = -not $fenced
                continue
            }
            if (-not $fenced) {
                $visibleLines.Add([pscustomobject]@{ Text = $line.TrimEnd(); Number = $lineIndex + 1 })
            }
        }

        $foundHeadings = @($visibleLines | Where-Object { $_.Text.StartsWith('## ') } | ForEach-Object Text)
        if ((@($foundHeadings) -join "`n") -cne ($expectedHeadings -join "`n")) {
            $extra = [System.Collections.Generic.List[string]]::new()
            foreach ($heading in $foundHeadings) {
                if (($expectedHeadings -cnotcontains $heading) -and -not $extra.Contains($heading)) {
                    $extra.Add($heading)
                }
            }
            $missing = @($expectedHeadings | Where-Object { $foundHeadings -cnotcontains $_ })

            if ($extra.Count -gt 0) {
                $extraText = "'" + ($extra -join "', '") + "'"
                $violations.Add("headings: delete these heading lines and keep their text as plain sentences: $extraText")
            }
            if ($missing.Count -gt 0) {
                $missingText = "'" + ($missing -join "', '") + "'"
                $violations.Add("headings: add these heading lines exactly as written: $missingText")
            }
            if ($extra.Count -eq 0 -and $missing.Count -eq 0) {
                $expectedText = "'" + ($expectedHeadings -join "', '") + "'"
                $violations.Add("headings: use each heading exactly once, in this order: $expectedText")
            }
        }

        $thirdLevel = $visibleLines | Where-Object { $_.Text.StartsWith('###') } | Select-Object -First 1
        if ($null -ne $thirdLevel) {
            $violations.Add("headings: '###' headings are not allowed (line $($thirdLevel.Number))")
        }

        $parametersHeading = $visibleLines | Where-Object { $_.Text -eq '## Parameters' } | Select-Object -First 1
        if ($null -ne $parametersHeading) {
            $parametersEnd = $visibleLines | Where-Object { $_.Number -gt $parametersHeading.Number -and $_.Text.StartsWith('## ') } | Select-Object -First 1
            $parameterRows = @($visibleLines | Where-Object {
                $_.Number -gt $parametersHeading.Number -and
                ($null -eq $parametersEnd -or $_.Number -lt $parametersEnd.Number) -and
                $_.Text.Trim().StartsWith('|')
            })
            $hasParameterHeader = $false
            $parameterHeaderNumber = $null
            foreach ($parameterRow in $parameterRows) {
                $cells = @($parameterRow.Text.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() })
                if ($cells.Count -eq 4 -and
                    $cells[0] -ieq 'Name' -and $cells[1] -ieq 'Type' -and
                    $cells[2] -ieq 'Default' -and $cells[3] -ieq 'Meaning') {
                    $hasParameterHeader = $true
                    $parameterHeaderNumber = $parameterRow.Number
                    break
                }
            }
            if (-not $hasParameterHeader) {
                $violations.Add("parameters: under '## Parameters' add a table whose first row is exactly '| Name | Type | Default | Meaning |' (four columns, no more), then one row for each parameter")
            }
            elseif (-not $Script) {
                $pageDirectory = Split-Path -Parent (Get-Item -LiteralPath $Path).FullName
                $repositoryRoot = Split-Path -Parent (Split-Path -Parent $pageDirectory)
                $Script = Join-Path (Join-Path $repositoryRoot 'bin') "$base.ps1"
            }

            if ($hasParameterHeader -and $Script -and (Test-Path -LiteralPath $Script -PathType Leaf)) {
                $tokens = $null
                $parseErrors = $null
                $scriptPath = (Get-Item -LiteralPath $Script).FullName
                $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref] $tokens, [ref] $parseErrors)
                if ($parseErrors.Count -eq 0 -and $null -ne $scriptAst.ParamBlock) {
                    $scriptNames = @($scriptAst.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
                    $separatorIndex = -1
                    for ($rowIndex = 0; $rowIndex -lt $parameterRows.Count; $rowIndex++) {
                        if ($parameterRows[$rowIndex].Number -le $parameterHeaderNumber) { continue }
                        $cells = @($parameterRows[$rowIndex].Text.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() })
                        if ($cells.Count -eq 4 -and $cells[0] -match '^[-: ]+$' -and $cells[1] -match '^[-: ]+$' -and $cells[2] -match '^[-: ]+$' -and $cells[3] -match '^[-: ]+$') {
                            $separatorIndex = $rowIndex
                            break
                        }
                    }
                    $pageNames = [System.Collections.Generic.List[string]]::new()
                    if ($separatorIndex -ge 0) {
                        for ($rowIndex = $separatorIndex + 1; $rowIndex -lt $parameterRows.Count; $rowIndex++) {
                            $cells = @($parameterRows[$rowIndex].Text.Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() })
                            $name = $cells[0].Replace('`', '') -replace '\s', '' -replace '^-', ''
                            if ($name) { $pageNames.Add($name) }
                        }
                    }
                    $missingFromScript = [System.Collections.Generic.List[string]]::new()
                    foreach ($pageName in $pageNames) {
                        if ($scriptNames -inotcontains $pageName) {
                            $missingFromScript.Add($pageName)
                        }
                    }
                    $missingFromPage = [System.Collections.Generic.List[string]]::new()
                    foreach ($scriptName in $scriptNames) {
                        if ($pageNames -inotcontains $scriptName) {
                            $missingFromPage.Add($scriptName)
                        }
                    }
                    if ($missingFromScript.Count -gt 0) {
                        $violations.Add("parameters: the table names parameters the script does not have: $($missingFromScript -join ', ')")
                    }
                    if ($missingFromPage.Count -gt 0) {
                        $violations.Add("parameters: the table leaves out these script parameters: $($missingFromPage -join ', ')")
                    }
                }
            }
        }

        $exampleLine = $visibleLines | Where-Object { $_.Text -eq '## Example' } | Select-Object -First 1
        $exampleStart = if ($null -ne $exampleLine) { $exampleLine.Number } else { $lines.Count }
        $commandText = if ($exampleStart -lt $lines.Count) { $lines[($exampleStart)..($lines.Count - 1)] -join "`n" } else { '' }
        if (-not $commandText.Contains("$base.ps1")) {
            $violations.Add("example: the Example section needs a command line that names $base.ps1")
        }

        $machinePath = $null
        for ($lineIndex = 0; $lineIndex -lt $lines.Count; $lineIndex++) {
            if ($lines[$lineIndex] -match '(?i)\b[a-z]:[\\/](work|users)[\\/]') {
                $machinePath = [pscustomobject]@{ Number = $lineIndex + 1 }
                break
            }
        }
        if ($null -ne $machinePath) {
            $violations.Add("path: line $($machinePath.Number) has a machine path; write /path/to/project instead")
        }

        if ($violations.Count -gt 0) {
            $violations | Write-Output
            exit 1
        }
    }
    Write-Output "doc ok: $chars chars, $sections sections"
    exit 0
}

Write-Output "doc too thin: $chars chars, $sections sections. It needs at least $MinChars characters and at least $MinSections heading lines that start with '## ' (two hashes and a space; '#' and '###' do not count). Describe the code in sentences; do not paste it."
if ($chars -lt $MinChars) {
    $moreChars = [math]::Ceiling(($MinChars - $chars) / 100.0) * 100 + 300
    Write-Output "add at least $moreChars more characters"
}
$sectionHeadings = [regex]::Matches($content, '(?m)^## ([^\r\n]*)(?:\r?\n|$)')
$sectionBodies = @(
    for ($sectionIndex = 0; $sectionIndex -lt $sectionHeadings.Count; $sectionIndex++) {
        $heading = $sectionHeadings[$sectionIndex]
        $bodyStart = $heading.Index + $heading.Length
        $bodyEnd = if ($sectionIndex + 1 -lt $sectionHeadings.Count) {
            $sectionHeadings[$sectionIndex + 1].Index
        } else {
            $content.Length
        }
        [pscustomobject]@{ Name = $heading.Groups[1].Value.Trim(); Chars = $bodyEnd - $bodyStart }
    }
)
if ($sectionBodies.Count -gt 0) {
    $shortestSections = $sectionBodies | Sort-Object Chars | Select-Object -First 2 | ForEach-Object {
        "$($_.Name) ($($_.Chars) chars)"
    }
    Write-Output "shortest sections: $($shortestSections -join ', ')"
}
if ($OperatorPage) {
    Write-Output 'Write more sentences under the four headings; do not add headings.'
}
exit 1
