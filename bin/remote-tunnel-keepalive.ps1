# Lets the server reach the second PC through a reverse tunnel.
# Stop: unregister the scheduled task, then stop this process by its PID.
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')
$tunnelServer = Get-AiSetting -Name 'tunnelServer' -Default ''
$remoteHostLink = Get-AiSetting -Name 'remoteHostLink' -Default ''
if (-not $tunnelServer) { Write-Output 'Required setting tunnelServer is empty; see docs/SETTINGS.md'; exit 2 }
if (-not $remoteHostLink) { Write-Output 'Required setting remoteHostLink is empty; see docs/SETTINGS.md'; exit 2 }
while ($true) {
  & ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -R 2222:${remoteHostLink}:22 $tunnelServer
  Start-Sleep -Seconds 15
}
