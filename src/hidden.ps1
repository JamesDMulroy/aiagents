# Shared background launcher. The outer broker is a GUI executable, so Windows
# cannot hand it a visible console. Its children use CREATE_NO_WINDOW.
function Get-AiPwsh {
    [CmdletBinding()] param()
    if ($env:AIAGENTS_PWSH -and (Test-Path -LiteralPath $env:AIAGENTS_PWSH -PathType Leaf)) { return $env:AIAGENTS_PWSH }
    $self = try { (Get-Process -Id $PID).Path } catch { $null }
    if ($self -and $self -match '\\pwsh\.exe$') { return $self }
    $default = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (Test-Path -LiteralPath $default -PathType Leaf) { return $default }
    $onPath = Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($onPath -and -not $onPath.Source.StartsWith((Get-Location).ProviderPath + '\', [StringComparison]::OrdinalIgnoreCase)) { return $onPath.Source }
    throw 'AIAgents: pwsh.exe (PowerShell 7) not found; install it or set AIAGENTS_PWSH.'
}

function _ai-worker-args {
    param([Parameter(Mandatory)][string]$Broker, [Parameter(Mandatory)][string]$Pwsh,
        [Parameter(Mandatory)][string]$Encoded, [Parameter(Mandatory)][string]$WorkingDirectory)
    foreach ($value in @($Broker, $Pwsh, $WorkingDirectory)) {
        if ($value.Contains('"')) { throw 'Invalid quote in background worker path.' }
    }
    $quotedDirectory = $WorkingDirectory -replace '(\\+)$', '$1$1'
    return '"{0}" "{1}" {2} "{3}"' -f $Broker, $Pwsh, $Encoded, $quotedDirectory
}

function Start-AiHiddenWorker {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Command, [string]$WorkingDirectory = $env:LOCALAPPDATA)
    $pythonw = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\pythonw.exe'
    if (-not (Test-Path -LiteralPath $pythonw)) {
        $candidate = Get-Command pythonw.exe -CommandType Application -ErrorAction SilentlyContinue
        if ($candidate) { $pythonw = $candidate.Source }
    }
    if (-not (Test-Path -LiteralPath $pythonw)) { throw 'AIAgents: pythonw.exe is required for invisible background workers.' }
    $pwsh = Get-AiPwsh
    $broker = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\hidden-worker.pyw'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    if ($pythonw.Contains('"')) { throw 'Invalid quote in background worker path.' }
    $line = '"{0}" {1}' -f $pythonw, (_ai-worker-args -Broker $broker -Pwsh $pwsh -Encoded $encoded -WorkingDirectory $WorkingDirectory)
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -Namespace root/cimv2 -ClientOnly -Property @{ ShowWindow = [uint16]0 } -ErrorAction Stop
    $result = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; ProcessStartupInformation = $startup } -ErrorAction Stop
    if ($result.ReturnValue -ne 0 -or -not $result.ProcessId) { throw "AIAgents: hidden broker failed to start (WMI $($result.ReturnValue))." }
    return [int]$result.ProcessId
}
