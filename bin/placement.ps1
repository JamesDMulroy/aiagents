# Placement rules: which piece may run on which machine. Dot-source this file.
#
# All of it comes from the machines settings file (%LOCALAPPDATA%\AIAgents\machines.json, or the file named
# in env AIAGENTS_MACHINES). Nothing is built in; with no settings every piece may run anywhere.
#
#   "thisMachine": "box-a"                         the id of the machine this file is on
#   "machines": { "box-a": { "available": ["worker-a", "worker-b"] } }
#                                                  the workers that exist on that machine; no list = all of them
#   "helpers":  { "browser-review": { "machine": "box-a" } }
#                                                  a helper (a signed-in browser, a licence, a device) lives on
#                                                  exactly one machine
#
# A piece names its worker in "to" and, when it needs one, a helper in "helper". A piece that needs a helper
# is only handed to a slot of the helper's machine. To use a helper from work that runs elsewhere, cut a second
# piece with "helper" set and "after" pointing at the first: the second piece waits and runs on the helper's machine.
# A piece that cannot be placed stays pending with the reason shown by `status`; no other worker is substituted.

function Get-PlacementSettings {
    param([string]$Path)
    if (-not $Path) { $Path = $env:AIAGENTS_MACHINES }
    if (-not $Path) { $Path = Join-Path $env:LOCALAPPDATA 'AIAgents\machines.json' }
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json } catch { throw "machines settings '$Path' is not JSON" }
}

function Get-PlacementMachine {
    # The id of the machine a slot produces on: the remote machine it was started for, else this machine.
    param($Settings, [string]$Machine)
    if ($Machine) { return $Machine }
    if ($Settings -and $Settings.thisMachine) { return [string]$Settings.thisMachine }
    return ''
}

function Get-MachineWorkers {
    # The workers that are on this machine; $null when the machine has no list (every worker is allowed).
    param($Settings, [string]$MachineId)
    if (-not $Settings -or -not $MachineId -or -not $Settings.machines) { return $null }
    $mine = $Settings.machines.PSObject.Properties[$MachineId]
    if (-not $mine -or $null -eq $mine.Value.available) { return $null }
    , @($mine.Value.available | ForEach-Object { [string]$_ })
}

function Get-PlacementBlock {
    # $null when the piece may run on the machine; else the reason it may not.
    param([hashtable]$Piece, $Settings, [string]$MachineId)
    if (-not $Settings) { return $null }
    if ($Piece.helper) {
        $h = if ($Settings.helpers) { $Settings.helpers.PSObject.Properties[[string]$Piece.helper] } else { $null }
        if (-not $h -or -not $h.Value.machine) { return "helper $($Piece.helper) is not in the settings" }
        if (-not $MachineId) { return "helper $($Piece.helper) is on $($h.Value.machine); this machine has no id (thisMachine)" }
        if ([string]$h.Value.machine -ne $MachineId) { return "helper $($Piece.helper) is on $($h.Value.machine)" }
    }
    if (-not $MachineId -or -not $Settings.machines) { return $null }
    $mine = $Settings.machines.PSObject.Properties[$MachineId]
    if (-not $mine -or $null -eq $mine.Value.available) { return $null }
    # Only a piece that keeps its own worker is checked here; a routed piece gets a worker of this machine at claim.
    if ($Piece.to -and ($Piece.pin -or $Piece.run) -and [string]$Piece.to -notin @($mine.Value.available)) {
        return "worker $($Piece.to) is not on $MachineId"
    }
    return $null
}
