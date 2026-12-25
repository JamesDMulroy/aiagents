# Placement: which piece runs on which machine

## Where the settings are
The settings that determine where a piece runs are in the file
`%LOCALAPPDATA%\AIAgents\machines.json`. If the environment variable `AIAGENTS_MACHINES` is set, the file it names is used instead.

An example setting is in `config/machines.example.json`.

### Machine settings

The file has three settings:

* `"thisMachine": "box-a"` : the id of the machine the file is on.
* `"machines": { "box-a": { "available": ["worker-a", "worker-b"] } }` : the workers that exist on that machine. No list means all workers.
* `"helpers": { "browser-review": { "machine": "box-a" } }` : a helper is something that exists on exactly one machine (a signed-in browser, a licence, a device).

## How a piece uses these settings

A piece names its worker in `to` and, when it needs one, a helper in `helper`.

* A piece with a helper is only handed to a slot of the helper's machine.
* A pinned piece whose worker is not on the machine waits.
* A piece that is routed automatically only gets a worker that is on the machine.
* No other worker is ever substituted.

## Paired work

To use a helper from work that runs on another machine, cut a second piece with `helper` set and `after` pointing at the first piece. The second piece waits and then runs on the helper's machine.

## What you see

A piece that cannot be placed stays pending. `queue.ps1 status -Queue <name>` shows the reason.

Here are the reasons:

* `helper X is not in the settings`
* `helper X is on box-a`
* `helper X is on box-a; this machine has no id (thisMachine)`
* `worker X is not on box-b`
* `no worker for this piece is on box-b`

## Code

The code is in `bin/placement.ps1`, the tests in `tests/Placement.Tests.ps1`.

## Rules

With no settings file every piece may run anywhere.
