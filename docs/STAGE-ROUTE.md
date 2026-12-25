## Purpose

`stage-route.ps1` chooses the worker, model, and effort for one stage of a
piece of work. It reads the choice from a settings file. The table is a file
because the same work always goes to the same worker, and one place shows who
does what.

## Parameters

- `-Stage` — the stage to route: `production`, `qc`, `push`, or `verify`.
- `-Kind` — the kind of work, such as `code`, `test`, or `doc`.
- `-ConfigPath` — the settings JSON file.
- `-Out` — optional worker names separated by commas; these workers have no
  quota left.
- `-Not` — optional worker names separated by commas; these workers are barred
  from this stage.

## Settings

The settings file has a `stageRoutes` object. It has one property for each
stage. Each stage has one property for each kind and may have a `default`.
Each kind or default is an array of routes in order of preference. A route has
`worker`, `model`, and `effort` properties. `effort` is text.

```json
{
  "stageRoutes": {
    "production": {
      "code": [
        {"worker":"worker-a","model":"model-a","effort":"steady"},
        {"worker":"worker-b","model":"model-a","effort":"deep"}
      ],
      "default": [
        {"worker":"worker-b","model":"model-a","effort":"steady"}
      ]
    },
    "qc": {
      "default": [
        {"worker":"worker-a","model":"model-a","effort":"careful"}
      ]
    },
    "push": {
      "default": [
        {"worker":"worker-b","model":"model-a","effort":"steady"}
      ]
    },
    "verify": {
      "default": [
        {"worker":"worker-a","model":"model-a","effort":"deep"}
      ]
    }
  }
}
```

When the script reads no settings file, it reports that the settings file was
not found.

## Output

The script prints one compressed JSON object for the first route left. Its
properties are `stage`, `kind`, `worker`, `model`, `effort`, and `rank`, in
that order. `rank` is the route's position in its array, starting at 1.
Routes whose `worker` is in `-Out` or `-Not` are skipped without regard to
case.

## Exit codes

- `0` — a route was printed.
- `2` — the stage is unknown (`bad stage`); `Kind` is empty (`kind
  required`); the settings file is missing (`settings file not found`);
  `stageRoutes` is missing (`Missing setting: stageRoutes`); neither the kind
  nor `default` has a route (`no route for KIND`); or a route lacks `worker`,
  `model`, or `effort` (`bad route`).
- `3` — every route was skipped. The message starts with `no worker left` and
  names the skipped workers.

## Example

```powershell
./bin/stage-route.ps1 -Stage qc -Kind code -ConfigPath local\routes.json -Not worker-a
```

If `local\routes.json` selects `worker-a` first and `box-a` second for this
stage and kind, it prints:

```json
{"stage":"qc","kind":"code","worker":"box-a","model":"model-a","effort":"steady","rank":2}
```
