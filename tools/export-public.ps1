param(
    [Parameter(Mandatory)][string]$Out,
    [string]$Repo = (Split-Path $PSScriptRoot -Parent),
    [string]$Config = (Join-Path $PSScriptRoot 'public-export.config.json'),
    [string]$Report,
    [switch]$CheckOnly,
    [switch]$NoDefaults,
    [switch]$AllowNoPatterns
)

$ErrorActionPreference = 'Stop'
$repoPath = [IO.Path]::GetFullPath($Repo).TrimEnd('\', '/')
$outPath = [IO.Path]::GetFullPath($Out).TrimEnd('\', '/')
$configPath = [IO.Path]::GetFullPath($Config)
$reportPath = if ($Report) { [IO.Path]::GetFullPath($Report) } else { $null }
if ($reportPath -and ($reportPath -ieq $outPath -or $reportPath.StartsWith($outPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase))) {
    [Console]::Error.WriteLine('export-public: Report must be outside Out.')
    exit 2
}
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    [Console]::Error.WriteLine("export-public: config not found: $configPath")
    exit 2
}
try {
    $settings = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
} catch {
    [Console]::Error.WriteLine("export-public: config is not valid JSON: $configPath")
    exit 2
}
$excludePatterns = @($settings.exclude)
$privatePatterns = @($settings.privatePatterns)
$useBuiltInPatterns = $settings.useBuiltInPatterns -ne $false
# Built-in patterns are generic. Names of a person, a company or a private host are settings: put them in privatePatterns.
$defaultPatterns = [ordered]@{
    'work-folder'  = '[A-Za-z]:\\Work\\'
    'keys-folder'  = '\\[.]keys\b'
    'user-folder'  = '[A-Za-z]:\\Users\\[^\\/\s]+'
    'server-state' = '/var/lib/sf-agents'
    'house-rules'  = '(?i)\bcanon\b'
}
$ruleNames = @{}
if (-not $NoDefaults -and $useBuiltInPatterns) {
    foreach ($ruleName in $defaultPatterns.Keys) {
        if ($privatePatterns -cnotcontains $defaultPatterns[$ruleName]) { $ruleNames[$defaultPatterns[$ruleName]] = $ruleName }
        $privatePatterns = @($privatePatterns) + $defaultPatterns[$ruleName]
    }
}
# Reviewed hits are tracked in the repo and cover built-in rules only, never a configured private name.
# An entry names one file, one rule and an exact count, so a new hit in a reviewed file still stops the export.
$reviewed = @{}
$reviewedPath = Join-Path $repoPath 'tools/public-export.reviewed.json'
if (Test-Path -LiteralPath $reviewedPath -PathType Leaf) {
    try {
        foreach ($entry in @(Get-Content -LiteralPath $reviewedPath -Raw | ConvertFrom-Json)) { $reviewed["$($entry.path)|$($entry.rule)"] = [int]$entry.count }
    } catch {
        [Console]::Error.WriteLine("export-public: reviewed list is not valid JSON: $reviewedPath")
        exit 2
    }
}
if (-not $privatePatterns.Count -and (-not $NoDefaults -or -not $CheckOnly)) {
    [Console]::Error.WriteLine('export-public: no private patterns to check')
    exit 2
}
$listed = @(& git -C $repoPath ls-files)
if ($LASTEXITCODE -ne 0) { throw 'Unable to list tracked files.' }
$configRelative = $null
if ($configPath.StartsWith($repoPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    $configRelative = $configPath.Substring($repoPath.Length + 1).Replace('\', '/')
}
$kept = [Collections.Generic.List[string]]::new()
$excluded = 0
foreach ($relative in $listed) {
    $path = $relative.Replace('\', '/')
    $drop = ($configRelative -and $path -ieq $configRelative)
    foreach ($glob in $excludePatterns) { if ($path -like $glob) { $drop = $true; break } }
    if ($drop) { $excluded++ } else { $kept.Add($path) }
}
if (-not $CheckOnly) {
    if ($outPath.StartsWith($repoPath + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or $outPath -ieq $repoPath) {
        [Console]::Error.WriteLine('export-public: Out must be outside Repo.')
        exit 2
    }
    if (Test-Path -LiteralPath $outPath) {
        $existing = @(Get-ChildItem -LiteralPath $outPath -Force)
        if ($existing.Count) { [Console]::Error.WriteLine('export-public: Out must be empty.') ; exit 2 }
    } else { $null = New-Item -ItemType Directory -Path $outPath }
    foreach ($path in $kept) {
        $source = Join-Path $repoPath ($path.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $target = Join-Path $outPath ($path.Replace('/', [IO.Path]::DirectorySeparatorChar))
        $parent = Split-Path $target -Parent
        if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
        Copy-Item -LiteralPath $source -Destination $target
    }
}
$hits = 0
$hitFiles = 0
$reviewedHits = 0
foreach ($path in $kept) {
    $nameMatch = $false
    foreach ($pattern in $privatePatterns) {
        if ([regex]::IsMatch($path, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            $hits++
            $hitFiles++
            [Console]::WriteLine("PRIVATE $path 1 $pattern (file name)")
            $nameMatch = $true
            break
        }
    }
    if ($nameMatch) { continue }
    $file = if ($CheckOnly) { Join-Path $repoPath ($path.Replace('/', [IO.Path]::DirectorySeparatorChar)) } else { Join-Path $outPath ($path.Replace('/', [IO.Path]::DirectorySeparatorChar)) }
    $bytes = [IO.File]::ReadAllBytes($file)
    $utf16 = $bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))
    $probeLength = [Math]::Min(8000, $bytes.Length)
    $binary = $false
    for ($index = 0; $index -lt $probeLength; $index++) { if ($bytes[$index] -eq 0) { $binary = $true; break } }
    if ($binary -and -not $utf16) { continue }
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $content = [Text.Encoding]::Unicode.GetString($bytes, 2, $bytes.Length - 2)
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $content = [Text.Encoding]::BigEndianUnicode.GetString($bytes, 2, $bytes.Length - 2)
    } else {
        $content = [Text.Encoding]::UTF8.GetString($bytes)
    }
    foreach ($pattern in $privatePatterns) {
        $count = [regex]::Matches($content, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase).Count
        if ($count) {
            $rule = if ($pattern) { $ruleNames[$pattern] }
            if ($rule -and $reviewed["$path|$rule"] -eq $count) {
                $reviewedHits += $count
                [Console]::WriteLine("REVIEWED $path $count $rule")
                continue
            }
            $hits += $count
            $hitFiles++
            [Console]::WriteLine("PRIVATE $path $count $pattern")
            break
        }
    }
}
$reviewedNote = if ($reviewedHits) { ", $reviewedHits reviewed" } else { '' }
[Console]::WriteLine("export-public: $($kept.Count) files, $excluded excluded, $hitFiles with private names$reviewedNote")
$summary = [ordered]@{
    files = $kept.Count
    excluded = $excluded
    hitFiles = $hitFiles
    hits = $hits
    reviewed = $reviewedHits
    clean = ($hits -eq 0)
}
if ($reportPath) {
    $reportParent = Split-Path -Parent $reportPath
    if ($reportParent -and -not (Test-Path -LiteralPath $reportParent)) { $null = New-Item -ItemType Directory -Path $reportParent -Force }
    $json = $summary | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($reportPath, $json, [Text.UTF8Encoding]::new($false))
}
if ($hits) { exit 1 }
exit 0
