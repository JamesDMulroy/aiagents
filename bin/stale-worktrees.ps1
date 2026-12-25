[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $ListFile,

    [Parameter(Mandatory = $true)]
    [string] $Under,

    [int] $Days = 2
)

if (-not (Test-Path -LiteralPath $ListFile -PathType Leaf)) {
    Write-Output 'list missing'
    exit 2
}

$underPath = [System.IO.Path]::GetFullPath($Under)
$separator = [System.IO.Path]::DirectorySeparatorChar
$root = [System.IO.Path]::GetPathRoot($underPath)
$underPath = if ($underPath.Length -eq $root.Length) { $root } else { $underPath.TrimEnd($separator) }
$underPrefix = if ($underPath.EndsWith([string]$separator)) { $underPath } else { $underPath + $separator }
$comparison = if ($IsWindows -or $env:OS -eq 'Windows_NT' -and $PSVersionTable.PSEdition -eq 'Desktop') {
    [System.StringComparison]::OrdinalIgnoreCase
} else {
    [System.StringComparison]::Ordinal
}
$cutoff = [datetime]::Now.AddDays(-$Days)
$matches = foreach ($line in Get-Content -LiteralPath $ListFile) {
    if ($line -notmatch '^worktree\s+(.+)$') {
        continue
    }

    $path = $Matches[1].Trim()
    $fullPath = [System.IO.Path]::GetFullPath($path)
    if (-not ($fullPath.StartsWith($underPrefix, $comparison) -or
              $fullPath.Equals($underPath, $comparison))) {
        continue
    }

    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        [pscustomobject]@{ Path = $path; Age = $null; Gone = $true }
        continue
    }

    $lastWrite = [System.IO.Directory]::GetLastWriteTime($path)
    if ($lastWrite -lt $cutoff) {
        [pscustomobject]@{
            Path = $path
            Age = [math]::Floor(([datetime]::Now - $lastWrite).TotalDays)
            Gone = $false
        }
    }
}

$matches = @($matches) | Sort-Object Path
if ($matches.Count -eq 0) {
    Write-Output 'none'
    exit 0
}

foreach ($match in $matches) {
    if ($match.Gone) {
        Write-Output "$($match.Path) gone"
    } else {
        Write-Output "$($match.Path) $([int]$match.Age)d"
    }
}
