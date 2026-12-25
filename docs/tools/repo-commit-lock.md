# repo-commit-lock

## Purpose

This PowerShell file defines functions for coordinating repository reviews and commits with one lock file per repository. The lock path is derived from the full repository path after trimming trailing separators, normalizing separators, converting to lower case, and hashing the result with SHA-256; the first 16 hexadecimal characters identify the lock file. The lock directory comes from `AIAGENTS_LOCK_DIR` when that environment variable has a value, or from `%LOCALAPPDATA%\AIAgents\locks` otherwise. The directory is created if needed. Review access uses a shared read handle, while commit access uses an exclusive read/write handle. A commit also writes a temporary `.want` marker while it waits.

An operator runs these functions after dot-sourcing the file when review or commit work must be coordinated for the same repository. A review calls `Enter-RepoReviewLock`; it receives `$null` when a fresh commit-waiting marker exists, or when the lock cannot be opened. A commit calls `Enter-RepoCommitLock`; it waits for the configured interval while repeatedly trying to acquire exclusive access, then receives `$null` if the deadline is reached. The caller passes a returned lock object to `Exit-RepoLock`, which disposes it. The waiting marker is removed when the commit-entry operation leaves its loop, including when it returns or fails.

## Parameters

| name | type | default | meaning |
| --- | --- | --- | --- |
| Repo | string | none | Repository path used to calculate the lock-file path and coordinate access. Mandatory for lock-path, waiting-marker, review-entry, and commit-entry operations. |
| FreshSeconds | int | 1200 | Age window, in seconds, during which a commit-waiting marker is treated as fresh. |
| WaitSeconds | int | 600 | Number of seconds after which a waiting commit stops trying to acquire the exclusive lock. |
| PollMilliseconds | int | 500 | Delay in milliseconds between unsuccessful exclusive-lock attempts. |
| Lock | untyped | none | Lock value supplied to the exit function; when it is truthy, the function disposes it. |

## Exit codes and output

The file does not call `exit` and does not define numeric exit codes. It therefore has no script-level exit-code output of its own. Its functions produce these outputs or return values:

- `Get-RepoLockPath` outputs one string containing the path to `commit-<16 lowercase hexadecimal characters>.lock`. It also creates the selected lock directory if necessary.
- `Test-RepoCommitWaiting` outputs `$true` when the `.want` marker exists and its UTC last-write age is less than `FreshSeconds`; otherwise it outputs `$false`, including when the marker cannot be read.
- `Enter-RepoReviewLock` outputs `$null` when a fresh marker blocks reviews, when opening the lock fails with an I/O exception, or when access is unauthorized. Otherwise it outputs a readable file handle for the lock path.
- `Enter-RepoCommitLock` writes the current process ID as text to the `.want` marker during each attempt. On success it outputs an exclusive readable/writable file handle. On deadline it outputs `$null`. The marker is deleted afterward when deletion is possible.
- `Exit-RepoLock` outputs nothing. If `Lock` is truthy, it disposes that value; if it is not truthy, it performs no disposal.

## Example

After dot-sourcing the file, this command requests a review lock for a synthetic repository path and prints the returned value:

```powershell
. .\bin\repo-commit-lock.ps1; $reviewLock = Enter-RepoReviewLock -Repo 'C:\path\to\project'; $reviewLock
```

When the lock is available, it prints the readable file-handle object returned by `Enter-RepoReviewLock`; when a fresh commit marker or an access error prevents entry, it prints no object because the function returns `$null`. An operator should call `Exit-RepoLock $reviewLock` after the review work is complete so the handle is disposed.
