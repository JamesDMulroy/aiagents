# Process discovery is shared across footer consumers. The refresh interval is
# the UI's existing two-second cadence, not a process-count or retention cap.
function Get-AiProcessSnapshot {
    param([double]$MaxAgeSec=2, [switch]$NoCache)
    # A file created from an elevated pane can acquire permissions that stop a
    # normal pane replacing it. Keep one cache per integrity level.
    $scope='user'
    try {
        $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
        if(([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){$scope='admin'}
    } catch { }
    # The cache lives in a user-writable folder, so forged rows could steer an
    # elevated process (or a kill decision). Elevated callers and -NoCache
    # callers always enumerate fresh and never read or write the file.
    if($NoCache -or $scope -eq 'admin'){
        return @(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CreationDate,CommandLine,ExecutablePath,WorkingSetSize -ErrorAction Stop)
    }
    $path=Join-Path $env:LOCALAPPDATA "AIAgents\processes-$scope.clixml"
    $mutex=$null
    $owned=$false
    try {
        # Elevated and normal tabs share this directory. Either the mutex or
        # the previous cache file may have an ACL that denies this process a
        # replace. Discovery must still return its freshly enumerated rows.
        try {
            $mutex=[Threading.Mutex]::new($false,"Local\AIAgentsProcessSnapshot-$scope")
            try {$owned=$mutex.WaitOne(0)} catch [Threading.AbandonedMutexException] {$owned=$true}
        } catch { if($mutex){$mutex.Dispose()};$mutex=$null }
        if(Test-Path -LiteralPath $path){
            try {
                $file=Get-Item -LiteralPath $path
                if(((Get-Date)-$file.LastWriteTime).TotalSeconds -lt $MaxAgeSec){return Import-Clixml -LiteralPath $path}
            } catch { } # a reader can race a replace; enumerate below
        }
        $rows=@(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CreationDate,CommandLine,ExecutablePath,WorkingSetSize -ErrorAction Stop)
        if($owned){
            $tmp="$path.$PID.tmp"
            try {
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
                $rows | Export-Clixml -LiteralPath $tmp -Depth 3 -WhatIf:$false -Confirm:$false
                [IO.File]::Move($tmp,$path,$true)
            } catch { } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        }
        return $rows
    } finally {if($mutex){if($owned){$mutex.ReleaseMutex()};$mutex.Dispose()}}
}
