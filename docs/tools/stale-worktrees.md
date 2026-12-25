# stale-worktrees

## Purpose

This script reads a worktree list, selects entries whose paths are under the specified directory, and reports entries that are either gone or older than the selected age threshold. It reads only lines matching the form `worktree <path>`, resolves paths for comparison, sorts matching results by path, and reports each selected path with either `gone` or an age in whole days.

The operator runs this script when reviewing a worktree list for stale entries beneath a particular directory. It is useful when the operator needs a repeatable report of missing worktree directories and directories whose last-write time is earlier than the calculated cutoff. The cutoff is the current date and time minus the `Days` value. Paths outside the requested directory are ignored, as are list lines that do not match the expected worktree format.

## Parameters

| name | type | default | meaning |
| --- | --- | --- | --- |
| ListFile | string | required | The path to the worktree list file. The script checks that this path exists as a leaf before reading it. |
| Under | string | required | The directory under which a listed worktree path must be located. The script compares normalized paths case-insensitively on Windows and case-sensitively on other hosts. It accepts the directory itself and descendants with a directory-separator boundary, not paths that only share a text prefix. |
| Days | int | 2 | The age threshold in days. The script subtracts this value of days from the current date and time; an existing directory is selected when its last-write time is earlier than that cutoff. |

The `ListFile` and `Under` parameters are mandatory. `Days` is optional because its declared default is 2. A listed path is trimmed before it is resolved. The script does not treat a line as a worktree entry unless the line begins with `worktree`, followed by one or more whitespace characters and a path. Matching paths are sorted by their path before output is written.

## Exit codes and output

- Exit code 0: the script completed its normal reporting path. It writes `none` when no matching gone or stale entries were found. Otherwise, it writes one line for each match, sorted by path. A missing directory is written as `<path> gone`. An existing directory older than the cutoff is written as `<path> <whole-number>d`, where the number is the floor of the elapsed days between the current date and the directory's last-write time.
- Exit code 2: `ListFile` did not resolve to an existing leaf path. The script writes exactly `list missing` before exiting.

The script writes no success summary beyond the result lines described above. A path is reported as `gone` when `Test-Path` does not find it as a container. Existing paths are reported only when their last-write time is earlier than the cutoff. Entries outside `Under`, malformed lines, and existing directories that are not older than the cutoff produce no output themselves. If no entries remain after those filters, the only normal output is `none`.

## Example

`pwsh -NoProfile -File bin/stale-worktrees.ps1 -ListFile C:\path\to\worktrees.txt -Under C:\path\to\projects -Days 7`

This command reads the specified list, considers paths beneath the specified directory, and uses a seven-day threshold. It prints `none` if no qualifying entries exist. For each qualifying entry it prints either the listed path followed by `gone`, or the listed path followed by the calculated whole-day age and `d`, with one result per line and paths in sorted order. If the list file is missing, it prints `list missing` and exits with code 2.
