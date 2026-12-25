# placement

## Purpose

This file defines PowerShell functions for deciding where a piece may run. It reads placement settings from JSON, identifies the machine for a slot, lists workers available on that machine, and reports whether a piece is blocked. The file is intended to be dot-sourced, so its functions become available to the caller without starting a placement operation by themselves. With no settings file, the settings lookup returns null and the placement checks do not impose a machine or worker restriction.

An operator runs these functions when a piece names a worker, needs a helper, or must be routed to a particular machine. Settings come from the path supplied to Get-PlacementSettings, from the AIAGENTS_MACHINES environment variable when no path is supplied, or from the local application data path AIAgents\machines.json when neither is supplied. A piece with a helper is checked against that helper's configured machine. A piece that cannot be placed remains pending in the caller, with the reason returned by Get-PlacementBlock.

## Parameters

| name | type | default | meaning |
|---|---|---|---|
| Path | string | empty | Optional settings-file path. If empty, the function checks AIAGENTS_MACHINES and then the local application data AIAgents\machines.json path. |
| Settings | object | empty | Placement settings object used to identify a machine or inspect machine and helper definitions. |
| Machine | string | empty | Explicit machine identifier for Get-PlacementMachine; if empty, the function uses Settings.thisMachine when present, then returns an empty string. |
| Settings | object | empty | Placement settings object used to find the workers listed for a machine. |
| MachineId | string | empty | Machine identifier whose available workers are requested or whose placement rules are checked. |
| Piece | hashtable | none | Piece description inspected for helper, to, pin, and run properties. |
| Settings | object | empty | Placement settings object containing helper and machine definitions. |
| MachineId | string | empty | Machine on which the piece is being evaluated. |

## Exit codes and output

The file contains no explicit exit statement and does not define its own numeric exit-code table. It defines functions for a caller, so the caller determines how any returned value or terminating error affects its process. Get-PlacementSettings returns the parsed JSON object when the path exists, returns null when the path does not exist, and throws an error when the file content is not JSON. The error text is `machines settings 'PATH' is not JSON`, with PATH replaced by the supplied path.

Get-PlacementMachine returns the explicit Machine value, otherwise Settings.thisMachine when that property exists, otherwise an empty string. Get-MachineWorkers returns null when settings, a machine identifier, or the machines collection is absent, when the machine has no entry, or when its entry has no available list. For an available list, it returns each item converted to a string.

Get-PlacementBlock returns null when settings are absent or the piece is allowed. For an unknown helper it returns `helper NAME is not in the settings`. For a helper without a machine identifier it returns `helper NAME is on MACHINE; this machine has no id (thisMachine)`. For a helper on another machine it returns `helper NAME is on MACHINE`. When a configured machine has an available list and a pinned or running piece names a worker not in that list, it returns `worker NAME is not on MACHINE`. A machine without an available list permits the worker check.

## Example

`.\bin\placement.ps1; $settings = Get-PlacementSettings -Path .\tmp\machines.json; Get-PlacementMachine -Settings $settings`

This prints the configured `thisMachine` value when the JSON file has one. If the settings object has no `thisMachine`, the command prints an empty string. The command does not print a placement reason because it calls Get-PlacementMachine rather than Get-PlacementBlock.
