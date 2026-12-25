function Get-SilentTaskHits {
    param(
        [Parameter(Mandatory)] [string] $Root
    )
    $scanRoots = @('bin', 'src', 'tools', 'lib')
    $hits = [System.Collections.Generic.List[object]]::new()
    foreach ($scanRoot in $scanRoots) {
        $folder = Join-Path $Root $scanRoot
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) { continue }
        $files = Get-ChildItem -LiteralPath $folder -Recurse -File |
            Where-Object { $_.Extension -in @('.ps1', '.psm1') }
        foreach ($file in $files) {
            $lines = @(Get-Content -LiteralPath $file.FullName)
            for ($lineIndex = 0; $lineIndex -lt $lines.Count; $lineIndex++) {
                $lineText = $lines[$lineIndex]
                if ($lineText.TrimStart().StartsWith('#')) { continue }
                $letter = $null
                if ($lineText -match '(?i)\bNew-ScheduledTaskAction\b' -and
                    $lineText -match '(?i)-Execute\s+["'']?(?:powershell|pwsh|cmd)(?:\.exe)?\b' -and
                    -not (($lines[$lineIndex..([Math]::Min($lineIndex + 3, $lines.Count - 1))] -join "`n") -match '(?i)-WindowStyle\s+Hidden\b|\bwscript(?:\.exe)?\b')) {
                    $letter = 'a'
                }
                elseif ($lineText -match '(?i)\bschtasks(?:\.exe)?\b.*?/create\b.*?/tr\b.*?(?:powershell|pwsh|cmd)(?:\.exe)?\b' -and
                    $lineText -notmatch '(?i)-WindowStyle\s+Hidden\b|\bwscript(?:\.exe)?\b') {
                    $letter = 'b'
                }
                if ($null -ne $letter) {
                    $relative = [IO.Path]::GetRelativePath($Root, $file.FullName).Replace('\', '/')
                    $normalised = [regex]::Replace($lineText, '\s+', ' ').Trim()
                    if ($normalised.Length -gt 80) { $normalised = $normalised.Substring(0, 80) }
                    [void]$hits.Add([pscustomobject]@{
                        Path = $relative
                        Line = $lineIndex + 1
                        Letter = $letter
                        Statement = $normalised
                    })
                }
            }
        }
    }
    return $hits.ToArray()
}
Set-Item -Path Function:\Global:Get-SilentTaskHits -Value ${function:Get-SilentTaskHits}

Describe 'silent task scan' {
    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $allowPath = Join-Path $PSScriptRoot 'fixtures/silent-task-allow.txt'
        $allow = @(Get-Content -LiteralPath $allowPath | Where-Object { $_ -and -not $_.TrimStart().StartsWith('#') } |
            ForEach-Object {
                $entryText = ($_ -split ' # ', 2)[0].Trim()
                if ($entryText) { $entryText }
            })
        $hits = @(Get-SilentTaskHits -Root $repoRoot)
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

    It 'detects bare task shells and ignores hidden, wscript, or commented lines' {
        $sampleRoot = Join-Path $TestDrive 'silent-task-samples'
        New-Item -ItemType Directory -Path (Join-Path $sampleRoot 'bin') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $sampleRoot 'bin/sample.ps1') -Value @(
            'schtasks /create /tn demo /tr powershell.exe'
            'schtasks /create /tn demo /tr wscript.exe //B run-hidden.vbs'
            'New-ScheduledTaskAction -Execute powershell.exe -WindowStyle Hidden'
            '# New-ScheduledTaskAction -Execute powershell.exe'
            "New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-File x.ps1'"
        )
        $sampleHits = @(Get-SilentTaskHits -Root $sampleRoot)
        $sampleHits.Count | Should -Be 2
        $sampleHits[0].Letter | Should -Be 'b'
        $sampleHits[1].Letter | Should -Be 'a'
    }
}
