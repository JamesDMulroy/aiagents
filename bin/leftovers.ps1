<#
.SYNOPSIS
Reports leftover gate jobs, slot work, temporary AIA entries, and disk use.
.DESCRIPTION
Reads the configured folders and prints one text line or one JSON object.
.EXAMPLE
pwsh -NoProfile -File .\bin\leftovers.ps1 -Json
#>
[CmdletBinding()]
param(
    [string]$StateDir = (Join-Path $env:LOCALAPPDATA 'AIAgents'),
    [string]$SlotRoot,
    [string]$TempDir = [IO.Path]::GetTempPath(),
    [Nullable[int]]$DiskPercent = $null,
    [int]$Alert = $(if ($env:AIA_DISK_ALERT) { [int]$env:AIA_DISK_ALERT } else { 80 }),
    [string]$Name,
    [switch]$Json,
    [switch]$All,
    [string]$SshExe = 'ssh'
)

if ($All) {
    # One line for this PC, then one for every machine in machines.json that is reached over ssh.
    $worst = 0
    $own = @{ StateDir = $StateDir; TempDir = $TempDir; Alert = $Alert }
    if ($SlotRoot) { $own.SlotRoot = $SlotRoot }
    if ($Name) { $own.Name = $Name }
    if ($null -ne $DiskPercent) { $own.DiskPercent = $DiskPercent }
    $lines = @(& $PSCommandPath @own)
    $machineFile = Join-Path $StateDir 'machines.json'
    if (Test-Path -LiteralPath $machineFile -PathType Leaf) {
        $config = Get-Content -LiteralPath $machineFile -Raw | ConvertFrom-Json
        $body = Get-Content -LiteralPath $PSCommandPath -Raw
        foreach ($p in @($config.machines.PSObject.Properties)) {
            $m = $p.Value
            if (-not $m.ssh) { continue }
            $out = @()
            $options = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15') + @($m.sshOptions | Where-Object { $_ })
            if ($m.kind -eq 'linux') {
                $out = @(& $SshExe @options ([string]$m.ssh) 'sf-status --leftovers' 2>$null)
                $line = [string]($out | Where-Object { $_ -match 'disk=\d+%' } | Select-Object -First 1)
                if ($line) { $line = "machine=$($p.Name) $line" }
            } else {
                $root = ([string]$m.root).Replace("'", "''")
                $script = "& {`n$body`n} -SlotRoot '$root' -Name '$($p.Name)' -Alert $Alert`n`n"
                $out = @($script | & $SshExe @options ([string]$m.ssh) 'powershell -NoProfile -NonInteractive -Command -' 2>$null)
                $line = [string]($out | Where-Object { $_ -match '^machine=' } | Select-Object -First 1)
            }
            if (-not $line) { $line = "machine=$($p.Name) not reached" }
            $lines += $line
        }
    }
    foreach ($line in $lines) { if ($line -match 'disk=(\d+)%' -and [int]$Matches[1] -gt $worst) { $worst = [int]$Matches[1] } }
    $lines
    if ($worst -ge $Alert) { exit 1 }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($SlotRoot)) {
    $machineFile = Join-Path $StateDir 'machines.json'
    if (Test-Path -LiteralPath $machineFile -PathType Leaf) {
        $machineConfig = Get-Content -LiteralPath $machineFile -Raw | ConvertFrom-Json
        $machineName = [string]$machineConfig.thisMachine
        $entry = $machineConfig.machines.$machineName
        if (-not $entry) { $entry = $machineConfig.$machineName }
        if (-not $entry -and $machineConfig.machines) {
            $entry = @($machineConfig.machines | Where-Object { $_.name -eq $machineName })[0]
        }
        $SlotRoot = [string]$entry.root
    }
}
if (-not $Name) { $Name = $env:COMPUTERNAME }
if ($null -eq $DiskPercent) {
    $driveRoot = [IO.Path]::GetPathRoot([IO.Path]::GetFullPath($StateDir))
    $drive = [IO.DriveInfo]::new($driveRoot)
    $DiskPercent = [int](100 * ($drive.TotalSize - $drive.TotalFreeSpace) / $drive.TotalSize)
}
$gateJobs = 0
$gateRoot = Join-Path $StateDir 'remote-gate'
foreach ($machineDir in @(Get-ChildItem -LiteralPath $gateRoot -Directory -Force -ErrorAction SilentlyContinue)) {
    $gateJobs += @(Get-ChildItem -LiteralPath $machineDir.FullName -Directory -Force -ErrorAction SilentlyContinue).Count
}
$slotBase = if ($SlotRoot) { $SlotRoot } else { Join-Path $StateDir '__no-slot-root__' }
$slotJobs = @(Get-ChildItem -LiteralPath (Join-Path $slotBase 'in') -Force -ErrorAction SilentlyContinue).Count
$slotTrees = @(Get-ChildItem -LiteralPath $slotBase -Directory -Force -ErrorAction SilentlyContinue | Where-Object Name -ne 'in').Count
$tmpAia = @(Get-ChildItem -LiteralPath $TempDir -Force -ErrorAction SilentlyContinue | Where-Object Name -like 'aia-*').Count
$result = [ordered]@{ machine = $Name; disk = [int]$DiskPercent; gate_jobs = $gateJobs; slot_jobs = $slotJobs; slot_trees = $slotTrees; tmp_aia = $tmpAia }
if ($Json) { $result | ConvertTo-Json -Compress }
else { "machine=$Name disk=$($DiskPercent)% gate_jobs=$gateJobs slot_jobs=$slotJobs slot_trees=$slotTrees tmp_aia=$tmpAia" }
if ($DiskPercent -ge $Alert) { exit 1 }
