# watch-loop

## Purpose

This script keeps a queue watch running in a loop. For each cycle it invokes the supplied watch script with the selected queue, and ignores `review,failed`. It never adds work to a queue. It records the watch exit code and the queue parsed from the last line of the watch log in the event file. Optional checks report harness use, slot filling, browser-board activity, and cleanup activity to the event file.

An operator runs this script when a queue should be watched continuously and a stopped watch should be recorded and, when appropriate, restarted. The loop ends when the stop-file path exists, or after the configured positive maximum cycle count is reached. Between cycles it pauses for the configured number of seconds. The script does not select a model; its watch behavior is controlled by the supplied script paths and arguments.

## Parameters

| name | type | default | meaning |
| --- | --- | --- | --- |
| WatchScript | string | required | Path passed to the watch PowerShell process. |
| Queue | string | required | Queue name passed to the watch script. |
| Also | string | empty | Optional value passed to the watch script as `-Also`. |
| LogFile | string | required | File receiving the watch process output. |
| EventFile | string | required | File receiving cycle, check, and cleanup records. |
| StopFile | string | `$LogFile.stop` | Path whose existence stops the loop. |
| PauseSeconds | int | 120 | Seconds to sleep between cycles. |
| HarnessCheckScript | string | empty | Optional script for a harness-use check. |
| HarnessCheckConfig | string | empty | Optional config path passed to the harness check. |
| SlotReportScript | string | empty | Optional script for a slot-fill report. |
| SlotReportConfig | string | empty | Optional config path passed to the slot report. |
| SlotsFile | string | empty | Optional slots-file path passed to the slot report. |
| BrowserBoardScript | string | empty | Optional browser-board script. |
| BrowserBoardArgs | string | empty | Optional argument string passed to the browser-board script. |
| CleanupScript | string | empty | Optional cleanup script, used only when CleanupSettings is also supplied. |
| CleanupSettings | string | empty | Settings path enabling the cleanup operation with CleanupScript. |
| CleanupLedger | string | empty | Ledger path passed to cleanup. |
| CleanupCheckpoint | string | empty | Checkpoint path passed to cleanup. |
| CleanupReport | string | empty | Report path passed to cleanup. |
| MaxCycles | int | 0 | Maximum cycle count; zero does not impose this cycle-count break. |

## Exit codes and output

The script does not call `exit` and does not define its own exit-code mapping. Its normal PowerShell completion therefore returns 0. The watch process exit code is captured and recorded, rather than returned by this script.

Each watch cycle overwrites `LogFile` with the watch process output. The script appends these possible event-file lines, using the current UTC ISO-8601 timestamp: `stamp exit=code queue=queue`; `stamp harness-use exit=harnessCode : harnessLast`; `stamp harness-use failed : message`; `stamp slot-fill exit=slotCode : slotLast`; `stamp slot-fill failed : message`; `stamp browser-board: browserBoardLast`; `stamp browser-board: failed : message`; `stamp cleanup: cleanupLast (exit=cleanupCode)`; `stamp cleanup: timed out after PauseSeconds seconds`; and `stamp cleanup: failed : message`. The optional checks, browser-board, and cleanup lines occur only when their conditions are met. The cleanup command runs hidden and noninteractively. On Windows the existing command broker owns the entire process tree. On timeout the watcher stops that broker, or stops its own cleanup process tree on Linux. It waits for process and stream shutdown with bounded waits, reports failures, and removes the temporary output and error files.

## Example

`pwsh -NoProfile -File .\bin\watch-loop.ps1 -WatchScript .\bin\queue.ps1 -Queue example-queue -LogFile .\watch.log -EventFile .\watch.events -MaxCycles 1`

This runs one watch cycle for `example-queue`, writes the watch output to `.\watch.log`, and appends the timestamped exit and parsed-queue record to `.\watch.events`. Because `MaxCycles` is 1, it breaks after that cycle instead of sleeping for another cycle.
