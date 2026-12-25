# repository-lease.ps1

## Purpose

This page describes the functions in `repository-lease.ps1`. The script provides a publication lease for a Git repository. Run `Get-RepositoryLeasePath` when the absolute Git administration directory is needed for a directory inside a repository. It runs Git with redirected output and no console window, then returns the administration directory path joined with `aiagents-publication.lock`. A directory that is not inside a Git repository produces `$null`; other Git failures are reported as errors.

Use `Enter-RepositoryLease` after obtaining the lock-file path. It opens the path without truncating or replacing the file and attempts to lock its first byte without waiting. A returned `FileStream` owns the lease. Pass that stream to `Exit-RepositoryLease` when the protected operation is complete. The exit function unlocks byte zero and always disposes the stream. The lock file is retained so processes continue to synchronize on the same file.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Directory` | `[string]` | None; mandatory | An existing directory inside the repository whose lease path is needed. Used by `Get-RepositoryLeasePath` as Git's `-C` directory. |
| `Path` | `[string]` | None; mandatory | The lock-file path returned by `Get-RepositoryLeasePath`. Used by `Enter-RepositoryLease`. |
| `Lease` | `[System.IO.FileStream]` | None; mandatory | The file stream returned by `Enter-RepositoryLease`. Used by `Exit-RepositoryLease` to unlock and dispose the owned stream. |

All three parameters are mandatory. `Directory` and `Path` are strings. `Lease` must be a `System.IO.FileStream`.

## Exit codes and output

The script defines functions and does not define a script-level process exit code. `Get-RepositoryLeasePath` outputs a `System.String` containing the path to `aiagents-publication.lock`, or `$null` when Git reports that the directory is not a Git repository. It throws when Git cannot be started, when Git reports another failure, or when Git returns an empty administration directory.

`Enter-RepositoryLease` outputs a `System.IO.FileStream` when it acquires the lease, or `$null` when the first byte is already locked by another process. Other open or lock failures are thrown. `Exit-RepositoryLease` has no output; it unlocks byte zero and disposes the supplied stream even if unlocking raises an error. The lock file is not deleted.

## Example

`pwsh -NoProfile -Command ". /path/to/repository-lease.ps1; $path = Get-RepositoryLeasePath -Directory (Get-Location).Path; $lease = Enter-RepositoryLease -Path $path; if ($null -ne $lease) { try { # protected operation } finally { Exit-RepositoryLease -Lease $lease } }"`
