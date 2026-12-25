#requires -Version 7.0
# One lock per repository, shared by reviews and taken alone by a commit. Dot-source it.
# A review binds its verdict to the repository's HEAD and index. A commit that lands while a review runs changes both,
# and the review fails closed. So: any number of reviews may hold the lock together; a commit holds it alone.
# A commit that is waiting leaves a marker, and new reviews stay out until it is done, so it is never starved.
#   $l = Enter-RepoReviewLock -Repo R              $null when a commit holds the lock or is waiting
#   $l = Enter-RepoCommitLock -Repo R -WaitSeconds 600   $null when the reviews did not end in time
#   Exit-RepoLock $l
# The lock folder is %LOCALAPPDATA%\AIAgents\locks, or AIAGENTS_LOCK_DIR when set.

function Get-RepoLockPath([Parameter(Mandatory)][string]$Repo) {
    $top = [IO.Path]::GetFullPath($Repo).TrimEnd('\', '/').Replace('\', '/').ToLowerInvariant()
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($top))).ToLowerInvariant().Substring(0, 16)
    $dir = if ($env:AIAGENTS_LOCK_DIR) { $env:AIAGENTS_LOCK_DIR } elseif ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'AIAgents\locks' }
           else { Join-Path ([Environment]::GetFolderPath('LocalApplicationData','Create')) 'AIAgents/locks' }
    [void][IO.Directory]::CreateDirectory($dir)
    Join-Path $dir "commit-$hash.lock"
}

function Test-RepoCommitWaiting([Parameter(Mandatory)][string]$Repo, [int]$FreshSeconds = 1200) {
    # A marker older than FreshSeconds was left by a commit that died; it no longer holds reviews out.
    $want = (Get-RepoLockPath $Repo) + '.want'
    try {
        $item = Get-Item -LiteralPath $want -ErrorAction Stop
        return (([DateTime]::UtcNow - $item.LastWriteTimeUtc).TotalSeconds -lt $FreshSeconds)
    } catch { return $false }
}

function Enter-RepoReviewLock([Parameter(Mandatory)][string]$Repo) {
    if (Test-RepoCommitWaiting $Repo) { return $null }
    try { return [IO.File]::Open((Get-RepoLockPath $Repo), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::Read, [IO.FileShare]::Read) }
    catch [IO.IOException] { return $null }
    catch [UnauthorizedAccessException] { return $null }
}

function Enter-RepoCommitLock([Parameter(Mandatory)][string]$Repo, [int]$WaitSeconds = 600, [int]$PollMilliseconds = 500) {
    $path = Get-RepoLockPath $Repo
    $want = "$path.want"
    $deadline = [DateTime]::UtcNow.AddSeconds($WaitSeconds)
    try {
        while ($true) {
            try { [IO.File]::WriteAllText($want, "$PID") } catch { }
            try { return [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
            catch [IO.IOException] { }
            catch [UnauthorizedAccessException] { }
            if ([DateTime]::UtcNow -ge $deadline) { return $null }
            Start-Sleep -Milliseconds $PollMilliseconds
        }
    } finally {
        try { [IO.File]::Delete($want) } catch { }
    }
}

function Exit-RepoLock($Lock) {
    if ($Lock) { $Lock.Dispose() }
}
