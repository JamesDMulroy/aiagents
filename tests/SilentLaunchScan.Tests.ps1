function Test-SilentStartInfo {
    param(
        [Parameter(Mandatory)] [string] $InfoName,
        [Parameter(Mandatory)] [int] $AssignmentIndex,
        [Parameter(Mandatory)] [int] $EndIndex,
        [Parameter(Mandatory)] [object[]] $Lines
    )
    $hasCreateNoWindow = $false
    $hasUseShellExecute = $false
    for ($candidateIndex = $AssignmentIndex + 1; $candidateIndex -le $EndIndex; $candidateIndex++) {
        if ($Lines[$candidateIndex] -match '(?i)' + [regex]::Escape($InfoName) + '(?:\s*\.\s*StartInfo)?\s*\.\s*CreateNoWindow\s*=\s*\$true') { $hasCreateNoWindow = $true }
        if ($Lines[$candidateIndex] -match '(?i)' + [regex]::Escape($InfoName) + '(?:\s*\.\s*StartInfo)?\s*\.\s*UseShellExecute\s*=\s*\$false') { $hasUseShellExecute = $true }
    }
    if ($hasCreateNoWindow -and $hasUseShellExecute) { return $true }

    for ($candidateIndex = $AssignmentIndex + 1; $candidateIndex -le $EndIndex; $candidateIndex++) {
        $otherMatch = [regex]::Match($Lines[$candidateIndex], '(?i)' + [regex]::Escape($InfoName) + '\s*\.\s*StartInfo\s*=\s*(\$[A-Za-z_][\w]*)')
        if ($otherMatch.Success) {
            $otherName = $otherMatch.Groups[1].Value
            for ($otherIndex = $candidateIndex - 1; $otherIndex -ge 0; $otherIndex--) {
                if ($Lines[$otherIndex] -match [regex]::Escape($otherName) + '\s*=') {
                    if (Test-SilentStartInfo -InfoName $otherName -AssignmentIndex $otherIndex -EndIndex ($candidateIndex - 1) -Lines $Lines) { return $true }
                    break
                }
            }
        }
    }
    return $false
}
Set-Item -Path Function:\Global:Test-SilentStartInfo -Value ${function:Test-SilentStartInfo}

