# harness-use-check.ps1

## Purpose

`harness-use-check.ps1` scans an optional JSON Lines ledger and reports how many
recent records are associated with each worker name. The script reads a record
only when the ledger path is non-empty and identifies an existing file. It
ignores blank lines, malformed JSON records, records without a non-empty `to`
property, records without a `timestamp` property, and records whose timestamp
cannot be parsed. Timestamps are interpreted as UTC for the comparison. A
record is counted when its timestamp is not earlier than the cutoff calculated
from the current UTC time and `Hours`.

The `Expect` values add worker names to the report even when the ledger contains
no matching record. Each value may contain comma-separated names; surrounding
whitespace is trimmed and duplicate names are retained only once. This makes it
possible for the output to include an explicit zero count and an unused marker
for an expected worker. Run the script when a ledger scan and its per-worker
recent-use counts are needed. The script does not create or modify the ledger.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Ledger` | `string` | none | Optional path to the ledger file. The file is scanned only when this value is non-empty and the path identifies a file. |
| `Hours` | `int` | `4` | Number of hours used to calculate the recent-record cutoff by subtracting this value from the current UTC time. |
| `Expect` | `string[]` | `@()` | Worker names to include in the output even if they have no counted records. Each entry is split on commas; blank names are ignored and names are trimmed. |

The ledger is expected by the code to contain JSON records with a `to` value and
a `timestamp` value. The `to` value is converted to a string for counting.
Timestamp values that are `datetime` or `datetimeoffset` values are converted
to UTC. Other timestamp values are parsed as strings using invariant culture,
round-trip date-time handling, and then converted to UTC. Records earlier than
the cutoff are not counted.

## Exit codes and output

The script exits with code `0` after completing its scan. The code does not
define another exit code. For every worker in the counted or expected set, it
writes one line in the form `worker: count`. For every expected worker whose
count is zero, it then writes a second line in the form `UNUSED: worker`.
Worker order follows the order in which counted keys and expected names are
enumerated by the script.

If the ledger is missing, is not a file, or is not supplied, no ledger records
are counted; expected workers still receive zero-count output. Blank and
invalid records are skipped without output. No summary line, warning, or error
line is written by the script for those skipped records.

## Example

`pwsh -NoProfile -File bin/harness-use-check.ps1 -Ledger /path/to/project/ledger.jsonl -Hours 4 -Expect worker-1,worker-2`
