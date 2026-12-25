# Queue guide

The queue holds small pieces as files in a folder queue. Worker slots pull eligible work themselves, so no model stays in the loop. One blocking `watch` reports a decision event and exits.

Use `C:\path\to\queue` for a queue path, or a bare queue name for the durable local queue location.

## Commands

```powershell
pwsh -File C:\path\to\queue.ps1 add -Queue C:\path\to\queue -Id p1 -To worker -Model model -Effort effort -Dir C:\repo -Files src\a.py -Check "pytest -q tests\test_a.py" -BriefFile C:\briefs\p1.md -Run "command" -Tag local -After p0 -Lock tree -Priority 50 -Escalate worker:model2 -MaxAttempts 3 -OnPass "command"
```

```powershell
pwsh -File C:\path\to\queue.ps1 import -Queue C:\path\to\queue -From C:\path\to\pieces.jsonl
```

```powershell
pwsh -File C:\path\to\queue.ps1 work -Queue C:\path\to\queue -Slot slot1 -Tags local -Wait -PollSeconds 10
```

```powershell
pwsh -File C:\path\to\queue.ps1 status -Queue C:\path\to\queue -Tags local
```

```powershell
pwsh -File C:\path\to\queue.ps1 events -Queue C:\path\to\queue -Tail 20 -Follow
```

```powershell
pwsh -File C:\path\to\queue.ps1 review -Queue C:\path\to\queue
```

```powershell
pwsh -File C:\path\to\queue.ps1 accept -Queue C:\path\to\queue -Id p1
```

```powershell
pwsh -File C:\path\to\queue.ps1 reject -Queue C:\path\to\queue -Id p1 -Note "what is wrong"
```

```powershell
pwsh -File C:\path\to\queue.ps1 release -Queue C:\path\to\queue -Id p1 -Note "retry"
```

```powershell
pwsh -File C:\path\to\queue.ps1 remove -Queue C:\path\to\queue -Id p1
```

```powershell
pwsh -File C:\path\to\queue.ps1 stop -Queue C:\path\to\queue -Slot slot1
```

```powershell
pwsh -File C:\path\to\queue.ps1 watch -Queue C:\path\to\queue -Also C:\path\to\queue2,C:\path\to\queue3 -LowWater 6 -ReviewBatch 5 -ReviewAgeMinutes 30 -StallMinutes 30 -Ignore low,review -TimeoutMinutes 120 -Once -PollSeconds 10
```

```powershell
pwsh -File C:\path\to\queue.ps1 pack -Queue C:\path\to\queue -Id p1,p2 -Tail 5 -MaxChars 2500 -DiffChars 4000
```

## Piece life cycle

Pieces with the same `Lock` do not run concurrently. A slot checks the queue's `locks` directory using the piece's lock name before claiming work.

Pieces start in `pending`, move to `running` when a slot claims them, and move to `done` on exit code 0. A reviewer moves `done` to `accepted` with `accept`, or back to `pending` with `reject`; rejection records a note and can raise `maxAttempts`.

Other terminal folders are `failed` and `held`. A failed check or worker error is retried in `pending` until `MaxAttempts`; after two failures, the next `Escalate` step is selected when available. Exit code 2 selects the next step or ends in `held`; exit code 3 ends in `failed`. `release` moves `failed` or `held` to `pending` and resets attempts and step. `remove` marks a `pending` piece removed and moves it to `failed`. On a piece that is already in `failed` it sets the same mark in place, so `watch` stops listing it; use this after you have dealt with a failed piece by hand. Any other id is refused.

Write `-Check` as the command itself in single quotes, for example `-Check 'Invoke-Pester -Path tests\A.Tests.ps1 -PassThru | ForEach-Object { exit $_.FailedCount }'`. Do not wrap it in `pwsh -Command "..."`: the outer shell expands `$_` before the check runs, and a passing piece is then recorded as failed.

`add` requires a unique ID matching letters, digits, `.`, `_`, or `-`, with at most 64 characters. A piece needs either `Run`, or `Dir`, `Files`, and `BriefFile`. On Windows, `Check` and `Run` cannot use Git Bash paths; a check cannot use an unset `$` variable; `Dir` must exist; a gate piece's brief file must exist and be at most 12000 characters.

## Watch

`watch` reports one JSON line per affected queue and exits 10 when it finds a reason. `-Once` reports immediately and exits 0; `-TimeoutMinutes` reports `quiet` and exits 0. `-Ignore` removes named reasons from the report. `-ReviewBatch` controls the number of passed pieces that triggers `review`.

- `low`: fewer than `LowWater` tag-visible pending pieces remain. Add or import work.
- `starved`: an idle slot has no ready piece. Fix tags, locks, or `After` dependencies.
- `noslot`: ready pieces exist but no live slot exists. Start a slot.
- `review`: enough pieces passed, or the oldest passed piece exceeded `ReviewAgeMinutes`. Review and accept or reject them.
- `failed`: a new piece reached `failed`. Inspect its log and fix or release it.
- `held`: a new piece reached `held`, usually after refusal or quota failure. Resolve the cause or release it.
- `dead`: the slot process is gone. Work returns to pending only when the running claim matches the slot's launch identity.
- `ownership-uncertain` means there is no reliable match. Inspect the receipt, running file and logs. Age alone never releases the lock.
- `stalled`: a running slot's log has not moved for `StallMinutes`. Investigate the slot or work.
- `harness`: more than 10% of the pieces finished in the last day, over all queues, came from the queues named in `harnessQueues` of `routing.json`. Reported once a day. Stop adding harness work and return to the list.

## Check commands

Use full literal paths in checks, such as `C:\repo\tests\test.py`; do not rely on unset `$` variables. The check's exit code decides the attempt: zero passes, one fails, two is refused or out of quota, and three is stopped at a cap.

## Routing levels

`bin/queue.ps1` routes pieces using the levels table in `config/routing.default.json`. The default level meanings are:

| Level | Piece scope |
| --- | --- |
| 1 | docs, markup, fixtures |
| 2 | one file of logic or one test |
| 3 | 2-3 files, or a fix after a rejection |

The queue works out a level from the files when a piece does not set one: docs, markup, and fixture file types use level 1; one other file uses level 2; multiple files or a fix use level 3. A local `%LOCALAPPDATA%\AIAgents\routing.json` copy overrides the default table.