function Get-SilentLaunchHits {
    param(
        [Parameter(Mandatory)] [string] $Root
    )

    $scanRoots = @('bin', 'tools', 'src')
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($scanRoot in $scanRoots) {
        $folder = Join-Path $Root $scanRoot
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        $files = Get-ChildItem -LiteralPath $folder -Recurse -File |
            Where-Object { $_.Extension -in @('.ps1', '.psm1') }
        foreach ($file in $files) {
            $lines = @(Get-Content -LiteralPath $file.FullName)
            for ($lineIndex = 0; $lineIndex -lt $lines.Count; $lineIndex++) {
                $statement = $lines[$lineIndex]
                if ($statement.TrimStart().StartsWith('#')) { continue }
                $startLine = $lineIndex + 1
                while ($statement -match '`$') {
                    $statement = $statement.Substring(0, $statement.Length - 1)
                    if ($lineIndex + 1 -ge $lines.Count) { break }
                    $lineIndex++
                    $nextLine = $lines[$lineIndex]
                    if (-not $nextLine.TrimStart().StartsWith('#')) { $statement += $nextLine }
                }

                $letter = $null
                if (($statement -match '(?i)\bStart-Process\b' -or
                    $statement -match '(?i)(?<![\w''"-])saps(?=\s|$)') -and
                    $statement -notmatch '(?i)-WindowStyle\s+Hidden\b' -and
                    $statement -notmatch '(?i)-NoNewWindow\b') { $letter = 'a' }
                elseif ($statement -match '(?i)(?:\bwt\.exe\b|(?<![\w.-])wt)\s+(?:new-tab|split-pane|focus-tab|-w)\b') { $letter = 'b' }
                elseif ($statement -match '(?i)\bcmd(?:\.exe)?\s+/c\s+start\b') { $letter = 'c' }
                elseif ($statement -match '(?i)\[(?:System\.)?Diagnostics\.Process\]::Start\(') {
                    $startInfoMatch = [regex]::Match($statement, '(?i)\[(?:System\.)?Diagnostics\.Process\]::Start\(\s*(\$[A-Za-z_][\w]*)\s*\)')
                    if (-not $startInfoMatch.Success) { $letter = 'd' }
                    else {
                        $startInfoName = $startInfoMatch.Groups[1].Value
                        $assignmentIndex = $null
                        for ($candidateIndex = $lineIndex - 1; $candidateIndex -ge 0; $candidateIndex--) {
                            if ($lines[$candidateIndex] -match [regex]::Escape($startInfoName) + '\s*=') {
                                $assignmentIndex = $candidateIndex
                                break
                            }
                        }
                        if ($null -eq $assignmentIndex -or -not (Test-SilentStartInfo -InfoName $startInfoName -AssignmentIndex $assignmentIndex -EndIndex $lineIndex -Lines $lines)) { $letter = 'd' }
                    }
                }
                elseif ($statement -match '(?i)^\s*(?:\[void\]\s+|\$null\s*=\s*)?(\$[A-Za-z_][\w]*)\s*\.\s*Start\(\s*\)\s*(?:\|\s*Out-Null\s*)?$') {
                    $processName = $Matches[1]
                    $processAssignmentIndex = $null
                    for ($candidateIndex = $lineIndex - 1; $candidateIndex -ge 0; $candidateIndex--) {
                        if ($lines[$candidateIndex] -match '(?i)' + [regex]::Escape($processName) + '\s*=\s*(?:New-Object\s+(?:System\.)?Diagnostics\.Process\b|\[(?:System\.)?Diagnostics\.Process\]::new\()') {
                            $processAssignmentIndex = $candidateIndex
                            break
                        }
                    }
                    if ($null -ne $processAssignmentIndex -and -not (Test-SilentStartInfo -InfoName $processName -AssignmentIndex $processAssignmentIndex -EndIndex $lineIndex -Lines $lines)) { $letter = 'e' }
                }
                elseif ($statement -match '(?i)\b(?:Invoke-Item|Start-Process)\s+(?:"[^"]+\.(?:ps1|md|txt|json|log)"|''[^'']+\.(?:ps1|md|txt|json|log)'')\s*$') { $letter = 'e' }

                if ($null -ne $letter) {
                    $relative = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
                    $normalised = [regex]::Replace($statement, '\s+', ' ').Trim()
                    if ($normalised.Length -gt 80) { $normalised = $normalised.Substring(0, 80) }
                    [void]$hits.Add([pscustomobject]@{
                        Path = $relative
                        Line = $startLine
                        Letter = $letter
                        Statement = $normalised
                    })
                }
            }
        }
    }
    return $hits.ToArray()
}
Set-Item -Path Function:\Global:Get-SilentLaunchHits -Value ${function:Get-SilentLaunchHits}

