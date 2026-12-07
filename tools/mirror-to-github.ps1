param([Parameter(Mandatory)][string]$Repo,[Parameter(Mandatory)][string]$Remote,[Parameter(Mandatory)][string]$KeyFile,[string]$Config=(Join-Path $PSScriptRoot 'public-export.config.json'),[switch]$Apply,[string]$Branch='main',[string]$AuthorName='mirror',[string]$AuthorEmail='mirror@example.invalid',[string]$Report)

if ([string]::IsNullOrWhiteSpace($Branch) -or $Branch.StartsWith('-')) {
    Write-Output 'bad branch name'
    exit 2
}

if (-not (Test-Path -LiteralPath $KeyFile)) {
    Write-Output "key file not found: $KeyFile"
    exit 2
}

if (Test-Path -LiteralPath $Config) {
    $settings = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
    foreach ($privatePattern in @($settings.privateRemotes)) {
        if (-not [string]::IsNullOrEmpty([string]$privatePattern) -and $Remote -match [string]$privatePattern) {
            Write-Output 'REFUSED: remote is a private host'
            exit 3
        }
    }
}

$out = Join-Path ([IO.Path]::GetTempPath()) ('mirror-' + [guid]::NewGuid().ToString())
$oldGitSshCommand = $env:GIT_SSH_COMMAND
try {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'export-public.ps1') -Repo $Repo -Out $out -Config $Config 2>&1 | ForEach-Object { Write-Output $_.ToString() }
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        exit 1
    }
    $publishedFiles = @(Get-ChildItem -LiteralPath $out -File -Recurse | Where-Object {
        $_.FullName -notmatch '[\\/]\.git([\\/]|$)'
    })
    Write-Output "FILES: $($publishedFiles.Count)"
    if ($publishedFiles.Count -eq 0) {
        Write-Output 'REFUSED: nothing to publish'
        exit 5
    }
    if (-not $Apply) {
        Write-Output "DRY-RUN: git push $Remote $Branch (from $out)"
        if (-not [string]::IsNullOrWhiteSpace($Report)) {
            $reportParent = Split-Path -Parent $Report
            if (-not [string]::IsNullOrEmpty($reportParent)) {
                $null = New-Item -ItemType Directory -Path $reportParent -Force
            }
            $reportData = [ordered]@{ remote = $Remote; branch = $Branch; files = $publishedFiles.Count; pushed = $false }
            [IO.File]::WriteAllText($Report, ($reportData | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        }
        exit 0
    }
    & git -C $out init -q -b $Branch
    & git -C $out add -A
    & git -C $out -c user.name=$AuthorName -c user.email=$AuthorEmail commit -q -m mirror
    $env:GIT_SSH_COMMAND = "ssh -i `"$KeyFile`" -o IdentitiesOnly=yes"
    & git -C $out push --force $Remote $Branch
    if ($LASTEXITCODE -eq 0) {
        Write-Output "PUSHED: $Remote $Branch"
        if (-not [string]::IsNullOrWhiteSpace($Report)) {
            $reportParent = Split-Path -Parent $Report
            if (-not [string]::IsNullOrEmpty($reportParent)) {
                $null = New-Item -ItemType Directory -Path $reportParent -Force
            }
            $reportData = [ordered]@{ remote = $Remote; branch = $Branch; files = $publishedFiles.Count; pushed = $true }
            [IO.File]::WriteAllText($Report, ($reportData | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
        }
        exit 0
    }
    Write-Output 'PUSH FAILED'
    exit 4
}
finally {
    if ($null -eq $oldGitSshCommand) {
        Remove-Item Env:GIT_SSH_COMMAND -ErrorAction SilentlyContinue
    } else {
        $env:GIT_SSH_COMMAND = $oldGitSshCommand
    }
    if (Test-Path -LiteralPath $out) {
        Remove-Item -LiteralPath $out -Recurse -Force
    }
}
