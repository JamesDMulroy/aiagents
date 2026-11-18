#requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}$')][string]$TabToken, [switch]$Once)

$ErrorActionPreference = 'Stop'
try {
    $manifest = Join-Path (Split-Path -Parent $PSScriptRoot) 'AIAgents.psd1'
    Import-Module $manifest -DisableNameChecking -Global -ErrorAction Stop

    # The matching shell and this pane are siblings created by the same wt.exe
    # command. The random token keeps simultaneous launches from crossing streams.
    while ($true) {
        $owner = Get-CimInstance Win32_Process -Filter "Name = 'pwsh.exe'" |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'aipwsh-init\.ps1' -and $_.CommandLine -match "-TabToken $TabToken(?:\s|$)" } |
            Select-Object -First 1
        if ($owner) { break }
        Start-Sleep -Milliseconds 250
    }
    Show-AiPanel -TabPid $owner.ProcessId -ExitWithTab -Mode Log -Once:$Once
} catch {
    $log = Join-Path $env:LOCALAPPDATA 'AIAgents\launch-errors.log'
    $dir = Split-Path -Parent $log
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Add-Content -LiteralPath $log -Value "`n$TabToken panel error: $($_ | Out-String)" -Encoding utf8
    Write-Error "AI footer failed; see $log"
    exit 1
}
