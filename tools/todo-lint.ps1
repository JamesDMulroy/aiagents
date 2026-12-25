param(
    [string]$Todo = $env:AIA_TODO_FILE,
    [string]$ItemPattern = $env:AIA_TODO_LINT_ITEM,
    [string]$Require = $env:AIA_TODO_LINT_REQUIRE,
    [int]$MaxBlank = $(if ($null -ne $env:AIA_TODO_LINT_MAX_BLANK -and $env:AIA_TODO_LINT_MAX_BLANK -ne '') { [int]$env:AIA_TODO_LINT_MAX_BLANK } else { 1 }),
    [switch]$Fix
)

if ([string]::IsNullOrEmpty($ItemPattern)) { $ItemPattern = '^### ' }
if ([string]::IsNullOrEmpty($Require)) { $Require = '**Project:**,**What it is:**,**Details:**' }

if ([string]::IsNullOrEmpty($Todo) -or -not [System.IO.File]::Exists($Todo)) {
    Write-Output 'todo-lint: missing Todo'
    exit 2
}

function Get-TodoState {
    param([string[]]$Lines, [string]$Pattern, [string[]]$Required, [int]$BlankLimit)

    $faults = [System.Collections.Generic.List[object]]::new()
    $gapRuns = [System.Collections.Generic.List[object]]::new()
    $fenceChar = ""
    $fenceLength = 0
    $ignored = [bool[]]::new($Lines.Count)
    $blankStart = 0
    $blankCount = 0

    for ($index = 0; $index -lt $Lines.Count; $index++) {
        $line = $Lines[$index]
        $ignored[$index] = $fenceLength -gt 0
        if ($line -match '^ {0,3}(?<marker>`{3,}|~{3,})(?<rest>.*)$') {
            $marker = $Matches.marker
            $rest = $Matches.rest
            if ($fenceLength -eq 0 -and ($marker[0] -eq '~' -or -not $rest.Contains('`'))) {
                $fenceChar = $marker[0]
                $fenceLength = $marker.Length
                $ignored[$index] = $true
            } elseif ($fenceLength -gt 0 -and $marker[0] -eq $fenceChar -and
                      $marker.Length -ge $fenceLength -and $rest.Trim() -eq '') {
                $fenceLength = 0
            }
        }
        $isBlank = $line -match '^[ \t]*$'
        if ($isBlank -and -not $ignored[$index]) {
            if ($blankCount -eq 0) { $blankStart = $index + 1 }
            $blankCount++
        } elseif ($blankCount -gt 0) {
            if ($blankCount -gt $BlankLimit) {
                $gapRuns.Add([pscustomobject]@{ Start = $blankStart; Count = $blankCount })
                $faults.Add([pscustomobject]@{ Line = $blankStart; Text = "$blankCount blank lines in a row" })
            }
            $blankCount = 0
        }
    }
    if ($blankCount -gt $BlankLimit) {
        $gapRuns.Add([pscustomobject]@{ Start = $blankStart; Count = $blankCount })
        $faults.Add([pscustomobject]@{ Line = $blankStart; Text = "$blankCount blank lines in a row" })
    }

    $items = [System.Collections.Generic.List[object]]::new()
    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($ignored[$index]) { continue }
        $match = [regex]::Match($Lines[$index], $Pattern)
        if ($match.Success) {
            $heading = $Lines[$index].Substring($match.Length).Trim()
            $items.Add([pscustomobject]@{ Line = $index + 1; Heading = $heading; Start = $index + 1 })
        }
    }
    for ($itemIndex = 0; $itemIndex -lt $items.Count; $itemIndex++) {
        $item = $items[$itemIndex]
        $end = if ($itemIndex + 1 -lt $items.Count) { $items[$itemIndex + 1].Start } else { $Lines.Count }
        for ($requiredIndex = 0; $requiredIndex -lt $Required.Count; $requiredIndex++) {
            $requiredText = $Required[$requiredIndex].Trim()
            if ($requiredText -eq '') { continue }
            $found = $false
            for ($lineIndex = $item.Start; $lineIndex -lt $end; $lineIndex++) {
                if ($ignored[$lineIndex]) { continue }
                $requiredMatch = [regex]::Match($Lines[$lineIndex], [regex]::Escape($requiredText) + '\s*\S')
                if ($requiredMatch.Success) { $found = $true; break }
            }
            if (-not $found) {
                $faults.Add([pscustomobject]@{ Line = $item.Line; Text = "item '$($item.Heading)' lacks $requiredText" })
            }
        }
    }
    [pscustomobject]@{ Faults = $faults; GapRuns = $gapRuns; Items = $items }
}

$bytes = [System.IO.File]::ReadAllBytes($Todo)
$hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
$text = [System.Text.UTF8Encoding]::new($false).GetString($(if ($hasBom) { $bytes[3..($bytes.Length - 1)] } else { $bytes }))
$newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
$lines = $text -split '\r?\n'
$requiredList = $Require -split ','
$state = Get-TodoState -Lines $lines -Pattern $ItemPattern -Required $requiredList -BlankLimit $MaxBlank

if ($Fix -and $state.GapRuns.Count -gt 0) {
    $fixedLines = [System.Collections.Generic.List[string]]::new()
    $runIndex = 0
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($runIndex -lt $state.GapRuns.Count -and $index + 1 -eq $state.GapRuns[$runIndex].Start) {
            for ($keep = 0; $keep -lt [Math]::Max(0, $MaxBlank); $keep++) { $fixedLines.Add('') }
            $index += $state.GapRuns[$runIndex].Count - 1
            $runIndex++
        } else {
            $fixedLines.Add($lines[$index])
        }
    }
    $newText = [string]::Join($newline, $fixedLines)
    $newBytes = [System.Text.UTF8Encoding]::new($hasBom).GetBytes($newText)
    [System.IO.File]::WriteAllBytes($Todo, $newBytes)
    Write-Output "todo-lint: fixed $($state.GapRuns.Count) gaps"
    $lines = $newText -split '\r?\n'
    $state = Get-TodoState -Lines $lines -Pattern $ItemPattern -Required $requiredList -BlankLimit $MaxBlank
}

foreach ($fault in ($state.Faults | Sort-Object Line)) {
    Write-Output "$($fault.Line): $($fault.Text)"
}
if ($state.Faults.Count -gt 0) { exit 1 }
Write-Output "todo-lint: ok, $($state.Items.Count) items"
exit 0
