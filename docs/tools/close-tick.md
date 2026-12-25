# close-tick.ps1

## Purpose

`close-tick.ps1` closes reviewed queue work through the final two stages of the queue workflow. A queue item is handled in production, quality control, push, and verify stages; this script schedules the push and verify stages. Run it on a timer, once per queue, when the queue settings and work directories are available.

With the default `tick` step, the script reads accepted pieces, finds their changed files, excludes files still owned by an open piece or listed in `closing\exclude.txt`, and runs each piece's check again when one is defined. It writes a ticket for the selected files and starts the push agent followed by the verify agent through the piece gate. The stage routes come from the settings file. A ticket can be left stuck when every route for a stage fails.

The script also supports the single-stage commands used by stage agents and their checks. `push` commits the ticket files when the ticket has no commit, pushes the ticket commit, verifies the remote commit, and writes a push receipt. `verify` fetches the remote branch and checks the fetched commit, tree, and listed files before writing a verify receipt. The `check-push` and `check-verify` steps validate those receipts and the remote commit.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `QueueDir` | `string` | empty | Queue directory. In `tick`, it is required and must exist. For a non-`tick` step, it can be inferred from the ticket when omitted. |
| `Settings` | `string` | empty | Settings JSON path. In `tick`, it defaults to `<QueueDir>\close.json`; for a non-`tick` step, it can be read from the ticket when omitted. |
| `PieceScript` | `string` | empty | Piece gate script path. In `tick`, it defaults to `piece.ps1` beside this script. |
| `RouteScript` | `string` | empty | Stage route script path. In `tick`, it defaults to `stage-route.ps1` beside this script. |
| `Step` | `string` | `tick` | Operation to perform. Allowed values are `tick`, `push`, `verify`, `check-push`, and `check-verify`. |
| `Ticket` | `string` | empty | Ticket path used by every non-`tick` operation. The script reports `FAILED no ticket` and exits when it is missing or does not exist. |

The script sets `GIT_TERMINAL_PROMPT` to `0`. The settings file supplies the repository, branch, remote, optional git configuration, optional commit trailer, maximum pieces, workers to skip, and stage routes used during a tick.

## Exit codes and output

On a normal close, the script writes a line beginning `close <queue> : ticket <number> closed`, including the commit prefix, file count, push worker, and verify worker. If there is no work, it writes `close <queue> : nothing to close` and exits with code `0`. If another tick is running, it writes `close <queue> : another tick is running` and exits with code `0`.

For a recent stuck ticket, it writes a message directing the operator to `closing\events.log` and exits with code `1`. When a ticket cannot complete a stage, it writes a stuck message and exits with code `1`. A missing queue directory or settings file writes a `close-tick:` diagnostic and exits with code `2`.

The non-`tick` operations emit stage results such as `PUSHED <sha>`, `VERIFIED <sha>`, or `ok` and exit with code `0` when their checks succeed. Their failure checks emit a diagnostic and exit with code `1`; exceptions are reported as `FAILED <message>` and exit with code `1`. The script writes receipts under `.closing` and records close events under the queue's `closing` directory.

## Example

    pwsh -NoProfile -File bin/close-tick.ps1 -QueueDir C:\path\to\queue
