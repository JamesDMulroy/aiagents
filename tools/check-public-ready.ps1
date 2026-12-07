param(
    [Parameter(Mandatory, Position = 0)]
    [Alias('Repo')]
    [string[]]$Repos,
    [switch]$LiteralRepos,
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$AdditionalRepos,
    [string]$Config = (Join-Path $PSScriptRoot 'public-export.config.json')
)

$failed = $false
$exportScript = Join-Path $PSScriptRoot 'export-public.ps1'

$rawRepos = @($Repos) + @($AdditionalRepos)
if (-not $LiteralRepos -and @($Repos).Count -eq 1) {
    $rawRepos = @($Repos[0] -split ',') + @($AdditionalRepos)
}
$repoList = @($rawRepos | ForEach-Object { $_.Trim() } | Where-Object { $_ })

foreach ($repo in $repoList) {
    & git -C $repo rev-parse --git-dir *> $null
    $gitExit = $LASTEXITCODE
    if ($gitExit -ne 0) {
        Write-Output "FAIL $repo not a git repo"
        $failed = $true
        continue
    }

    $outPath = Join-Path ([IO.Path]::GetTempPath()) ("public-ready-" + [Guid]::NewGuid().ToString('N'))
    try {
        $gateOutput = @(& pwsh -NoProfile -File $exportScript -Repo $repo -Out $outPath -Config $Config -CheckOnly 2>&1 | ForEach-Object { $_.ToString() })
        $gateExit = $LASTEXITCODE
        if ($gateExit -eq 0) {
            Write-Output "OK $repo"
        } else {
            Write-Output "FAIL $repo"
            $privateLines = @($gateOutput | Where-Object { $_ -match '^\s*PRIVATE\b' })
            if ($privateLines.Count -gt 0) {
                foreach ($gateLine in $privateLines) {
                    Write-Output ("  " + $gateLine)
                }
            } else {
                Write-Output "  export failed (exit $gateExit) without a finding:"
                $diagnosticLines = @($gateOutput | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 5)
                foreach ($gateLine in $diagnosticLines) {
                    $displayLine = $gateLine
                    if ($displayLine.Length -gt 300) { $displayLine = $displayLine.Substring(0, 300) }
                    Write-Output ("  " + $displayLine)
                }
            }
            $failed = $true
        }
    } finally {
        if (Test-Path -LiteralPath $outPath) {
            Remove-Item -LiteralPath $outPath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

if ($failed) {
    exit 1
}
exit 0
