# stage-route
## Purpose

`bin/stage-route.ps1` selects the first usable worker route for a requested stage and kind from a JSON settings file. It accepts a stage, a kind, a settings-file path, and optional comma-separated worker names to skip. The stage must be `production`, `qc`, `push`, or `verify`. The settings JSON must contain `stageRoutes`; the selected stage must contain the requested kind or a `default` route. Each route that can be selected must provide `worker`, `model`, and `effort` properties.

The operator runs this script when a stage needs a route selected from the configured route list. The script examines routes in their configured order, assigns the first route that is not named by `Out` or `Not`, and prints one compact JSON object describing that route. The `Out` and `Not` values are both treated as comma-separated skip lists; empty entries are ignored, and worker matching is performed both case-sensitively and case-insensitively by the two checks in the script. If every route is skipped, the script reports the workers that remained unavailable.

## Parameters

| name | type | default | meaning |
| --- | --- | --- | --- |
| `Stage` | string | `$null` when omitted | Stage whose routes are requested. Accepted values are `production`, `qc`, `push`, and `verify`. |
| `Kind` | string | `$null` when omitted | Route kind to look up within the selected stage. If that kind is absent, the stage's `default` property is used. |
| `ConfigPath` | string | `$null` when omitted | Path to the settings file. The path must identify an existing file that can be read as JSON. |
| `Out` | string | `$null` when omitted | Comma-separated worker names to skip. Whitespace around entries is trimmed and empty entries are discarded. |
| `Not` | string | `$null` when omitted | Another comma-separated list of worker names to skip, processed with the same trimming and empty-entry rules as `Out`. |

## Exit codes and output

- Exit code `0`: a usable route was found. The script prints one compact JSON object with the properties `stage`, `kind`, `worker`, `model`, `effort`, and `rank`. `rank` is the one-based position of the selected route in the route list, including routes skipped earlier.
- Exit code `2`: input or route configuration could not be used. The script prints exactly one of these messages: `bad stage (unknown stage)` when `Stage` is not one of the four accepted values or the selected stage is absent; `empty Kind (kind required)` when `Kind` is null, empty, or whitespace; `no settings file (settings file not found)` when `ConfigPath` is not an existing file; `no stageRoutes (Missing setting: stageRoutes)` when the JSON has no `stageRoutes` property; `no route for KIND (no route for KIND)` when neither the requested kind nor `default` exists; or `bad route` when a route lacks `worker`, `model`, or `effort`.
- Exit code `3`: all routes were skipped. The script prints `no worker left: ` followed by the route workers joined with comma-space separators.

The script has no other explicit exit code. JSON parsing and route-property access occur before or during route selection; the documented output above is the output explicitly written by the script for its handled validation and selection branches.

## Example

`pwsh -NoProfile -File /path/to/project/bin/stage-route.ps1 -Stage qc -Kind smoke -ConfigPath /path/to/project/settings.json -Out worker-1 -Not worker-3`

For a settings file whose selected `qc`/`smoke` route is a usable, non-skipped route, this prints one compact JSON object such as `{"stage":"qc","kind":"smoke","worker":"worker-2","model":"model-a","effort":"medium","rank":2}` and exits with code `0`. The worker, model, effort, and rank values in that output come from the route list and its position; the example values are synthetic.
