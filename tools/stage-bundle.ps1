#requires -Version 7.0
<#
.SYNOPSIS
  Stage a clean, installer-ready copy of the AIAgents toolkit into -Out, then
  prove it carries nothing personal.
.DESCRIPTION
  Copies the module (AIAgents.psd1/.psm1), src, bin, statusline and the node
  manifest (package.json / package-lock.json, for `npm ci` at install time).
  Never copies .git, node_modules, tests, docs, handoff notes or caches, and
  leaves out owner-only scripts (see $Personal). Then scans every staged file
  for personal strings (owner names, a workspace or user-profile path, a
  second-drive path, e-mail addresses, credential-shaped tokens) and for
  absolute drive paths, and fails (exit 1) on any hit. Everything the bundle
  needs is relative to the module folder or read from the environment;
  accounts come from data (src\accounts.ps1), never from code.
.EXAMPLE
  pwsh -NoProfile -File tools\stage-bundle.ps1 -Out $env:TEMP\aiagents-bundle
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Out,
    # Extra personal strings to scan for (e.g. a company or user name).
    [string[]]$Deny = @(),
    # Personal shell-alias names that must not appear as words in the bundle
    # (case-sensitive; a file extension, $variable or hyphenated name such as
    # gpt-reserve is not a hit). Generic examples use an alias such as `cw`.
    [string[]]$DenyAlias = @('cc', 'cs', 'cb', 'cca', 'cj', 'cf', 'kf', 'gpt', 'nb', 'oc', 'ocunc', 'fc', 'qcoder', 'qthink', 'qfast', 'qrfast', 'quncens', 'qmini', 'qphi', 'qvl')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

# What ships. Directories are copied recursively, minus $SkipName.
$include = @('AIAgents.psd1', 'AIAgents.psm1', 'package.json', 'package-lock.json', 'src', 'bin', 'statusline')
# Owner-only launchers: tied to one person's accounts and key files.
$Personal = @()
# The only bin scripts that ship: what the module, the status line and the app
# start, plus what those scripts start. Everything else in bin is the work
# harness (queue, gate, review, server tools) and stays out of the bundle.
# tests/test_tw_stage_bundle_manifest.py fails when a shipped file starts a
# bin script that is missing here.
$BinShip = @(
    'aipwsh-admin.ps1', 'aipwsh-init.ps1', 'aipwsh-profiles.ps1', 'aipwsh.ps1',
    'claude-statusline.pyw', 'codex-launch.ps1', 'console-inject.py',
    'footer-feed.ps1', 'footer-view.cjs', 'hidden-worker.pyw', 'open-aipwsh.pyw',
    'opencode-session-line.py', 'terminal-host.cjs'
)
$SkipName = '^(\.git|node_modules|__pycache__|\.vscode|\.tmp)$|\.(bak|tmp|log|pyc)$|\.bak-'

$out = [IO.Path]::GetFullPath($Out)
if (Test-Path -LiteralPath $out) {
    if (@(Get-ChildItem -LiteralPath $out -Force).Count) { throw "Output folder is not empty: $out" }
} else { New-Item -ItemType Directory -Path $out | Out-Null }

$copied = [System.Collections.Generic.List[string]]::new()
foreach ($item in $include) {
    $src = Join-Path $root $item
    if (-not (Test-Path -LiteralPath $src)) { continue }
    $files = if (Test-Path -LiteralPath $src -PathType Container) { @(Get-ChildItem -LiteralPath $src -File -Recurse -Force) } else { @(Get-Item -LiteralPath $src) }
    foreach ($f in $files) {
        $rel = [IO.Path]::GetRelativePath($root, $f.FullName)
        if ($Personal -contains $rel) { continue }
        if ($item -eq 'bin' -and $BinShip -notcontains $f.Name) { continue }
        if (@($rel -split '[\\/]' | Where-Object { $_ -match $SkipName }).Count) { continue }
        $dest = Join-Path $out $rel
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
        Copy-Item -LiteralPath $f.FullName -Destination $dest
        $copied.Add($rel)
    }
}

# Personal / machine-specific patterns. Built from pieces so this script does
# not match itself if it is ever scanned.
$user = [regex]::Escape("$env:USERNAME")
$checks = [ordered]@{
    'owner name'        = '(?i)\b(' + (@('ja' + 'mes', 'bin' + 'ho', 'summit' + 'flux') + @($Deny | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    'workspace path'    = '(?i)[a-z]:[\\/]+wo' + 'rk\b'
    'user profile path' = '(?i)[a-z]:[\\/]+users[\\/]+(?!public\b)[^\\/\s''"]+'
    'second drive path' = '(?i)\b[d-z]:[\\/]'
    'absolute path'     = '(?i)(?<![a-z0-9])[a-z]:[\\/]+[a-z]'
    'e-mail address'    = '(?i)\b[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}\b'
    'token'             = '(sk-ant-[A-Za-z0-9_-]{8,}|sk-[A-Za-z0-9]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|xox[abpr]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}|(?i:bearer\s+[a-z0-9._-]{20,}))'
}
if ($DenyAlias) { $checks['personal alias'] = '(?<![\w.$-])(' + (($DenyAlias | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?![\w-])' }
if ($user -and "$env:USERNAME".Length -ge 3) { $checks['login name'] = '(?i)\b' + $user + '\b' }

$hits = [System.Collections.Generic.List[object]]::new()
foreach ($rel in $copied) {
    $path = Join-Path $out $rel
    $n = 0
    foreach ($line in [IO.File]::ReadLines($path)) {
        $n++
        foreach ($k in $checks.Keys) {
            $m = [regex]::Match($line, $checks[$k])
            if ($m.Success) { $hits.Add([pscustomobject]@{ File = $rel; Line = $n; Check = $k; Match = $m.Value }) }
        }
    }
}

[pscustomobject]@{
    Out    = $out
    Files  = $copied.Count
    Skipped = @($Personal)
    Checks = @($checks.Keys)
    Hits   = $hits.Count
} | Format-List | Out-String | Write-Output
if ($hits.Count) {
    $hits | Format-Table -AutoSize | Out-String -Width 220 | Write-Output
    Write-Error "stage-bundle: $($hits.Count) personal or machine-specific string(s) in the staged bundle." -ErrorAction Continue
    exit 1
}
Write-Output 'stage-bundle: clean - no personal strings, no absolute paths.'
