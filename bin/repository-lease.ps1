<#
.SYNOPSIS
Gets the publication lease path for a Git repository.

.DESCRIPTION
Resolves Directory's absolute Git administration directory by running Git
without creating a console window. A directory that is not inside a Git
repository returns $null. Other Git failures, including an invalid directory,
are reported as errors.

.PARAMETER Directory
An existing directory inside the repository whose lease path is needed.

.OUTPUTS
System.String or $null. The returned path is the repository administration
directory's aiagents-publication.lock file.

.EXAMPLE
$path = Get-RepositoryLeasePath -Directory (Get-Location).Path
#>
function Get-RepositoryLeasePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Directory
    )

    $processStartInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $processStartInfo.FileName = 'git'
    $processStartInfo.UseShellExecute = $false
    $processStartInfo.CreateNoWindow = $true
    $processStartInfo.RedirectStandardOutput = $true
    $processStartInfo.RedirectStandardError = $true
    $processStartInfo.ArgumentList.Add('-C')
    $processStartInfo.ArgumentList.Add($Directory)
    $processStartInfo.ArgumentList.Add('rev-parse')
    $processStartInfo.ArgumentList.Add('--absolute-git-dir')

    $gitProcess = [System.Diagnostics.Process]::new()
    $gitProcess.StartInfo = $processStartInfo
    try {
        if (-not $gitProcess.Start()) {
            throw 'Git could not be started to resolve the repository lease path.'
        }

        $standardOutputTask = $gitProcess.StandardOutput.ReadToEndAsync()
        $standardErrorTask = $gitProcess.StandardError.ReadToEndAsync()
        $gitProcess.WaitForExit()
        $gitOutput = $standardOutputTask.GetAwaiter().GetResult().Trim()
        $gitError = $standardErrorTask.GetAwaiter().GetResult().Trim()

        if ($gitProcess.ExitCode -ne 0) {
            if ($gitError -match '(?i)not a git repository') {
                return $null
            }

            throw "Git failed to resolve repository '$Directory' (exit $($gitProcess.ExitCode)): $gitError"
        }

        if ([string]::IsNullOrWhiteSpace($gitOutput)) {
            throw "Git returned an empty administration directory for '$Directory'."
        }

        return [System.IO.Path]::Combine($gitOutput, 'aiagents-publication.lock')
    }
    finally {
        $gitProcess.Dispose()
    }
}

<#
.SYNOPSIS
Attempts to acquire a repository publication lease without waiting.

.DESCRIPTION
Opens Path without truncating or replacing it and locks its first byte. The
returned FileStream owns the lease and must be passed to Exit-RepositoryLease.
Lock contention returns $null; other open or lock failures are thrown.

.PARAMETER Path
The lock file path returned by Get-RepositoryLeasePath.

.OUTPUTS
System.IO.FileStream when acquired, or $null when another process owns it.

.EXAMPLE
$lease = Enter-RepositoryLease -Path $path
#>
function Enter-RepositoryLease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    $leaseStream = [System.IO.FileStream]::new(
        $Path,
        [System.IO.FileMode]::OpenOrCreate,
        [System.IO.FileAccess]::ReadWrite,
        [System.IO.FileShare]::ReadWrite
    )

    try {
        $leaseStream.Lock(0, 1)
        return $leaseStream
    }
    catch [System.IO.IOException] {
        $lockErrorCode = $_.Exception.HResult -band 0xffff
        $leaseStream.Dispose()
        if ($lockErrorCode -eq 33) {
            return $null
        }

        throw
    }
    catch {
        $leaseStream.Dispose()
        throw
    }
}

<#
.SYNOPSIS
Releases a lease acquired by Enter-RepositoryLease.

.DESCRIPTION
Unlocks byte zero and always disposes the owned stream. The lock file itself
is retained so all processes continue to synchronize on the same file.

.PARAMETER Lease
The FileStream returned by Enter-RepositoryLease.

.OUTPUTS
None.

.EXAMPLE
Exit-RepositoryLease -Lease $lease
#>
function Exit-RepositoryLease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.FileStream] $Lease
    )

    try {
        $Lease.Unlock(0, 1)
    }
    finally {
        $Lease.Dispose()
    }
}
