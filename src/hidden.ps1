# Shared background launcher. The outer broker is a GUI executable, so Windows
# cannot hand it a visible console. Its children use CREATE_NO_WINDOW.
# The GUI-subsystem Python used for every invisible launch. Resolution order:
#   1. $env:AIAGENTS_PYTHONW (full path to pythonw.exe)
#   2. the newest per-user or all-users python.org install (%LOCALAPPDATA%\Programs\Python\Python3*,
#      %ProgramFiles%\Python3*)
#   3. pythonw.exe on PATH, only when it is not inside the current directory
# The path must exist and end in pythonw.exe.
function Get-AiPythonw {
    [CmdletBinding()] param()
    $cands = [System.Collections.Generic.List[string]]::new()
    if ($env:AIAGENTS_PYTHONW) { $cands.Add($env:AIAGENTS_PYTHONW) }
    foreach ($base in @((Join-Path $env:LOCALAPPDATA 'Programs\Python'), $env:ProgramFiles) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }) {
        Get-ChildItem -LiteralPath $base -Directory -Filter 'Python3*' -ErrorAction SilentlyContinue |
            Sort-Object { [int](($_.Name -replace '\D', '') + '0') } -Descending |
            ForEach-Object { $cands.Add((Join-Path $_.FullName 'pythonw.exe')) }
    }
    $onPath = Get-Command pythonw.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($onPath -and -not $onPath.Source.StartsWith((Get-Location).ProviderPath + '\', [StringComparison]::OrdinalIgnoreCase)) { $cands.Add($onPath.Source) }
    foreach ($c in $cands) {
        if ($c -and $c -match '\\pythonw\.exe$' -and (Test-Path -LiteralPath $c -PathType Leaf)) { return [IO.Path]::GetFullPath($c) }
    }
    throw 'AIAgents: pythonw.exe not found (install Python 3 from python.org, or set AIAGENTS_PYTHONW).'
}

# The pwsh.exe that background workers run: $env:AIAGENTS_PWSH, else this process's own
# pwsh when it is PowerShell 7, else the default install path.
function Get-AiPwsh {
    [CmdletBinding()] param()
    if ($env:AIAGENTS_PWSH -and (Test-Path -LiteralPath $env:AIAGENTS_PWSH -PathType Leaf)) { return $env:AIAGENTS_PWSH }
    $self = try { (Get-Process -Id $PID).Path } catch { $null }
    if ($self -and $self -match '\\pwsh\.exe$') { return $self }
    return (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')
}

function Start-AiHiddenWorker {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Command, [string]$WorkingDirectory = $env:LOCALAPPDATA)
    $pythonw = Get-AiPythonw
    $pwsh = Get-AiPwsh
    $broker = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\hidden-worker.pyw'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    # Windows paths cannot contain double quotes. Reject invalid input rather
    # than allowing it to become a second command or argument.
    foreach ($value in @($pythonw, $broker, $pwsh, $WorkingDirectory)) {
        if ($value.Contains('"')) { throw 'Invalid quote in background worker path.' }
    }
    # Doubling trailing backslashes preserves a root directory inside quotes.
    $quotedDirectory = $WorkingDirectory -replace '(\\+)$', '$1$1'
    $line = '"{0}" "{1}" "{2}" {3} "{4}"' -f $pythonw, $broker, $pwsh, $encoded, $quotedDirectory
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -Namespace root/cimv2 -ClientOnly -Property @{ ShowWindow = [uint16]0 } -ErrorAction Stop
    $result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; ProcessStartupInformation = $startup } -ErrorAction Stop
    if ($result.ReturnValue -ne 0 -or -not $result.ProcessId) { throw "AIAgents: hidden broker failed to start (WMI $($result.ReturnValue))." }
    return [int]$result.ProcessId
}
