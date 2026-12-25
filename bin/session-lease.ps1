<#
.SYNOPSIS
Provides named, nonblocking session leases scoped by account and session ID.

.DESCRIPTION
The lease key is SHA-256 over UTF-8 account, NUL, and session ID in the Windows
Global mutex namespace, shared across logon sessions on this machine. This does
not provide cross-machine coordination. The caller
owns a returned mutex and must pass it to Exit-SessionLease. Process exit releases
the operating-system mutex; abandoned ownership is treated as a successful
acquisition and still requires normal disposal. Mutex release must occur on the
same thread that acquired it.

covers: 0.P19
#>

function Enter-SessionLease {
    <#
    .SYNOPSIS
    Attempts to acquire an account/session mutex without waiting.
    .PARAMETER Account
    Nonempty account identity used as part of the deterministic lease key.
    .PARAMETER SessionId
    Nonempty session identity used as part of the deterministic lease key.
    .OUTPUTS
    System.Threading.Mutex, or $null when another process owns the lease.
    #>
    [CmdletBinding()]
    [OutputType([System.Threading.Mutex])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string] $Account,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string] $SessionId
    )

    if ([string]::IsNullOrEmpty($Account)) {
        throw [System.ArgumentException]::new('Account must be nonempty.', 'Account')
    }
    if ([string]::IsNullOrEmpty($SessionId)) {
        throw [System.ArgumentException]::new('SessionId must be nonempty.', 'SessionId')
    }
    if ($Account.Contains([char]0)) {
        throw [System.ArgumentException]::new('Account must not contain NUL.', 'Account')
    }
    if ($SessionId.Contains([char]0)) {
        throw [System.ArgumentException]::new('SessionId must not contain NUL.', 'SessionId')
    }

    $identity = $Account + [char]0 + $SessionId
    # Throw on malformed UTF-16 so distinct invalid strings cannot collapse to
    # the same replacement-byte key. Do this before allocating a mutex.
    $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
    $identityBytes = $utf8.GetBytes($identity)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = $sha256.ComputeHash($identityBytes)
        $digestHex = ([System.BitConverter]::ToString($digest)).Replace('-', '')
    }
    finally {
        $sha256.Dispose()
    }

    $mutexName = "Global\QuotaSessionLease_$digestHex"
    $mutex = $null
    try {
        $mutex = [System.Threading.Mutex]::new($false, $mutexName)
        try {
            $acquired = $mutex.WaitOne(0)
        }
        catch [System.Threading.AbandonedMutexException] {
            # Windows grants ownership while reporting the abandoned prior owner.
            $acquired = $true
        }

        if (-not $acquired) {
            $mutex.Dispose()
            return $null
        }

        return $mutex
    }
    catch {
        if ($null -ne $mutex) {
            $mutex.Dispose()
        }
        throw
    }
}

function Exit-SessionLease {
    <#
    .SYNOPSIS
    Releases and disposes a mutex lease acquired by the caller.
    .PARAMETER Lease
    The mutex returned to this caller by Enter-SessionLease.
    .NOTES
    A null acquisition result owns no mutex and must not be passed here.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Threading.Mutex] $Lease
    )

    try {
        $Lease.ReleaseMutex()
    }
    finally {
        $Lease.Dispose()
    }
}
