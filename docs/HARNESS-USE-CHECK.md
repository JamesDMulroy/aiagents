## Purpose

This command checks use of configured workers in a log file. It counts matching
log records in a time window that ends at `Now` and starts `windowHours` before
it. A record is counted when its worker value matches a configured worker,
ignoring case. Records outside the window, records with missing worker or time
properties, invalid JSON, and records with an invalid time are ignored.

## Parameters

`-LogFile` is required. It is the path to the log file. The path must name an
existing file.

`-Now` is required. It is parsed as a date and is used as the end of the UTC
time window. The value must be a valid date.

`-ConfigPath` is required. It is the path to the settings JSON file. The path
must name an existing file containing valid JSON.

## Settings

The settings JSON must contain `workers`, `workerKey`, `timeKey`, `windowHours`,
and `minPieces`. None of these settings may be missing or null.

`workers` is the list of worker names to count. The output keeps this order.
`workerKey` names the property holding a worker name in each log record.
`timeKey` names the property holding its time. `windowHours` must be above 0.
`minPieces` must be above 0. A worker is unused when its count is less than
`minPieces`.

## Output

The command prints compressed JSON. `unused` is an array of workers below the
minimum, in settings order. `counts` is an object with one count for each
configured worker, also in settings order. A log record is included when its
UTC time is on or after the start and on or before `Now`. A timestamp without
an explicit offset is interpreted as UTC on every host.

For example:

```powershell
pwsh -NoProfile -File local/bin/harness-use-check.ps1 -LogFile local/log.jsonl -Now 2026-12-03T12:00:00Z -ConfigPath local/config.json
```

With settings containing `workers` `worker-a`, `box-a`, and `local`, and a
minimum of 1, it prints:

```json
{"unused":["local"],"counts":{"worker-a":1,"box-a":1,"local":0}}
```

## Exit codes

The command exits with code 0 when no worker is unused. It exits with code 1
when at least one worker is unused.

It exits with code 2 when the log or settings path is not an existing file,
the settings are not valid JSON, a required setting is missing or null, `Now`
is not a date, `windowHours` is not above 0, or `minPieces` is not above 0.
It prints a message naming the problem.

## Example

```powershell
pwsh -NoProfile -File local/bin/harness-use-check.ps1 -LogFile local/log.jsonl -Now 2026-12-03T12:00:00Z -ConfigPath local/config.json
```

```json
{"unused":["local"],"counts":{"worker-a":1,"box-a":1,"local":0}}
```