Describe 'silent launch scan' {
    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $allowPath = Join-Path $PSScriptRoot 'fixtures/silent-launch-allow.txt'
        $allow = @(Get-Content -LiteralPath $allowPath | Where-Object { $_ -and -not $_.TrimStart().StartsWith('#') } |
            ForEach-Object {
                $entryText = ($_ -split ' # ', 2)[0].Trim()
                if ($entryText) { $entryText }
            })
        $hits = @(Get-SilentLaunchHits -Root $repoRoot)
        $hitKeys = @($hits | ForEach-Object { "$($_.Path)|$($_.Letter)|$($_.Statement)" } | Select-Object -Unique)
    }

    It 'has no hit outside the allow list' {
        $newHits = @($hits | Where-Object { "$($_.Path)|$($_.Letter)|$($_.Statement)" -notin $allow })
        $newHitText = @($newHits | ForEach-Object { "$($_.Path):$($_.Line):$($_.Letter)  $($_.Statement)" })
        $newHitText | Should -BeNullOrEmpty -Because "new hits: $($newHitText -join ', ')"
    }

    It 'has no stale allow-list entry' {
        $stale = @($allow | Where-Object { $_ -notin $hitKeys })
        $stale | Should -BeNullOrEmpty -Because "stale entries: $($stale -join ', ')"
    }

    It 'detects a bare Start-Process and ignores hidden or commented lines' {
        $sampleRoot = Join-Path $TestDrive 'silent-launch-samples'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            'Start-Process foo'
            'Start-Process foo -WindowStyle Hidden'
            '# Start-Process bar'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Path | Should -Be 'bin/sample.ps1'
        $sampleHits[0].Line | Should -Be 1
        $sampleHits[0].Letter | Should -Be 'a'
        $sampleHits[0].Statement | Should -Be 'Start-Process foo'
    }

    It 'keeps stable keys when blank lines are added before the sample' {
        $sampleRoot = Join-Path $TestDrive 'silent-launch-samples-with-blanks'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            ''
            ''
            ''
            'Start-Process foo'
            'Start-Process foo -WindowStyle Hidden'
            '# Start-Process bar'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        "$($sampleHits[0].Path)|$($sampleHits[0].Letter)|$($sampleHits[0].Statement)" |
            Should -Be 'bin/sample.ps1|a|Start-Process foo'
    }

    It 'ignores a Process Start when its start info disables windows' {
        $sampleRoot = Join-Path $TestDrive 'silent-process-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$psi = New-Object Diagnostics.ProcessStartInfo'
            '$psi.CreateNoWindow = $true'
            '$psi.UseShellExecute = $false'
            '[Diagnostics.Process]::Start($psi)'
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }

    It 'detects a Process Start when its start info does not disable windows' {
        $sampleRoot = Join-Path $TestDrive 'non-silent-process-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$psi = New-Object Diagnostics.ProcessStartInfo'
            '[Diagnostics.Process]::Start($psi)'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Letter | Should -Be 'd'
    }

    It 'checks each Process Start against its own start info' {
        $sampleRoot = Join-Path $TestDrive 'two-process-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$first = New-Object Diagnostics.ProcessStartInfo'
            '$first.CreateNoWindow = $true'
            '$first.UseShellExecute = $false'
            '[Diagnostics.Process]::Start($first)'
            '$second = New-Object Diagnostics.ProcessStartInfo'
            '[Diagnostics.Process]::Start($second)'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Line | Should -Be 6
        $sampleHits[0].Letter | Should -Be 'd'
    }

    It 'detects saps as a command and ignores its hidden form' {
        $sampleRoot = Join-Path $TestDrive 'silent-saps-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            'saps foo'
            'saps foo -WindowStyle Hidden'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Letter | Should -Be 'a'
    }

    It 'ignores saps when it is a name in a list' {
        $sampleRoot = Join-Path $TestDrive 'silent-saps-list-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            "if (`$n -in @('saps', 'start')) { }"
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }

    It 'detects a Process Start when CreateNoWindow lacks UseShellExecute false' {
        $sampleRoot = Join-Path $TestDrive 'non-silent-shell-execute-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$psi = New-Object Diagnostics.ProcessStartInfo'
            '$psi.CreateNoWindow = $true'
            '[Diagnostics.Process]::Start($psi)'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Letter | Should -Be 'd'
    }

    It 'ignores a Process Start when both shell settings are silent' {
        $sampleRoot = Join-Path $TestDrive 'silent-shell-execute-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$psi = New-Object Diagnostics.ProcessStartInfo'
            '$psi.CreateNoWindow = $true'
            '$psi.UseShellExecute = $false'
            '[Diagnostics.Process]::Start($psi)'
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }

    It 'detects an instance Process Start without silent settings' {
        $sampleRoot = Join-Path $TestDrive 'instance-process-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$process = New-Object Diagnostics.Process'
            '$process.Start()'
        )
        $sampleHits = @(Get-SilentLaunchHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 1
        $sampleHits[0].Letter | Should -Be 'e'
    }

    It 'ignores an instance Process Start when both shell settings are silent' {
        $sampleRoot = Join-Path $TestDrive 'silent-instance-process-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$process = New-Object System.Diagnostics.Process'
            '$process.StartInfo.CreateNoWindow = $true'
            '$process.StartInfo.UseShellExecute = $false'
            '$process.Start()'
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }

    It 'does not treat timer or stopwatch Start calls as process launches' {
        $sampleRoot = Join-Path $TestDrive 'non-process-start-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '[Diagnostics.Stopwatch]::StartNew()'
            '$timer = New-Object Timers.Timer'
            '$timer.Start()'
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }

    It 'ignores an instance Process Start when assigned silent start info' {
        $sampleRoot = Join-Path $TestDrive 'assigned-start-info-sample'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            '$psi = New-Object Diagnostics.ProcessStartInfo'
            '$psi.CreateNoWindow = $true'
            '$psi.UseShellExecute = $false'
            '$process = [Diagnostics.Process]::new()'
            '$process.StartInfo = $psi'
            '$process.Start()'
        )
        @(Get-SilentLaunchHits -Root $sampleRoot).Count | Should -Be 0
    }
}
